// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ScreenQuickSplit",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ScreenQuickSplit", targets: ["ScreenQuickSplitApp"]),
        .executable(name: "DQSComposeV1", targets: ["DQSComposeV1"]),
    ],
    targets: [
        .target(name: "ScreenQuickSplitProtocol", path: "Sources/ScreenQuickSplitProtocol"),
        .executableTarget(name: "ScreenQuickSplitApp", dependencies: ["ScreenQuickSplitProtocol"],
                          path: "Sources/ScreenQuickSplitApp", linkerSettings: [.linkedFramework("AppKit")]),
        .target(name: "SessionCore", path: "Sources/SessionCore"),
        .target(name: "OutputBridge", path: "Sources/OutputBridge", publicHeadersPath: "include",
                linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("CoreGraphics"),
                                 .linkedFramework("Foundation")]),
        .executableTarget(name: "DQSComposeV1", dependencies: ["SessionCore", "OutputBridge", "ScreenQuickSplitProtocol"],
                          path: "Sources/SessionRenderer",
                          linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ScreenCaptureKit"),
                                           .linkedFramework("CoreGraphics"), .linkedFramework("QuartzCore"),
                                           .linkedFramework("CoreVideo"), .linkedFramework("IOSurface"),
                                           .linkedFramework("ApplicationServices"), .linkedFramework("IOKit")]),
        .testTarget(name: "ScreenQuickSplitProtocolTests", dependencies: ["ScreenQuickSplitProtocol"],
                    path: "tests/ScreenQuickSplitProtocolTests"),
        .testTarget(name: "ScreenQuickSplitAppTests", dependencies: ["ScreenQuickSplitApp"],
                    path: "tests/ScreenQuickSplitAppTests", exclude: ["run_clt_tests.py"]),
        .testTarget(name: "SessionCoreTests", dependencies: ["SessionCore"],
                    path: "tests/SessionCoreTests", exclude: ["run_clt_tests.py"]),
        .testTarget(name: "SessionRendererTests", dependencies: ["DQSComposeV1"],
                    path: "tests/SessionRendererTests", exclude: ["run_clt_tests.py"]),
    ],
    swiftLanguageVersions: [.v5]
)
