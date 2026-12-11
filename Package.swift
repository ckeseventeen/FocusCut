// swift-tools-version:6.0
import PackageDescription

// FocusCut 的 SwiftPM 清单只描述「纯逻辑 + 命令行」两个可自验证的 target。
// App target 由 project.yml（XcodeGen）描述，因为它需要 Info.plist、签名与资源，
// 这些在 SwiftPM 里表达起来既脆弱又无法被 AI 稳定验证。
let package = Package(
    name: "FocusCut",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FocusCutCore", targets: ["FocusCutCore"]),
        .executable(name: "focuscut-cli", targets: ["FocusCutCLI"])
    ],
    targets: [
        .target(
            name: "FocusCutCore",
            path: "FocusCutCore"
        ),
        .executableTarget(
            name: "FocusCutCLI",
            dependencies: ["FocusCutCore"],
            path: "focuscut-cli"
        ),
        .testTarget(
            name: "FocusCutCoreTests",
            dependencies: ["FocusCutCore"],
            path: "Tests/FocusCutCoreTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
