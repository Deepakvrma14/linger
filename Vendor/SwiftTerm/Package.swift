// swift-tools-version:6.2
// Trimmed for Linger: only the library, only macOS, nothing to download. See CHANGES.md.
import PackageDescription

let package = Package(
    name: "SwiftTerm",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
    targets: [.target(name: "SwiftTerm", path: "Sources/SwiftTerm", exclude: ["Apple/Metal/Shaders.metal"])]
)
