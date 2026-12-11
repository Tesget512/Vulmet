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
            name: "VulmetKit",
            path: "Sources/VulmetKit"
        ),
        .executableTarget(
            name: "Vulmet",
            dependencies: ["VulmetKit"],
            path: "Sources/Vulmet"
        ),
        .executableTarget(
            name: "WineActivator",
            dependencies: ["VulmetKit"],
            path: "Sources/WineActivator",
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        ),
        .testTarget(
            name: "VulmetKitTests",
            dependencies: ["VulmetKit"],
            path: "Tests/VulmetKitTests"
        )
    ]
)
