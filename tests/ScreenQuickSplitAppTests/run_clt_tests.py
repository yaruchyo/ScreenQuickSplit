#!/usr/bin/env python3
"""Run hardware-free Swift assertions when Apple's CLT omits XCTest.

Uses the same test methods as the normal SwiftPM test targets; never launches the
app/helper or accesses the real application state directory.
"""

import subprocess
from pathlib import Path


def main() -> None:
    root = Path(__file__).resolve().parents[2]
    scratch = root / "build/app-agent"

    def run(*args: str | Path) -> None:
        subprocess.run([str(arg) for arg in args], cwd=root, check=True)

    run("xcrun", "swift", "build", "--build-system", "native", "--scratch-path", scratch,
        "--product", "ScreenQuickSplit")
    binary_dir = scratch / "debug"
    common = ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-enable-testing",
              "-I", binary_dir / "Modules"]
    support = root / "tests/ScreenQuickSplitProtocolTests/CLTTestSupport.swift"
    protocol_object = binary_dir / "ScreenQuickSplitProtocol.build/SessionProtocol.swift.o"
    protocol_runner = scratch / "protocol-tests"
    run(*common, "-D", "CLT_PROTOCOL_TESTS",
        root / "tests/ScreenQuickSplitProtocolTests/ProtocolTests.swift", support,
        protocol_object, "-o", protocol_runner)
    run(protocol_runner)
    app_runner = scratch / "app-tests"
    objects = [binary_dir / f"ScreenQuickSplitApp.build/{name}.swift.o" for name in
               ("SessionStore", "Persistence", "FIFOClient", "InstallationCheck")]
    run(*common, "-D", "CLT_APP_TESTS",
        root / "tests/ScreenQuickSplitAppTests/SessionStoreTests.swift",
        root / "tests/ScreenQuickSplitAppTests/CLTTestRunner.swift", support,
        protocol_object, *objects, "-o", app_runner)
    run(app_runner)


if __name__ == "__main__":
    main()
