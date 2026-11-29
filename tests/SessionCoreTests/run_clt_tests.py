"""Run the existing core test methods with hardware-free CLT assertions.

Full Xcode provides XCTest for swift test. CLT omits it; this runner uses the
same assertion support as the protocol/app suites and creates no display objects.
"""

import re
import subprocess
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[2]
    scratch = root / "build/core-tests"
    scratch.mkdir(parents=True, exist_ok=True)
    subprocess.run([
        "xcrun", "swift", "build", "--build-system", "native", "--scratch-path", str(scratch),
        "--target", "SessionCore",
    ], cwd=root, check=True)
    sources = []
    calls = []
    for file in sorted((root / "tests/SessionCoreTests").glob("*.swift")):
        text = file.read_text().replace("import XCTest", "import Foundation")
        path = scratch / file.name
        path.write_text(text)
        sources.append(path)
        test_class = re.findall(r"final class (\w+): XCTestCase", text)
        for name, suffix in re.findall(r"func (test\w+)\(\)([^\{]*)\{", text):
            assert len(test_class) == 1, f"Ambiguous test class in {file}"
            prefix = ("try " if "throws" in suffix else "")
            prefix += "await " if "async" in suffix else ""
            calls.append(f"        {prefix}{test_class[0]}().{name}()")
    assert calls, "No tests discovered"
    runner = scratch / "Runner.swift"
    runner.write_text(
        'import Foundation\n@main enum CoreTestRunner {\n'
        '    @MainActor static func main() async throws {\n' + "\n".join(calls) +
        f'\n        print("SessionCore: {len(calls)} hardware-free tests passed")\n    }}\n}}\n'
    )
    binary = scratch / "core-tests"
    objects = sorted((scratch / "debug/SessionCore.build").glob("*.swift.o"))
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-enable-testing",
        "-I", str(scratch / "debug/Modules"),
        str(root / "tests/ScreenQuickSplitProtocolTests/CLTTestSupport.swift"),
        *map(str, sources), str(runner), *map(str, objects), "-o", str(binary),
    ], cwd=root, check=True)
    subprocess.run([str(binary)], cwd=root, check=True)


if __name__ == "__main__":
    main()
