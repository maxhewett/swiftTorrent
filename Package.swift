// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "swiftTorrent",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "TorrentKit"),
        .executableTarget(name: "swiftTorrent", dependencies: ["TorrentKit"]),
        .testTarget(name: "TorrentKitTests", dependencies: ["TorrentKit"])
    ]
)
