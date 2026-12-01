// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SyncStatusKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SyncStatusKit", targets: ["SyncStatusKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sphericalwave/DiagnosticsKit.git", branch: "main"),
    ],
    targets: [
        .target(name: "SyncStatusKit", dependencies: ["DiagnosticsKit"]),
        .testTarget(name: "SyncStatusKitTests", dependencies: ["SyncStatusKit"]),
    ]
)
