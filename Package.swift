// swift-tools-version: 5.10
import PackageDescription

var products: [Target] = [
    .target(name: "UncorkCore"),
    .executableTarget(name: "uncork-cli", dependencies: ["UncorkCore"]),
    .testTarget(name: "UncorkCoreTests", dependencies: ["UncorkCore"]),
]
#if os(macOS)
products.append(.executableTarget(name: "UncorkApp", dependencies: ["UncorkCore"]))
#endif

let package = Package(name: "Uncork", platforms: [.macOS(.v14)], targets: products)
