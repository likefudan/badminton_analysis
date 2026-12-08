// swift-tools-version:6.0
// Pure-Swift analysis logic of the iPhone app (no Apple frameworks), so that
// `swift test` also runs on Linux. Every module is a port of the Python file
// of the same name under src/badminton/ and is checked against its output
// (golden files written by scripts/export_golden.py).
import PackageDescription

let package = Package(
    name: "AnalysisKit",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [.library(name: "AnalysisKit", targets: ["AnalysisKit"])],
    targets: [
        .target(name: "AnalysisKit"),
        .testTarget(name: "AnalysisKitTests", dependencies: ["AnalysisKit"],
                    resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v5]
)
