// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GimbalControl",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "GimbalControl", path: "Sources/GimbalControl")
    ]
)
