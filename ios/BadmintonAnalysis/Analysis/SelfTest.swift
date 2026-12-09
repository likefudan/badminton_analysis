import Foundation

/// For checking the on-device analysis without the UI (Simulator or a phone started from Xcode):
///
///     xcrun simctl launch --console-pty booted dev.llmat.badmintonanalysis \
///         -selfTestVideo /path/IMG_1234.MOV [-selfTestSingles] [-selfTestStopAfter 60] [-selfTestFresh]
///
/// runs DeviceAnalysis on the file into Documents/selftest/<name>/ (results/ holds the result files,
/// named like the Mac's) and prints "SELFTEST …" lines. With -selfTestStopAfter N it stops after N seconds,
/// like iOS ending the background time: launching again without it goes on from the checkpoint.
/// Nothing is uploaded and no login is needed. The models: those installed already, or with
/// `-modelsDir <folder>` (scripts/publish_app_models.py --out <folder>) installed from that folder first.
enum SelfTest {
    static func startIfAsked() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-selfTestVideo"), i + 1 < args.count else { return }
        let video = URL(fileURLWithPath: args[i + 1])
        let singles = args.contains("-selfTestSingles")
        let stopAfter = args.firstIndex(of: "-selfTestStopAfter").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("selftest", isDirectory: true).appendingPathComponent(video.deletingPathExtension().lastPathComponent)
        if args.contains("-selfTestFresh") { try? FileManager.default.removeItem(at: dir) }
        let a = DeviceAnalysis(dir: dir, video: video, filename: video.lastPathComponent, singles: singles)
        print("SELFTEST start \(video.path) -> \(dir.path) (checkpoint stage \(a.checkpoint.stage.rawValue), decoded \(a.checkpoint.decoded))")
        if let s = stopAfter {
            DispatchQueue.global().asyncAfter(deadline: .now() + s) { print("SELFTEST stopping after \(s) s"); a.stop() }
        }
        Task.detached(priority: .userInitiated) {
            let t0 = Date()
            var last = ""
            do {
                try await ModelStore.shared.ensureReady()
                print("SELFTEST models \(ModelStore.installedVersion ?? "-") \(ModelCatalog.all().map(\.id).joined(separator: ", "))")
                let files = try await a.run { p in
                    let line = "\(p.step.rawValue) \(Int(p.fraction * 100))% \(p.detail)"
                    if line != last { last = line; print("SELFTEST \(line)") }
                }
                print("SELFTEST DONE \(String(format: "%.1f", Date().timeIntervalSince(t0))) s, \(files.count) files in \(a.resultsDir.path)")
                for f in files { print("SELFTEST file \(f.lastPathComponent)") }
            } catch is CancellationError {
                print("SELFTEST STOPPED at stage \(a.checkpoint.stage.rawValue), decoded \(a.checkpoint.decoded), shuttle frames \(a.checkpoint.merged)")
            } catch {
                let e = error as NSError
                let under = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { " underlying \($0.domain) \($0.code) \($0.userInfo)" } ?? ""
                print("SELFTEST FAILED \(error.localizedDescription) [\(e.domain) \(e.code)]\(under)")
            }
        }
    }
}
