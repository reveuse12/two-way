// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TwoWay",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "TwoWayCore", targets: ["TwoWayCore"]),
        .executable(name: "TwoWayMac", targets: ["TwoWayMac"]),
        .executable(name: "TwoWaySpikeRunner", targets: ["TwoWaySpikeRunner"])
    ],
    targets: [
        .target(
            name: "TwoWayCore",
            path: "Sources/TwoWayCore"
        ),
        .executableTarget(
            name: "TwoWayMac",
            dependencies: ["TwoWayCore"],
            path: "Sources/TwoWayMac"
        ),
        .executableTarget(
            name: "TwoWaySpikeRunner",
            dependencies: ["TwoWayCore"],
            path: "Tests/TwoWayCoreTests"
        )
    ]
)
