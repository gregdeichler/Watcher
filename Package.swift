// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "Watcher", platforms: [.macOS("27.0")],
    products: [.executable(name: "Watcher", targets: ["Watcher"])],
    targets: [
        .target(name: "WatcherCore"),
        .executableTarget(name: "Watcher", dependencies: ["WatcherCore"])
    ]
)
