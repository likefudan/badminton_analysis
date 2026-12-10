import AnalysisKit
import Foundation

/// For checking the on-device analysis without the UI (Simulator or a phone started from Xcode):
///
///     xcrun simctl launch --console-pty booted dev.llmat.badmintonanalysis \
///         -selfTestVideo /path/IMG_1234.MOV [-selfTestSingles] [-selfTestStopAfter 60] [-selfTestFresh]
///         [-selfTestManualCourt] [-selfTestCourtPoints "near_left_corner=100,900;..."] [-selfTestRefinish]
///
/// runs DeviceAnalysis on the file into Documents/selftest/<name>/ (results/ holds the result files,
/// named like the Mac's) and prints "SELFTEST …" lines. With -selfTestStopAfter N it stops after N seconds,
/// like iOS ending the background time: launching again without it goes on from the checkpoint.
/// -selfTestManualCourt treats every automatic fit as unsure (the calibration-by-hand path); the
/// markers are then taken from -selfTestCourtPoints, or else from the near miss's guess, as if placed by hand.
/// -selfTestRefinish then runs the post-processing again (DeviceAnalysis.refinish, no video) with player 1
/// named 甲 and checks that the new movement.json carries the name.
/// Nothing is uploaded and no login is needed. The models: those installed already, or with
/// `-modelsDir <folder>` (scripts/publish_app_models.py --out <folder>) installed from that folder first.
///
/// `-selfTestJob /path/clip.mov [-selfTestSingles]` instead adds the file as a recording the way 「分析录像」
/// does (a copy; DeviceJobs analyses it and it shows up in the list), to check the app's own flow without the photo picker.
enum SelfTest {
    /// `-selfTestOpen` (Debug builds): the app opens on the page of the recording that is being analysed,
    /// to look at the progress page in the Simulator without tapping.
    @MainActor static var openActive: [String] {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-selfTestOpen"), let j = DeviceJobs.shared.items.first(where: \.active) { return [j.id] }
        #endif
        return []
    }

    static func startIfAsked() {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-selfTestJob"), i + 1 < args.count {
            let src = URL(fileURLWithPath: args[i + 1])
            let singles = args.contains("-selfTestSingles")
            Task { @MainActor in
                if DeviceJobs.shared.items.contains(where: { $0.filename == src.lastPathComponent }) { return }  // added on an earlier launch
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appendingPathComponent(src.lastPathComponent)
                do { try FileManager.default.copyItem(at: src, to: copy) } catch { print("SELFTEST job: \(error.localizedDescription)"); return }
                await DeviceJobs.shared.add([PickedClip(url: copy, filename: src.lastPathComponent, title: "")], mode: singles ? "singles" : "doubles")
                print("SELFTEST job added \(src.lastPathComponent)")
            }
            return
        }
        guard let i = args.firstIndex(of: "-selfTestVideo"), i + 1 < args.count else { return }
        let video = URL(fileURLWithPath: args[i + 1])
        let singles = args.contains("-selfTestSingles")
        let stopAfter = args.firstIndex(of: "-selfTestStopAfter").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("selftest", isDirectory: true).appendingPathComponent(video.deletingPathExtension().lastPathComponent)
        if args.contains("-selfTestFresh") { try? FileManager.default.removeItem(at: dir) }
        CourtAutoCalibration.forceManual = args.contains("-selfTestManualCourt")
        let given = args.firstIndex(of: "-selfTestCourtPoints").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        let stem = video.deletingPathExtension().lastPathComponent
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
                let report: (DeviceAnalysis.Progress) -> Void = { p in
                    let line = "\(p.step.rawValue) \(Int(p.fraction * 100))% \(p.detail)"
                    if line != last { last = line; print("SELFTEST \(line)") }
                }
                var files: [URL]
                do {
                    files = try await a.run(progress: report)
                } catch let need as ManualCourtNeeded {
                    print("SELFTEST MANUAL COURT \(need.message)")
                    let pts = given.map(parsePoints) ?? ManualCourt.guess(dir)
                    let calib = try ManualCourt.save(dir: dir, stem: stem, points: pts)
                    print("SELFTEST court by hand: \(pts.count) points, error \(String(format: "%.2f", calib.reprojectionErrorPx)) px, lens \(calib.lens.map { String(format: "k1=%.4f k2=%.4f", $0.k1, $0.k2) } ?? "none")")
                    CourtAutoCalibration.forceManual = false
                    files = try await DeviceAnalysis(dir: dir, video: video, filename: video.lastPathComponent, singles: singles).run(progress: report)
                }
                print("SELFTEST DONE \(String(format: "%.1f", Date().timeIntervalSince(t0))) s, \(files.count) files in \(a.resultsDir.path)")
                for f in files { print("SELFTEST file \(f.lastPathComponent)") }
                if args.contains("-selfTestRefinish") {
                    let t1 = Date()
                    let r = DeviceAnalysis(dir: dir, video: video, filename: video.lastPathComponent, singles: singles)
                    r.names = [1: "甲"]
                    let again = try await r.refinish(progress: report)
                    let movement = again.first { $0.lastPathComponent.hasSuffix(".movement.json") }
                    let named = movement.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.contains("甲") ?? false
                    print("SELFTEST REFINISH \(String(format: "%.1f", Date().timeIntervalSince(t1))) s, \(again.count) files, movement.json \(named ? "has" : "LACKS") 甲")
                }
            } catch is CancellationError {
                print("SELFTEST STOPPED at stage \(a.checkpoint.stage.rawValue), decoded \(a.checkpoint.decoded), shuttle frames \(a.checkpoint.merged)")
            } catch {
                let e = error as NSError
                let under = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { " underlying \($0.domain) \($0.code) \($0.userInfo)" } ?? ""
                print("SELFTEST FAILED \(error.localizedDescription) [\(e.domain) \(e.code)]\(under)")
            }
        }
    }

    /// "name=x,y;name=x,y" (calibrate --points).
    static func parsePoints(_ spec: String) -> [(String, Point)] {
        spec.split(separator: ";").compactMap { item in
            let kv = item.split(separator: "=")
            guard kv.count == 2 else { return nil }
            let xy = kv[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return xy.count == 2 ? (kv[0].trimmingCharacters(in: .whitespaces), Point(xy[0], xy[1])) : nil
        }
    }
}
