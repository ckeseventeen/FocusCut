// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "FocusCut",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FocusCutCore", targets: ["FocusCutCore"]),
        .library(name: "FocusCutCapture", targets: ["FocusCutCapture"]),
        .library(name: "FocusCutRender", targets: ["FocusCutRender"]),
        .library(name: "FocusCutAI", targets: ["FocusCutAI"]),
        .executable(name: "focuscut-cli", targets: ["FocusCutCLI"])
    ],
    targets: [
        .target(
            name: "FocusCutCore",
            path: "FocusCutCore"
        ),
        .target(
            name: "FocusCutCapture",
            dependencies: ["FocusCutCore"],
            path: "Capture"
        ),
        .target(
            name: "FocusCutRender",
            dependencies: ["FocusCutCore"],
            path: "Render"
        ),
        .target(
            name: "FocusCutAI",
            dependencies: ["FocusCutCore"],
            path: "AI"
        ),
        .executableTarget(
            name: "FocusCutCLI",
            dependencies: ["FocusCutCore", "FocusCutCapture", "FocusCutRender", "FocusCutAI"],
            path: "focuscut-cli"
        ),
        .testTarget(
            name: "FocusCutCoreTests",
            dependencies: ["FocusCutCore"],
            path: "Tests/FocusCutCoreTests"
        ),
        .testTarget(
            name: "FocusCutIntegrationTests",
            dependencies: ["FocusCutCore", "FocusCutCapture", "FocusCutRender", "FocusCutAI"],
            path: "Tests/FocusCutIntegrationTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
