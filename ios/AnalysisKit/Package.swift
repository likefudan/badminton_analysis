// swift-tools-version:6.0
// Pure-Swift analysis logic of the iPhone app (no Apple frameworks, apart from numpy's SVD from
// Accelerate where it exists), so that `swift test` also runs on Linux. Every module is a port of the Python file
// of the same name under src/badminton/ and is checked against its output
// (golden files written by scripts/export_golden.py).
import PackageDescription

let package = Package(
    name: "AnalysisKit",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [.library(name: "AnalysisKit", targets: ["AnalysisKit"])],
    targets: [
        // numpy's SVD on Apple platforms (Accelerate), so fitted lines point the same way as in Python
        .target(name: "CLapack",
                cSettings: [.define("ACCELERATE_NEW_LAPACK"), .define("ACCELERATE_LAPACK_ILP64")],
                linkerSettings: [.linkedFramework("Accelerate", .when(platforms: [.macOS, .iOS]))]),
        // the pro reference of 逐拍分析 (a copy of src/badminton/technique_ref_pro_near.json; TechniqueTests checks it)
        .target(name: "AnalysisKit", dependencies: ["CLapack"], resources: [.copy("Resources/technique_ref_pro_near.json"), .copy("Resources/coach_drills.json"),
                                                                        .copy("Resources/coach_texts.json"),
                                                                        .copy("Resources/coach_texts.en.json"), .copy("Resources/coach_texts.zh-Hant.json"),
                                                                        .copy("Resources/coach_drills.en.json"), .copy("Resources/coach_drills.zh-Hant.json")]),
        .testTarget(name: "AnalysisKitTests", dependencies: ["AnalysisKit"],
                    resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v5]
)
