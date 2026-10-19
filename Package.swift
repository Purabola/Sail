// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Sail",
    platforms: [.macOS("15.4")],
    targets: [
        .executableTarget(name: "Sail", path: "Sources/Sail")
    ]
)
