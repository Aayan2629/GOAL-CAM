// swift-tools-version:5.9
import PackageDescription

// Only for testing off the phone. Tracking/ is a link to the app's own code.
let package = Package(
    name: "trackbench",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "trackbench", path: ".", exclude: ["README.md"], sources: ["Tracking", "bench"])]
)
