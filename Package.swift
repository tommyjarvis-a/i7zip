// swift-tools-version:5.9
import PackageDescription

// I7zipCore is platform independent (Foundation only) and is unit-tested on
// Linux and macOS. The `i7zip` app target is SwiftUI and macOS only.
var products: [Product] = [
    .library(name: "I7zipCore", targets: ["I7zipCore"]),
    .executable(name: "i7zip-selftest", targets: ["i7zip-selftest"]),
]
var targets: [Target] = [
    .target(name: "I7zipCore", path: "Sources/I7zipCore"),
    .executableTarget(name: "i7zip-selftest", dependencies: ["I7zipCore"], path: "Sources/i7zip-selftest"),
    .testTarget(name: "I7zipCoreTests", dependencies: ["I7zipCore"], path: "Tests/I7zipCoreTests"),
]
#if os(macOS)
products.append(.executable(name: "i7zip", targets: ["i7zip"]))
targets.append(.executableTarget(
    name: "i7zip",
    dependencies: ["I7zipCore"],
    path: "Sources/i7zip",
    linkerSettings: [.linkedFramework("Security"), .linkedFramework("AppKit")]
))
#endif

let package = Package(
    name: "i7zip",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets,
    swiftLanguageVersions: [.v5]
)
