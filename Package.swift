// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Vulmet",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Vulmet", targets: ["Vulmet"]),
        .executable(name: "vulmet-cli", targets: ["VulmetCLI"])
    ],
    targets: [
        .target(
            name: "CVulkanProbe",
            path: "Sources/CVulkanProbe",
            publicHeadersPath: "include"
        ),
        .target(
            name: "VulmetKit",
            dependencies: ["CVulkanProbe"],
            path: "Sources/VulmetKit"
        ),
        .executableTarget(
            name: "Vulmet",
            dependencies: ["VulmetKit"],
            path: "Sources/Vulmet"
        ),
        .executableTarget(
            name: "VulmetCLI",
            dependencies: ["VulmetKit"],
            path: "Sources/VulmetCLI"
        ),
        .testTarget(
            name: "VulmetKitTests",
            dependencies: ["VulmetKit"],
            path: "Tests/VulmetKitTests"
        )
    ]
)
