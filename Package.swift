// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WattDrop",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "WattDropKit", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "WattDrop",
            dependencies: ["WattDropKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "WattDropKitTests",
            dependencies: ["WattDropKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
