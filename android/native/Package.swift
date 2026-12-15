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
        .target(name: "BANative", dependencies: ["CJNI", .product(name: "AnalysisKit", package: "AnalysisKit")]),
    ],
    swiftLanguageModes: [.v5]
)
