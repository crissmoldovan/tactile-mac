// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DirectSliders",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../Packages/TactileKit")],
    targets: [.executableTarget(name: "DirectSliders", dependencies: [
        .product(name: "DirectSliderDemo", package: "TactileKit")
    ])]
)
