// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "cc-session-monitor",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SessionMonitorCore", targets: ["SessionMonitorCore"]),
        .executable(name: "ccsm", targets: ["ccsm"]),
        .executable(name: "CCSessionMonitor", targets: ["CCSessionMonitor"]),
    ],
    targets: [
        .target(name: "SessionMonitorCore"),
        .executableTarget(name: "ccsm", dependencies: ["SessionMonitorCore"]),
        .target(name: "MonitorUI", dependencies: ["SessionMonitorCore"]),
        .executableTarget(name: "CCSessionMonitor", dependencies: ["MonitorUI", "SessionMonitorCore"]),
        .testTarget(name: "SessionMonitorCoreTests", dependencies: ["SessionMonitorCore"]),
        .testTarget(name: "MonitorUITests", dependencies: ["MonitorUI", "SessionMonitorCore"]),
    ]
)
