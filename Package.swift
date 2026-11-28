// swift-tools-version: 6.0
import PackageDescription

// Rule: this package has no dependencies. CI fails if `dependencies` is ever non-empty.
// Rule: KontorCore and future connectors import Foundation only, so they build on Linux.
//       Apple frameworks live in KontorApple and the shells, which only exist on Darwin.

var targets: [Target] = [
    .systemLibrary(
        name: "CSQLite",
        path: "Sources/CSQLite",
        pkgConfig: "sqlite3",
        providers: [.apt(["libsqlite3-dev"])]
    ),
    .target(name: "KontorCore", dependencies: ["CSQLite"]),
    .testTarget(name: "KontorCoreTests", dependencies: ["KontorCore"]),
    .target(name: "FinTSKit"),
    .testTarget(name: "FinTSKitTests", dependencies: ["FinTSKit"]),
]

var products: [Product] = [
    .library(name: "KontorCore", targets: ["KontorCore"]),
    .library(name: "FinTSKit", targets: ["FinTSKit"]),
]

#if canImport(Darwin)
targets += [
    .target(name: "KontorApple", dependencies: ["KontorCore"]),
    .executableTarget(
        name: "kontor",
        dependencies: ["KontorCore", "KontorApple", "FinTSKit"]
    ),
    .testTarget(name: "KontorAppleTests", dependencies: ["KontorApple"]),
    .testTarget(name: "kontorTests", dependencies: ["kontor"]),
]
products += [.executable(name: "kontor", targets: ["kontor"])]
#endif

let package = Package(
    name: "kontor",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: [],
    targets: targets,
    swiftLanguageModes: [.v6]
)
