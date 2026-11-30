"""Test the AX adapter's classification without accessing live windows or permissions."""

import subprocess
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[2]
    scratch = root / "build/renderer-tests"
    scratch.mkdir(parents=True, exist_ok=True)
    subprocess.run([
        "xcrun", "swift", "build", "--build-system", "native", "--scratch-path", str(scratch),
        "--target", "SessionCore",
    ], cwd=root, check=True)
    test = scratch / "WindowInspectionTests.swift"
    test.write_text((root / "tests/SessionRendererTests/WindowInspectionTests.swift").read_text()
                    .replace("import XCTest", "import Foundation")
                    .replace("@testable import ScreenQuickSplitHelper", ""))
    runner = scratch / "Runner.swift"
    runner.write_text('''import Foundation
@main enum RendererTestRunner {
    static func main() throws {
        let tests = WindowInspectionTests()
        try tests.testFinderScrollAreaDoesNotRequireAWindowSubrole()
        try tests.testStandardWindowsAndDialogsRemainManaged()
        tests.testUnreadableRealWindowSubroleStillFailsClosed()
        tests.testUnreadableRoleIsNotTreatedAsANonWindow()
        try tests.testNonstandardWindowIsNotMoved()
        print("SessionRenderer: 5 hardware-free tests passed")
    }
}
''')
    binary = scratch / "renderer-tests"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        "-I", str(scratch / "debug/Modules"),
        str(root / "tests/ScreenQuickSplitProtocolTests/CLTTestSupport.swift"),
        str(root / "Sources/SessionRenderer/Windows.swift"),
        str(root / "Sources/SessionRenderer/Diagnostics.swift"), str(test), str(runner),
        *map(str, sorted((scratch / "debug/SessionCore.build").glob("*.swift.o"))),
        "-o", str(binary),
    ], cwd=root, check=True)
    subprocess.run([str(binary)], cwd=root, check=True)


if __name__ == "__main__":
    main()
