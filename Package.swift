// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "OkoCore", platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: [.package(path: "Vendor/ORT")],
    targets: [
        .target(name: "OkoCore", dependencies: [.product(name: "onnxruntime", package: "ORT")], path: "Core"),
        .testTarget(name: "OkoTests", dependencies: ["OkoCore"], path: "Tests"),
    ])
