// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Vulmet",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Vulmet", targets: ["Vulmet"]),
        .executable(name: "WineActivator", targets: ["WineActivator"])
    ],
    targets: [
        .target(
            name: "Port86Kit",
            path: "Sources/Port86Kit"
        ),
        .executableTarget(
            name: "Vulmet",
            dependencies: ["Port86Kit"],
            path: "Sources/Port86"
        ),
        .executableTarget(
            name: "WineActivator",
            dependencies: ["Port86Kit"],
            path: "Sources/WineActivator",
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        ),
        .testTarget(
            name: "Port86KitTests",
            dependencies: ["Port86Kit"],
            path: "Tests/Port86KitTests"
        )
    ]
)
