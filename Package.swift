// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Margins",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "MarginsCore", targets: ["MarginsCore"]),
        .library(name: "MarginsShared", targets: ["MarginsShared"]),
        .executable(name: "Margins", targets: ["Margins"]),
        .executable(name: "margins-cli", targets: ["MarginsCLI"]),
    ],
    targets: [
        .target(name: "MarginsCore"),
        .target(
            name: "MarginsShared",
            dependencies: ["MarginsCore"],
            resources: [.copy("Resources/Editor"), .copy("Resources/Themes")]
        ),
        .executableTarget(
            name: "Margins",
            dependencies: ["MarginsCore", "MarginsShared"]
        ),
        .executableTarget(name: "MarginsCLI", dependencies: ["MarginsCore"]),
        // Command Line Tools ship without XCTest / swift-testing macros, so tests run as an executable.
        .executableTarget(name: "MarginsSelfTest", dependencies: ["MarginsCore"], path: "Tests/MarginsSelfTest"),
        // App-layer checks for MarginsShared (AppState and helpers), also a plain executable.
        .executableTarget(
            name: "MarginsAppSelfTest",
            dependencies: ["MarginsCore", "MarginsShared"],
            path: "Tests/MarginsAppSelfTest"
        ),
    ]
)
