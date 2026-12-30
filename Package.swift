// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Sail",
    platforms: [.macOS("15.4")],
    targets: [
        .executableTarget(name: "Sail", path: "Sources/Sail"),
        // Reopens Sail if it quits during a focus (PLAN.md section 70). Foundation only.
        .executableTarget(name: "SailWatch", path: "Sources/SailWatch"),
        .testTarget(name: "SailTests", dependencies: ["Sail"], path: "Tests/SailTests")
    ]
)
