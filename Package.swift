// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PrintPeek",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PrintPeekCore", targets: ["PrintPeekCore"])],
    dependencies: [.package(path: "Vendor/ZIPFoundation")],
    targets: [
        .target(name: "PrintPeekCore", dependencies: ["ZIPFoundation"]),
        .testTarget(name: "PrintPeekCoreTests", dependencies: ["PrintPeekCore", "ZIPFoundation"])
    ]
)
