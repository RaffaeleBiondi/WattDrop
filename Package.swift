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
        // Everything that runs as root lives in the three targets below. The
        // app never links them.
        .target(name: "PowerUIShim"),
        .target(
            name: "WattDropHelperKit",
            dependencies: ["WattDropKit", "PowerUIShim"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "WattDropHelper",
            dependencies: ["WattDropHelperKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "WattDropKitTests",
            dependencies: ["WattDropKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "WattDropAppTests",
            dependencies: ["WattDrop", "WattDropKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "WattDropHelperKitTests",
            dependencies: ["WattDropHelperKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
