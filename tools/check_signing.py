"""Prove two different local code builds satisfy one certificate requirement.

Writes build/signing-check only. Neither probe is launched; this is code-identity
proof, not a test of TCC permission persistence or live display behavior.
"""

import argparse
import datetime as dt
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.signing import resolve_signing_identity  # noqa: E402


def describe(bundle: Path) -> dict:
    result = subprocess.run(
        ["/usr/bin/codesign", "--display", "--verbose=4", "--requirements", "-", str(bundle)],
        check=True,
        capture_output=True,
        text=True,
    )
    output = result.stdout + result.stderr
    requirement = re.search(r"designated => (.+)", output)
    cdhash = re.search(r"^CDHash=(.+)$", output, re.MULTILINE)
    if not requirement or not cdhash:
        raise RuntimeError(f"Incomplete code signing metadata: {bundle}")
    return {"requirement": requirement[1], "cdhash": cdhash[1]}


def main() -> None:
    argparse.ArgumentParser(description=__doc__).parse_args()
    signer = resolve_signing_identity()
    if signer.fingerprint == "-":
        raise RuntimeError("This check requires persistent certificate signing.")
    folder = ROOT / "build/signing-check" / dt.datetime.now(dt.UTC).strftime("%Y%m%dT%H%M%S.%fZ")
    folder.mkdir(parents=True)
    builds = []
    for version in (1, 2):
        bundle = folder / f"v{version}/SigningProbe.app"
        binary = bundle / "Contents/MacOS/SigningProbe"
        binary.parent.mkdir(parents=True)
        (bundle / "Contents/Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleIdentifier": "local.screenquicksplit.signing-probe",
                    "CFBundleExecutable": binary.name,
                    "CFBundlePackageType": "APPL",
                    "CFBundleVersion": str(version),
                }
            )
        )
        source = folder / f"v{version}.c"
        source.write_text(
            f'#include <stdio.h>\nint main(void) {{ puts("build {version}"); return 0; }}\n'
        )
        subprocess.run(["/usr/bin/xcrun", "clang", str(source), "-o", str(binary)], check=True)
        signer.sign(bundle)
        builds.append((bundle, describe(bundle)))
    first, second = (details for _, details in builds)
    if first["cdhash"] == second["cdhash"] or first["requirement"] != second["requirement"]:
        raise RuntimeError("Code identity did not remain stable across different code builds.")
    for bundle, _ in builds:
        subprocess.run(
            [
                "/usr/bin/codesign",
                "--verify",
                "--strict",
                "-R",
                "=" + first["requirement"],
                str(bundle),
            ],
            check=True,
        )
    wrong = first["requirement"].replace("local.screenquicksplit.signing-probe", "local.other-app")
    mismatch = subprocess.run(
        [
            "/usr/bin/codesign",
            "--verify",
            "-R",
            "=" + wrong,
            str(builds[1][0]),
        ],
        capture_output=True,
    )
    if mismatch.returncode == 0:
        raise RuntimeError("Requirement accepted a different bundle identifier.")
    report = {
        "certificate": signer.fingerprint,
        "builds": [first, second],
        "same_requirement": True,
        "different_code_hashes": True,
        "both_satisfy_original_requirement": True,
        "wrong_identifier_rejected": True,
        "tcc_permission_persistence_tested": False,
    }
    (folder / "result.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({"folder": str(folder), **report}, indent=2))


if __name__ == "__main__":
    main()
