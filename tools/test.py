"""Run the hardware-free native and tooling suites without launching display code."""

import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native-only", action="store_true", help="Skip Python tooling tests")
    args = parser.parse_args()
    for checker in (
        ".agents/skills/screenquicksplit-architecture/scripts/check_architecture.py",
        ".agents/skills/screenquicksplit-development/scripts/validate_repository.py",
    ):
        subprocess.run([sys.executable, "-B", str(ROOT / checker)], cwd=ROOT, check=True)
    selected = subprocess.check_output(["/usr/bin/xcode-select", "-p"], text=True).strip()
    if "CommandLineTools" in selected:
        # CLT does not ship XCTest. These execute the same test methods with
        # checked assertions, without fetching or vendoring a testing framework.
        for runner in ("tests/SessionCoreTests/run_clt_tests.py",
                       "tests/SessionRendererTests/run_clt_tests.py",
                       "tests/ScreenQuickSplitAppTests/run_clt_tests.py"):
            subprocess.run([sys.executable, "-B", str(ROOT / runner)], cwd=ROOT, check=True)
    else:
        subprocess.run(["/usr/bin/xcrun", "swift", "test", "--scratch-path", "build/tests/xctest"],
                       cwd=ROOT, check=True)
    if not args.native_only:
        subprocess.run([sys.executable, "-B", "-m", "pytest", "-q", "-p", "no:cacheprovider",
                        "tests/tooling"], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
