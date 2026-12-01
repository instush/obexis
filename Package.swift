// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Obexis",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Obexis",
            path: "Sources/Obexis"
        ),
    ]
)
