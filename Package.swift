// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "cc-session-monitor",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SessionMonitorCore", targets: ["SessionMonitorCore"]),
        .executable(name: "ccsm", targets: ["ccsm"]),
    ],
    targets: [
        .target(name: "SessionMonitorCore"),
        .executableTarget(name: "ccsm", dependencies: ["SessionMonitorCore"]),
        .testTarget(name: "SessionMonitorCoreTests", dependencies: ["SessionMonitorCore"]),
    ]
)
