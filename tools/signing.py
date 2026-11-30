"""Persistent build signing; never creates certificates or changes trust or TCC."""

import json
import os
import plistlib
import re
import subprocess
from dataclasses import dataclass
from pathlib import Path

LOCAL_IDENTITY_NAME = "ScreenQuickSplit Local Development"


def configuration_path() -> Path:
    return Path.home() / "Library/Application Support/ScreenQuickSplit/signing.json"


def identities(*, valid_only: bool = True) -> dict[str, str]:
    command = ["/usr/bin/security", "find-identity", "-p", "codesigning"]
    if valid_only:
        command.append("-v")
    output = subprocess.run(command, check=True, capture_output=True, text=True).stdout
    return {
        fingerprint.upper(): name
        for fingerprint, name in re.findall(
            r'^\s*\d+\) ([0-9A-Fa-f]{40}) "([^"]+)"', output, re.MULTILINE
        )
    }


def match_identity(selector: str, available: dict[str, str]) -> str:
    if selector.upper() in available:
        return selector.upper()
    matches = [fingerprint for fingerprint, name in available.items() if name == selector]
    if len(matches) != 1:
        raise RuntimeError(
            f"Signing identity {selector!r} is missing, invalid, or ambiguous. "
            "Run python3 tools/setup_signing.py --status. "
            "Keep the existing certificate; replacing it changes permission identity."
        )
    return matches[0]


def designated_requirement(bundle: Path) -> str:
    result = subprocess.run(
        ["/usr/bin/codesign", "--display", "--requirements", "-", str(bundle)],
        check=True,
        capture_output=True,
        text=True,
    )
    match = re.search(r"^designated => (.+)$", result.stdout + result.stderr, re.MULTILINE)
    if not match:
        raise RuntimeError(f"Missing designated requirement: {bundle}")
    return match[1]


def verify_requirement(bundle: Path, requirement: str) -> None:
    subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict", "-R", "=" + requirement, str(bundle)],
        check=True,
    )


@dataclass(frozen=True)
class SigningIdentity:
    fingerprint: str
    pin_certificate: bool = False

    def requirement(self, identifier: str) -> str | None:
        if not self.pin_certificate:
            return None  # Apple's certificate chain supplies the default requirement.
        if not re.fullmatch(r"[A-Za-z0-9.-]+", identifier):
            raise ValueError("Invalid bundle identifier for signing")
        if not re.fullmatch(r"[A-F0-9]{40}", self.fingerprint):
            raise ValueError("Invalid signing certificate fingerprint")
        return f'identifier "{identifier}" and certificate leaf = H"{self.fingerprint}"'

    def verify(self, bundle: Path) -> None:
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        # Even non-pinned Developer ID signatures must come from the selected leaf.
        # The extra requirement is verification only, not a replacement DR.
        if self.fingerprint == "-":
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(bundle)], check=True)
        else:
            pinned = SigningIdentity(self.fingerprint, True).requirement(info["CFBundleIdentifier"])
            verify_requirement(bundle, pinned)

    def sign(self, bundle: Path) -> None:
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        command = ["/usr/bin/codesign", "--force", "--sign", self.fingerprint]
        requirement = self.requirement(info["CFBundleIdentifier"])
        if requirement:
            command += ["--requirements", f"=designated => {requirement}", "--timestamp=none"]
        subprocess.run([*command, str(bundle)], check=True)
        self.verify(bundle)


def resolve_signing_identity() -> SigningIdentity:
    """Resolve before compilation; ad-hoc signing requires an explicit environment opt-in."""
    override = os.environ.get("CODE_SIGN_IDENTITY")
    if override == "-":
        return SigningIdentity("-")
    available = identities()
    if override:
        fingerprint = match_identity(override, available)
        return SigningIdentity(fingerprint, available[fingerprint] == LOCAL_IDENTITY_NAME)
    path = configuration_path()
    if not path.is_file():
        raise RuntimeError(
            "Persistent signing is not configured. Run python3 tools/setup_signing.py "
            "--identity <existing-certificate>, or explicitly use --create-local once. "
            "For a disposable build only, explicitly set CODE_SIGN_IDENTITY=-."
        )
    config = json.loads(path.read_text())
    if (
        config.get("version") != 1
        or type(config.get("pin_certificate")) is not bool
        or not isinstance(config.get("fingerprint"), str)
    ):
        raise RuntimeError(f"Invalid signing configuration: {path}")
    fingerprint = match_identity(config["fingerprint"], available)
    return SigningIdentity(fingerprint, config["pin_certificate"])
