"""Explicit, idempotent user-Keychain signing setup for ScreenQuickSplit.

The default/--status mode only reads configuration and identities. --identity
selects an existing certificate. Only --create-local may create/import a certificate
or ask macOS for code-signing trust. No mode changes privacy permissions.
"""

import argparse
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.signing import (  # noqa: E402
    LOCAL_IDENTITY_NAME,
    configuration_path,
    identities,
    match_identity,
)


def save_configuration(fingerprint: str, name: str, *, local: bool) -> None:
    path = configuration_path()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    value = {"version": 1, "fingerprint": fingerprint, "name": name, "pin_certificate": local}
    if path.is_symlink():
        raise RuntimeError(f"Refusing symlink signing configuration: {path}")
    if path.exists():
        if json.loads(path.read_text()) != value:
            raise RuntimeError(f"A different identity is already configured in {path}.")
        return
    with path.open("x") as stream:
        os.chmod(path, 0o600)
        stream.write(json.dumps(value, indent=2) + "\n")


def create_local() -> None:
    path = configuration_path()
    if path.exists():
        config = json.loads(path.read_text())
        if config.get("version") != 1 or type(config.get("pin_certificate")) is not bool:
            raise RuntimeError(f"Invalid signing configuration: {path}")
        fingerprint = match_identity(config["fingerprint"], identities())
        print(f"Keeping configured identity {fingerprint}.")
        return
    existing = identities(valid_only=False)
    matches = [fingerprint for fingerprint, name in existing.items() if name == LOCAL_IDENTITY_NAME]
    if matches:
        if len(matches) != 1:
            raise RuntimeError("Multiple local identities exist; select one by fingerprint.")
        if matches[0] not in identities():
            # Explicit --create-local can resume interrupted trust for the SAME cert.
            certificate = subprocess.run(
                ["/usr/bin/security", "find-certificate", "-c", LOCAL_IDENTITY_NAME, "-p"],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
            with tempfile.TemporaryDirectory(prefix="screenquicksplit-signing-trust-") as temporary:
                cert = Path(temporary) / "cert.pem"
                cert.write_text(certificate)
                subprocess.run(
                    [
                        "/usr/bin/security",
                        "add-trusted-cert",
                        "-r",
                        "trustRoot",
                        "-p",
                        "codeSign",
                        str(cert),
                    ],
                    check=True,
                )
        fingerprint = match_identity(LOCAL_IDENTITY_NAME, identities())
        save_configuration(fingerprint, LOCAL_IDENTITY_NAME, local=True)
        print(f"Reusing {LOCAL_IDENTITY_NAME}: {fingerprint}")
        return
    keychain = (
        subprocess.run(
            ["/usr/bin/security", "default-keychain", "-d", "user"],
            check=True,
            capture_output=True,
            text=True,
        )
        .stdout.strip()
        .strip('"')
    )
    found = subprocess.run(
        ["/usr/bin/security", "find-certificate", "-c", LOCAL_IDENTITY_NAME, keychain],
        capture_output=True,
    )
    if found.returncode == 0:
        raise RuntimeError(
            "A local certificate exists without a usable identity. "
            "Inspect it in Keychain Access; it was not replaced."
        )
    openssl = shutil.which("openssl")
    if not openssl:
        raise RuntimeError("OpenSSL is required to create the local certificate.")
    with tempfile.TemporaryDirectory(prefix="screenquicksplit-signing-") as temporary:
        folder = Path(temporary)
        folder.chmod(0o700)
        key, cert, archive = (folder / name for name in ("key.pem", "cert.pem", "identity.p12"))
        config = folder / "certificate.cnf"
        config.write_text(
            "[req]\nprompt=no\ndistinguished_name=subject\nx509_extensions=extensions\n"
            f"[subject]\nCN={LOCAL_IDENTITY_NAME}\n"
            "[extensions]\nbasicConstraints=critical,CA:FALSE\n"
            "keyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n"
            "subjectKeyIdentifier=hash\n"
        )
        environment = os.environ.copy()
        environment["SCREENQUICKSPLIT_KEY_PASSWORD"] = secrets.token_urlsafe(32)
        environment["SCREENQUICKSPLIT_P12_PASSWORD"] = secrets.token_urlsafe(32)
        subprocess.run(
            [
                openssl,
                "req",
                "-new",
                "-x509",
                "-newkey",
                "rsa:3072",
                "-sha256",
                "-days",
                "3650",
                "-config",
                str(config),
                "-keyout",
                str(key),
                "-out",
                str(cert),
                "-passout",
                "env:SCREENQUICKSPLIT_KEY_PASSWORD",
            ],
            env=environment,
            check=True,
            capture_output=True,
        )
        subprocess.run(
            [
                openssl,
                "pkcs12",
                "-export",
                "-inkey",
                str(key),
                "-in",
                str(cert),
                "-out",
                str(archive),
                "-name",
                LOCAL_IDENTITY_NAME,
                "-passin",
                "env:SCREENQUICKSPLIT_KEY_PASSWORD",
                "-passout",
                "env:SCREENQUICKSPLIT_P12_PASSWORD",
                "-keypbe",
                "PBE-SHA1-3DES",
                "-certpbe",
                "PBE-SHA1-3DES",
                "-macalg",
                "sha1",
            ],
            env=environment,
            check=True,
            capture_output=True,
        )
        imported = subprocess.run(
            [
                "/usr/bin/security",
                "import",
                str(archive),
                "-k",
                keychain,
                "-f",
                "pkcs12",
                "-P",
                environment["SCREENQUICKSPLIT_P12_PASSWORD"],
                "-x",
                "-T",
                "/usr/bin/codesign",
            ],
            capture_output=True,
            text=True,
        )
        if imported.returncode:
            raise RuntimeError(f"Keychain import failed: {imported.stderr.strip()}")
        print("Imported local identity. macOS may ask to approve code-signing trust.", flush=True)
        subprocess.run(
            [
                "/usr/bin/security",
                "add-trusted-cert",
                "-r",
                "trustRoot",
                "-p",
                "codeSign",
                "-k",
                keychain,
                str(cert),
            ],
            check=True,
        )
    fingerprint = match_identity(LOCAL_IDENTITY_NAME, identities())
    save_configuration(fingerprint, LOCAL_IDENTITY_NAME, local=True)
    print(f"Configured {LOCAL_IDENTITY_NAME}: {fingerprint}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--create-local", action="store_true")
    mode.add_argument("--identity", help="Use an installed certificate fingerprint or exact name")
    mode.add_argument("--status", action="store_true")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("Keychain signing setup requires macOS")
    if os.geteuid() == 0:
        parser.error("Run as your normal user, without sudo")
    os.umask(0o077)
    if args.create_local:
        create_local()
    elif args.identity:
        available = identities()
        fingerprint = match_identity(args.identity, available)
        save_configuration(
            fingerprint, available[fingerprint], local=available[fingerprint] == LOCAL_IDENTITY_NAME
        )
    path = configuration_path()
    print(
        json.dumps(
            {
                "configuration_path": str(path),
                "configuration": json.loads(path.read_text()) if path.exists() else None,
                "valid_identities": identities(),
            },
            indent=2,
        )
    )


if __name__ == "__main__":
    main()
