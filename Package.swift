// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TokenRankMenuBar",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "TokenRankMenuBar", targets: ["TokenRankMenuBar"])
    ],
    targets: [
        .executableTarget(name: "TokenRankMenuBar")
    ]
)
