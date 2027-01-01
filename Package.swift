// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Sail",
    platforms: [.macOS("15.4")],
    dependencies: [
        // In-app updates for the friends build (PLAN.md §72). Pinned; a prebuilt framework, so no Xcode.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.2")
    ],
    targets: [
        .executableTarget(name: "Sail", dependencies: [.product(name: "Sparkle", package: "Sparkle")],
                          path: "Sources/Sail",
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // Reopens Sail if it quits during a focus (PLAN.md section 70). Foundation only.
        .executableTarget(name: "SailWatch", path: "Sources/SailWatch"),
        .testTarget(name: "SailTests", dependencies: ["Sail"], path: "Tests/SailTests")
    ]
)
