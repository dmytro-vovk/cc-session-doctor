// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "cc-session-doctor",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SessionMonitorCore", targets: ["SessionMonitorCore"]),
        .executable(name: "ccsd", targets: ["ccsd"]),
        .executable(name: "CCSessionDoctor", targets: ["CCSessionDoctor"]),
    ],
    targets: [
        .target(name: "SessionMonitorCore"),
        .executableTarget(name: "ccsd", dependencies: ["SessionMonitorCore"]),
        .target(name: "MonitorUI", dependencies: ["SessionMonitorCore"]),
        .executableTarget(name: "CCSessionDoctor", dependencies: ["MonitorUI", "SessionMonitorCore"]),
        .testTarget(name: "SessionMonitorCoreTests", dependencies: ["SessionMonitorCore"]),
        .testTarget(name: "MonitorUITests", dependencies: ["MonitorUI", "SessionMonitorCore"]),
    ]
)
