// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Attic",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Attic",
            path: "Sources/Attic"
        )
    ]
)
