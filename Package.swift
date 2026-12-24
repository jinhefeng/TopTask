// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TopTask",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "TopTask", targets: ["TopTask"])],
    targets: [
        .target(name: "TopTaskCore"),
        .executableTarget(name: "TopTask", dependencies: ["TopTaskCore"]),
        .testTarget(name: "TopTaskCoreTests", dependencies: ["TopTaskCore"])
    ]
)
