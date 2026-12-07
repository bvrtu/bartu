// swift-tools-version: 6.0
// Mirrors the Xcode project so the app can also be compiled and tested with
// the Command Line Tools (`swift build`, `swift test`). The Xcode project
// (generated from project.yml) remains the primary way to work on the app.
import PackageDescription

let package = Package(
    name: "Bartu",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Bartu", targets: ["Bartu"]),
    ],
    targets: [
        .target(
            name: "BartuKit",
            path: "BartuKit",
            resources: [.process("Resources/Fonts")]
        ),
        .executableTarget(
            name: "Bartu",
            dependencies: ["BartuKit"],
            path: "Bartu",
            exclude: ["Info.plist", "Bartu.entitlements", "Assets.xcassets"]
        ),
        .testTarget(
            name: "BartuKitTests",
            dependencies: ["BartuKit"],
            path: "BartuKitTests"
        ),
    ]
)
