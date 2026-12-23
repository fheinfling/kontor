// swift-tools-version: 6.0
import PackageDescription

// Rule: this package has no dependencies. CI fails if `dependencies` is ever non-empty.
// Rule: KontorCore, FinTSKit and KontorFinTS import Foundation only, so they build on Linux.
//       Apple frameworks live in KontorApple and kontor. Those and KontorCLI, which uses KontorApple, only exist on Darwin.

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
    // The FinTS connector, apart from the command line so another app can use it.
    .target(name: "KontorFinTS", dependencies: ["KontorCore", "FinTSKit"]),
    .testTarget(name: "KontorFinTSTests", dependencies: ["KontorFinTS"]),
]

var products: [Product] = [
    .library(name: "KontorCore", targets: ["KontorCore"]),
    .library(name: "FinTSKit", targets: ["FinTSKit"]),
    .library(name: "KontorFinTS", targets: ["KontorFinTS"]),
]

#if canImport(Darwin)
targets += [
    .target(name: "KontorApple", dependencies: ["KontorCore", "FinTSKit"]),
    .target(name: "KontorCLI", dependencies: ["KontorCore", "KontorApple", "FinTSKit", "KontorFinTS"]),
    .executableTarget(name: "kontor", dependencies: ["KontorCLI"]),
    .testTarget(name: "KontorAppleTests", dependencies: ["KontorApple"]),
    // The subprocess tests run the built `kontor` binary, so they depend on the executable too.
    .testTarget(name: "kontorTests", dependencies: ["KontorCLI", "KontorCore", "FinTSKit", "kontor"]),
]
products += [
    // A private package builds its own `kontor` executable on this library and registers its connectors.
    // Its executable target needs a name other than `kontor` (target names are unique across the package graph),
    // exposed as `.executable(name: "kontor", targets: [<that target>])`.
    .library(name: "KontorCLI", targets: ["KontorCLI"]),
    // The private package's own commands (e.g. a connector login) run before KontorCommandLine.run
    // and need the Keychain store directly.
    .library(name: "KontorApple", targets: ["KontorApple"]),
    .executable(name: "kontor", targets: ["kontor"]),
]
#endif

let package = Package(
    name: "kontor",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: [],
    targets: targets,
    swiftLanguageModes: [.v6]
)
