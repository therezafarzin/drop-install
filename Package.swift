// swift-tools-version:6.0
import PackageDescription

// DropInstallCore holds every service that touches files, processes or security decisions.
// It depends on Foundation only, so it is testable with `swift test` and independent of the UI.
let package = Package(
    name: "DropInstallCore",
    platforms: [.macOS(.v15)],
    products: [.library(name: "DropInstallCore", targets: ["DropInstallCore"])],
    targets: [
        .target(name: "DropInstallCore"),
        .testTarget(name: "DropInstallCoreTests", dependencies: ["DropInstallCore"]),
    ],
    swiftLanguageModes: [.v5]
)
