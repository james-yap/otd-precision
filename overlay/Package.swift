// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PrecisionOverlay",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "PrecisionOverlay")
    ]
)
