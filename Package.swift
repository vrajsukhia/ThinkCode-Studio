// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ThinkCodeStudio",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ThinkCodeStudio", targets: ["ThinkCodeStudio"])
    ],
    targets: [
        .executableTarget(
            name: "ThinkCodeStudio",
            path: "Sources/ThinkCodeStudio",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Security"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        )
    ]
)
