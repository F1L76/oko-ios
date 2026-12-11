// swift-tools-version: 5.9
import PackageDescription

// Microsoft ONNX Runtime 1.24.2, unchanged pod-archive-onnxruntime-c-1.24.2.zip.
// SHA256 f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54
// https://github.com/microsoft/onnxruntime-swift-package-manager/blob/main/Package.swift
let package = Package(
    name: "ORT",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [.library(name: "onnxruntime", targets: ["OnnxRuntimeBindings"])],
    targets: [
        .binaryTarget(name: "onnxruntime",
                      url: "https://download.onnxruntime.ai/pod-archive-onnxruntime-c-1.24.2.zip",
                      checksum: "f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54"),
        .target(name: "OnnxRuntimeBindings", dependencies: ["onnxruntime"],
                linkerSettings: [.linkedFramework("CoreML"), .linkedLibrary("c++")])
    ],
    cxxLanguageStandard: .cxx17
)
