// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TokenBar",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TokenBarCore", targets: ["TokenBarCore"]),
        .executable(name: "TokenBar", targets: ["TokenBarApp"])
    ],
    targets: [
        .target(name: "TokenBarCore"),
        .executableTarget(name: "TokenBarApp", dependencies: ["TokenBarCore"]),
        .testTarget(name: "TokenBarCoreTests", dependencies: ["TokenBarCore"])
    ]
)
