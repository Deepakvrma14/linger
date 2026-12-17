// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Linger",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "Vendor/SwiftTerm")],
    targets: [
        .target(name: "LingerCore"),
        .executableTarget(name: "Linger", dependencies: ["LingerCore", "SwiftTerm"]),
        .testTarget(name: "LingerCoreTests", dependencies: ["LingerCore", "SwiftTerm"], resources: [.copy("Fixtures")]),
        .testTarget(name: "LingerTests", dependencies: ["Linger", "LingerCore", "SwiftTerm"]),
    ]
)
