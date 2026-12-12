// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Vulmet",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Vulmet", targets: ["Vulmet"])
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
        .testTarget(
            name: "VulmetKitTests",
            dependencies: ["VulmetKit"],
            path: "Tests/VulmetKitTests"
        )
    ]
)
