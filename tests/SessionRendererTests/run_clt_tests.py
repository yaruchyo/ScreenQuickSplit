"""Run renderer tests against production sources without live display effects."""

import re
import subprocess
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[2]
    scratch = root / "build/renderer-tests"
    scratch.mkdir(parents=True, exist_ok=True)
    subprocess.run([
        "xcrun", "swift", "build", "--build-system", "native", "--scratch-path", str(scratch),
        "--target", "ScreenQuickSplitHelper",
    ], cwd=root, check=True)
    tests = []
    calls = []
    for file in sorted((root / "tests/SessionRendererTests").glob("*.swift")):
        text = file.read_text().replace("import XCTest", "import Foundation")
        text = text.replace("@testable import ScreenQuickSplitHelper", "")
        test = scratch / file.name
        test.write_text(text)
        tests.append(test)
        classes = re.findall(r"final class (\w+): XCTestCase", text)
        for name, suffix in re.findall(r"func (test\w+)\(\)([^\{]*)\{", text):
            assert len(classes) == 1, f"Ambiguous test class: {file}"
            prefix = ("try " if "throws" in suffix else "")
            prefix += "await " if "async" in suffix else ""
            calls.append(f"        {prefix}{classes[0]}().{name}()")
    runner = scratch / "Runner.swift"
    runner.write_text('import Foundation\n@main enum RendererTestRunner {\n'
                     '    @MainActor static func main() async throws {\n' + "\n".join(calls) +
                     f'\n        print("SessionRenderer: {len(calls)} hardware-free tests passed")\n'
                     '    }\n}\n')
    binary = scratch / "renderer-tests"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        "-I", str(scratch / "debug/Modules"),
        "-I", str(root / "Sources/OutputBridge/include"),
        "-Xcc", f"-fmodule-map-file={scratch}/debug/OutputBridge.build/module.modulemap",
        str(root / "tests/ScreenQuickSplitProtocolTests/CLTTestSupport.swift"),
        *map(str, sorted(p for p in (root / "Sources/SessionRenderer").glob("*.swift")
                        if p.name != "Main.swift")),
        *map(str, tests), str(runner),
        *map(str, sorted((scratch / "debug/SessionCore.build").glob("*.swift.o"))),
        *map(str, sorted((scratch / "debug/ScreenQuickSplitProtocol.build").glob("*.swift.o"))),
        *map(str, sorted((scratch / "debug/OutputBridge.build").glob("*.o"))),
        "-o", str(binary),
    ], cwd=root, check=True)
    subprocess.run([str(binary)], cwd=root, check=True)


if __name__ == "__main__":
    main()
