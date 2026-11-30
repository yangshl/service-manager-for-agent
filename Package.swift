// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ServiceManager",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ServiceManager", targets: ["ServiceManager"]),
        .executable(name: "smctl", targets: ["smctl"]),
        .library(name: "ServiceManagerCore", targets: ["ServiceManagerCore"])
    ],
    targets: [
        .target(
            name: "ServiceManagerCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "ServiceManager",
            dependencies: ["ServiceManagerCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "smctl",
            dependencies: ["ServiceManagerCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
