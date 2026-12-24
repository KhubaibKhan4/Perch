// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Perch",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Auto-updates. The framework is copied into Perch.app/Contents/Frameworks by Scripts/build.sh.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1"),
    ],
    targets: [
        .executableTarget(
            name: "Perch",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Perch",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",  // in Perch.app
                                          "-Xlinker", "-rpath", "-Xlinker", "@executable_path"])]                 // swift build products
        )
    ]
)
