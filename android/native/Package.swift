// swift-tools-version:6.0
// The Swift side of the Android app: AnalysisKit (ios/AnalysisKit, unchanged) plus a thin JNI layer,
// built as libBANative.so with the Swift SDK for Android (scripts/android/build_native.sh).
import PackageDescription

let package = Package(
    name: "BANative",
    products: [.library(name: "BANative", type: .dynamic, targets: ["BANative"])],
    dependencies: [.package(path: "../../ios/AnalysisKit")],
    targets: [
        .target(name: "CJNI"),
        // LiteRT's C API; libLiteRt.so is linked from the Maven package (build_native.sh passes -L)
        .target(name: "CLiteRT", linkerSettings: [.linkedLibrary("LiteRt")]),
        .target(name: "CNDKMedia", linkerSettings: [.linkedLibrary("mediandk"), .linkedLibrary("android")]),
        .target(name: "BANative", dependencies: ["CJNI", "CLiteRT", "CNDKMedia", .product(name: "AnalysisKit", package: "AnalysisKit")]),
    ],
    swiftLanguageModes: [.v5]
)
