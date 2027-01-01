// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MarsCompanionIOS",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MarsCompanionCore", targets: ["MarsCompanionCore"]),
    ],
    targets: [
        .target(name: "MarsCompanionCore", path: "sources"),
        .testTarget(name: "MarsCompanionCoreTests", dependencies: ["MarsCompanionCore"], path: "tests"),
    ]
)
