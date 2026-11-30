// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SunoLiveKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SunoLiveKit", targets: ["SunoLiveKit"]),
    ],
    targets: [
        .target(
            name: "SunoLiveKit",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SunoLiveKitTests",
            dependencies: ["SunoLiveKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
