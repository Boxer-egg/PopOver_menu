// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PopOverMenu",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "PopOverMenu", targets: ["PopOverMenu"])
    ],
    targets: [
        .executableTarget(
            name: "PopOverMenu",
            dependencies: [],
            path: "Sources/PopOverMenu",
            exclude: ["Resources"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "PopOverMenuTests",
            dependencies: ["PopOverMenu"],
            path: "Tests/PopOverMenuTests"
        )
    ]
)
