// swift-tools-version: 5.4
import PackageDescription

// Kept separate so ordinary root builds never try to link libFuzzer's main.
// Manifest 5.4 deliberately avoids SwiftPM's 5.5+ testable-executable main
// renaming: libFuzzer supplies main for each harness. Build with Swift 6.1.
let package = Package(
    name: "KontorFuzz",
    dependencies: [.package(name: "kontor", path: "..")],
    targets: [
        .executableTarget(
            name: "CSVFuzz",
            dependencies: [.product(name: "KontorCore", package: "kontor")]
        ),
        .executableTarget(
            name: "FinTSFuzz",
            dependencies: [.product(name: "FinTSKit", package: "kontor")]
        ),
    ]
)
