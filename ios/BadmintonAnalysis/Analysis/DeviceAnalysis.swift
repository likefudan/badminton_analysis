import AnalysisKit
import AVFoundation
import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// The whole analysis of one recording on the phone, as the Mac node's `analyse` does it:
///
/// 1. court calibration (CourtAutoCalibration, the node's auto_calibrate_video);
/// 2. TrackNet's background picture (median of 300 frames, shuttle.median_background);
/// 3. one pass over the frames: detection + pose every 2nd frame (`analyze`), TrackNet on every frame
///    (`shuttle`), both from the same decoded frame;
/// 4. tracking, movement, positioning and the cards; the shuttle path; hits, stroke types (BST),
///    who won each rally and how each stroke was played (`strokes`, `points`, `technique`); cover
///    pictures; pictures and clips of the strokes with a note (`stroke_shots`, a second pass over the video).
///
/// Everything it has done is written to the job folder as it goes (Checkpoint, people.log,
/// shuttle.log), so a run that is cut off goes on where it stopped instead of starting again.
/// The result files are named like the Mac's (movement.json, positioning.near.png …).
final class DeviceAnalysis {
    struct Progress {
        var step: DeviceStep
        var fraction: Double      // of this step
        var detail: String
        var framesPerSecond: Double?
        var etaSeconds: Double?    // whole job, when it can be guessed
        var perf: PerfSnapshot? = nil  // the frame pass's counters, for the performance panel
    }

    let dir: URL          // the job's folder
    let video: URL
    let stem: String
    let filename: String
    let singles: Bool
    /// player id -> name (the result page's names), for the cards and statistics
    var names: [Int: String] = [:]
    /// rally winners set by hand on the result page (points.apply_labels)
    var rallyLabels: [(frame: Int, winner: String)] = []
    /// Rally starts and ends set by hand on the result page.
    var rallySpans: [Points.UserSpan] = []
    /// the analysis region (只看这里 / 抹掉这里): people whose feet are outside it and shuttle points
    /// outside it are not counted (`analyze --region`, `shuttle --region`)
    var region: Region?
    private let lock = NSLock()
    private var stopFlag = false
    private var cp: Checkpoint
    private var cpURL: URL { dir.appendingPathComponent("checkpoint.json") }
    var resultsDir: URL { dir.appendingPathComponent("results", isDirectory: true) }
    private var courtURL: URL { dir.appendingPathComponent("\(stem).court.json") }
    private var courtPNG: URL { dir.appendingPathComponent("\(stem).court.png") }
    private var backgroundURL: URL { dir.appendingPathComponent("background.rgb") }
    private var peopleURL: URL { dir.appendingPathComponent("people.log") }
    private var shuttleURL: URL { dir.appendingPathComponent("shuttle.log") }
    private var metaURL: URL { dir.appendingPathComponent("frames.json") }
    /// What `refinish` needs besides the logs and the court (DeviceJobs keeps these after the upload).
    static let refinishInputs = ["checkpoint.json", "people.log", "shuttle.log", "frames.json"]

    init(dir: URL, video: URL, filename: String, singles: Bool) {
        self.dir = dir
        self.video = video
        self.filename = filename
        self.stem = (filename as NSString).deletingPathExtension
        self.singles = singles
        cp = Checkpoint.load(dir.appendingPathComponent("checkpoint.json")) ?? Checkpoint()
    }

    var checkpoint: Checkpoint { cp }

    /// Ask the running analysis to stop at the next frame; it saves where it is and throws CancellationError.
    func stop() { lock.lock(); stopFlag = true; lock.unlock() }
    private var stopped: Bool { lock.lock(); defer { lock.unlock() }; return stopFlag }

    private func save() { try? cp.save(cpURL) }

    /// Runs (or goes on with) the analysis; returns the result files to upload.
    /// 「重跑后处理」 on the phone, without the video: tracking, cards, hits, stroke types, points, technique
    /// and the AI report's inputs again from people.log / shuttle.log, with `names` and `rallyLabels`
    /// (like the Mac's `analyze --no-cut` + rally-label sync). Pictures from the video are not redone.
    /// Returns the result files (in resultsDir).
    func refinish(progress: @escaping (Progress) -> Void) async throws -> [URL] {
        guard let courtJSON = try? Data(contentsOf: courtURL), let calib = try? CourtCalibration.load(json: courtJSON) else {
            throw AnalysisError("这台手机上没有这段录像的球场标定")
        }
        guard cp.totalFrames != nil, FileManager.default.fileExists(atPath: metaURL.path) else {
            throw AnalysisError("这台手机上没有这段录像的逐帧结果")
        }
        return try await finish(calib: calib, courtJSON: courtJSON, state: nil, progress: progress).files
    }

    /// spots.json for results made before the app wrote one: the tracking again from people.log (seconds, no
    /// video and no models) with the strokes.json that is already in the results. Nothing else changes.
    func addSpots() throws -> URL {
        guard let courtJSON = try? Data(contentsOf: courtURL), let calib = try? CourtCalibration.load(json: courtJSON),
              let m = FrameMeta.load(metaURL) else { throw AnalysisError("这台手机上没有这段录像的逐帧结果") }
        let people = try newPeople(calib: calib, fps: m.fps, size: (m.width, m.height))
        var pr = LogReader(url: peopleURL, length: cp.peopleBytes)
        _ = PeopleLog.replay(&pr, into: people)
        guard people.skeleton.count > 0 else { throw AnalysisError("录像里没有找到球员") }
        var result = people.finish(names: names)
        func doc(_ name: String) -> JSON? {
            (try? Data(contentsOf: resultsDir.appendingPathComponent("\(stem).\(name)"))).flatMap { try? JSON.parse(String(decoding: $0, as: UTF8.self)) }
        }
        // the same in-play frames as the movement.json on the page: the points table's rallies when it was made over them
        if doc("movement.json")?["rallies_from"]?.string == "points",
           let src = try? RallyCut.source(movement: nil, points: doc("points.json")), src.fromHits {
            result = PeopleAnalysis.rebase(result, rallies: src.rallies)
        }
        let strokes = doc("strokes.json")?["strokes"]?.array ?? []
        let spots = Spots.json(tracking: result.tracking, smoothed: result.smoothed.map(\.0), inPlay: result.inPlay, strokes: strokes)
        let u = resultsDir.appendingPathComponent("\(stem).spots.json")
        try Data(spots.serialized(indent: nil).utf8).write(to: u, options: .atomic)
        return u
    }

    func run(progress: @escaping (Progress) -> Void) async throws -> [URL] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cp.runs += 1
        save()
        // Steps that do not need each other's results run at the same time (the results are the same as
        // one after the other): the models load while the court and TrackNet's background are found, the
        // court and the background are found together, full.mp4 is written while the frames are analysed,
        // and the stroke clips are cut while the rally videos are. One step's progress is shown at a time.
        let relay = ProgressRelay(progress)
        let send = relay.send
        let preload: Task<FrameModels, Error>? = [.calibrate, .background, .frames].contains(cp.stage)
            ? Task.detached(priority: .userInitiated) { try PerfTrace.span("models.load") { try FrameModels() } } : nil
        var fullTask: Task<[String], Error>?
        func stopSideTasks() async {
            preload?.cancel()
            if let t = fullTask { t.cancel(); _ = await t.result }
        }
        do {
            if cp.stage == .calibrate {
                let t0 = Date()
                relay.hide(.background)
                let bg = Task { try await PerfTrace.span("stage.background") { try await self.background(send) }; return Date().timeIntervalSince(t0) }
                do {
                    try await PerfTrace.span("stage.calibrate") { try await calibrate(send) }
                } catch {
                    // a court to place by hand: the background is finished first (it does not need the court)
                    if error is ManualCourtNeeded, let s = try? await bg.value {
                        cp.seconds["background"] = s
                        save()
                    } else {
                        bg.cancel(); _ = await bg.result
                    }
                    throw error
                }
                cp.seconds["calibrate"] = Date().timeIntervalSince(t0)
                relay.show(.background)
                cp.seconds["background"] = try await bg.value
                cp.stage = .frames
                save()
            }
            let courtJSON = try Data(contentsOf: courtURL)
            let calib = try CourtCalibration.load(json: courtJSON)
            if cp.stage == .background {
                let t0 = Date()
                try await PerfTrace.span("stage.background") { try await background(send) }
                cp.seconds["background"] = Date().timeIntervalSince(t0)
                cp.stage = .frames
                save()
            }
            relay.hide(.video)
            fullTask = startFullVideo(send)
            var state: FrameState?
            if cp.stage == .frames {
                let models = try await preload?.value
                state = try await PerfTrace.span("stage.frames") { try await frames(calib: calib, models: models, progress: send) }
                cp.stage = .finish
                save()
            }
            if cp.stage == .finish || cp.stage == .done {
                let t0 = Date()
                let shots = try await PerfTrace.span("stage.finish") {
                    try await finish(calib: calib, courtJSON: courtJSON, state: state, progress: send, shotsNow: false)
                }.shots
                cp.seconds["finish"] = Date().timeIntervalSince(t0)
                // the stroke clips and the videos at the same time; the step stays `finish` until both are done
                let t1 = Date()
                relay.hide(.video)
                let full = fullTask
                try await withThrowingTaskGroup(of: Void.self) { g in
                    g.addTask { try await PerfTrace.span("stage.video") { try await self.rallyVideos(send, full: full) } }
                    if let shots {
                        try await PerfTrace.span("stage.shots") { try await self.makeShots(shots, progress: send) }
                    }
                    relay.show(.video)
                    try await g.waitForAll()
                }
                cp.seconds["video"] = (cp.seconds["video"] ?? 0) + Date().timeIntervalSince(t1)
                cp.stage = .done
                save()
            }
            if cp.stage == .video {  // a checkpoint of an older version of the app
                let t0 = Date()
                relay.show(.video)
                try await PerfTrace.span("stage.video") { try await rallyVideos(send, full: fullTask) }
                cp.seconds["video"] = (cp.seconds["video"] ?? 0) + Date().timeIntervalSince(t0)
                cp.stage = .done
                save()
            }
            await stopSideTasks()
        } catch {
            await stopSideTasks()
            throw error
        }
        return ((try? FileManager.default.contentsOfDirectory(at: resultsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: 5. the rally videos

    /// The rally videos to cut: short name, what the progress says, the clips.
    private static func rallyJobs(_ src: RallyCut.Source, durationS duration: Double?) -> [(String, String, [RallyCut.Clip])] {
        let rallies = src.rallies
        var jobs: [(String, String, [RallyCut.Clip])] = [
            ("rallies", String(localized: "剪只有回合的精简版"), RallyCut.plan(rallies, durationS: duration, postS: src.postS)),
        ]
        if RallyCut.top > 0 {
            let idx = RallyCut.longest(rallies, top: RallyCut.top)
            jobs.append(("longest", String(localized: "剪最长的 \(idx.count) 个回合"),
                         RallyCut.plan(idx.map { rallies[$0] }, durationS: duration, postS: src.postS, numbers: idx.map { $0 + 1 })))
        }
        return jobs
    }

    /// After 「重跑后处理」 (rally starts and ends or winners changed): when the points table's rallies are no longer
    /// the ones rallies.mp4 and longest.mp4 were cut from (cut.json), cut them again from full.mp4 (720p; the
    /// original is gone). Each is written beside and then moved in, so the old one stays if this fails.
    /// Returns whether anything was cut.
    func recutRallyVideos(progress: @escaping (Progress) -> Void) async throws -> Bool {
        let fm = FileManager.default
        let full = dir.appendingPathComponent(DeviceJobs.fullName)
        guard fm.fileExists(atPath: full.path) else { return false }
        func doc(_ name: String) -> JSON? {
            guard let d = try? Data(contentsOf: resultsDir.appendingPathComponent("\(stem).\(name).json")) else { return nil }
            return try? JSON.parse(String(decoding: d, as: UTF8.self))
        }
        guard let src = try? RallyCut.source(movement: doc("movement"), points: doc("points")), !src.rallies.isEmpty else { return false }
        let old = doc("cut").flatMap(RallyCut.source(cut:))
        var duration = old?.1
        if duration == nil {
            let probe = try await FrameReader(url: full)
            duration = probe.durationS
            probe.cancel()
        }
        let cut = RallyCut.json(src, durationS: duration)
        if let o = old, RallyCut.json(o.0, durationS: o.1).serialized(indent: nil) == cut.serialized(indent: nil) { return false }
        let jobs = Self.rallyJobs(src, durationS: duration)
        let writer = RallyVideoWriter(video: full, firstPTS: 0) { false }
        let weights = jobs.map { max(1, $0.2.reduce(0) { $0 + $1.durationS }) }
        let all = weights.reduce(0, +)
        var before = 0.0
        for ((name, text, clips), w) in zip(jobs, weights) {
            defer { before += w }
            let tmp = dir.appendingPathComponent("recut.\(name).mp4")
            try await writer.write(clips, totalRallies: src.rallies.count, to: tmp) { f in
                progress(Progress(step: .video, fraction: (before + f * w) / all, detail: text + String(format: " %d%%", Int(f * 100))))
            }
            let out = resultsDir.appendingPathComponent("\(stem).\(name).mp4")
            if fm.fileExists(atPath: out.path) { _ = try fm.replaceItemAt(out, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: out) }
        }
        try Data(cut.serialized(indent: 1).utf8).write(to: resultsDir.appendingPathComponent("\(stem).cut.json"), options: .atomic)
        return true
    }

    /// full.mp4: the whole recording, smaller, kept on the phone (the copy of the original is deleted when the
    /// analysis is done): the result page plays it and draws the rallies on its timeline. In the job's folder,
    /// not in results: 「重跑后处理」 moves the results folder while the page may be playing it.
    /// Started before the frame pass and written beside it (it uses only the media engines, not the
    /// Neural Engine); nil when it is there already. The task returns the note for device_timing.txt.
    private func startFullVideo(_ progress: @escaping (Progress) -> Void) -> Task<[String], Error>? {
        let fullURL = dir.appendingPathComponent(DeviceJobs.fullName)
        if FileManager.default.fileExists(atPath: fullURL.path) { return nil }
        let known = cp.firstPTS
        return Task {
            let t0 = Date()
            do {
                // frame 0's presentation time, as the frame pass finds it (rally times count from it)
                var firstPTS = known ?? 0
                if known == nil {
                    let r = try await FrameReader(url: video)
                    defer { r.cancel() }
                    firstPTS = try r.nextSample().map { CMSampleBufferGetPresentationTimeStamp($0.1).seconds } ?? 0
                }
                let probe = try await FrameReader(url: video)
                let d = probe.durationS
                probe.cancel()
                guard d > 0 else { throw AnalysisError("读不出录像的长度") }
                let w = RallyVideoWriter(video: video, firstPTS: firstPTS, maxHeight: RallyVideoWriter.fullHeight,
                                         bitrate: RallyVideoWriter.fullBitrate, hevc: true) { [weak self] in self?.stopped ?? true }
                try await PerfTrace.span("video.full") { try await w.writeFull(durationS: d, to: fullURL) { f in
                    progress(Progress(step: .video, fraction: 0.5 * f, detail: String(localized: "存一份全程视频") + String(format: " %d%%", Int(f * 100))))
                } }
                let mb = Double((try? FileManager.default.attributesOfItem(atPath: fullURL.path)[.size] as? Int) ?? 0) / 1e6
                return [String(format: "full.mp4：%.0f 秒，%.1f MB，用时 %.0f 秒", d, mb, Date().timeIntervalSince(t0))]
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled || self.stopped { throw CancellationError() }
                if await MainActor.run(body: { UIApplication.shared.applicationState == .background }) { throw CancellationError() }
                return ["full.mp4 没存成：\(error.localizedDescription)"]
            }
        }
    }

    private let timingLock = NSLock()

    /// Adds lines to device_timing.txt (written by `finish`); the steps running at the same time take turns.
    private func noteTiming(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        timingLock.lock(); defer { timingLock.unlock() }
        let timing = resultsDir.appendingPathComponent("\(stem).device_timing.txt")
        guard let old = try? String(contentsOf: timing, encoding: .utf8) else { return }
        try? (old + "\n" + lines.joined(separator: "\n")).write(to: timing, atomically: true, encoding: .utf8)
    }

    /// rallies.mp4 and longest.mp4 (`badminton cut`, RallyVideoWriter), after full.mp4 (`full`: the task
    /// writing it, or nil to write it here when it is missing). One that is already written is kept, so a
    /// run cut off in the middle only redoes what it was on. When the longest rallies are all the rallies
    /// the two videos are the same and the second is a copy; otherwise both are cut at the same time.
    /// A video that cannot be written does not fail the analysis (as on the Mac): the note goes into
    /// device_timing.txt. In the background a failure (iOS may refuse the encoder) pauses instead, to try again in the app.
    private func rallyVideos(_ progress: @escaping (Progress) -> Void, full: Task<[String], Error>?) async throws {
        func doc(_ name: String) -> JSON? {
            guard let d = try? Data(contentsOf: resultsDir.appendingPathComponent("\(stem).\(name).json")) else { return nil }
            return try? JSON.parse(String(decoding: d, as: UTF8.self))
        }
        if let full {
            noteTiming(try await full.value)
        }
        // not written beside the frame pass (or not started): once more on its own, as before
        if let t = startFullVideo(progress) {
            noteTiming((full == nil ? [] : ["全程视频和逐帧同时写没成，单独再写一遍"]) + (try await t.value))
        }
        // The rallies of the points table (RallyCut.source), written to cut.json before anything is
        // cut: a run that goes on later cuts the same list, and the result page finds a rally in the
        // videos from it. Videos with no cut.json were cut from another list: they are made again.
        let cutURL = resultsDir.appendingPathComponent("\(stem).cut.json")
        let src: RallyCut.Source
        let duration: Double?
        if let old = doc("cut").flatMap(RallyCut.source(cut:)) {
            (src, duration) = old
        } else {
            for name in ["rallies", "longest"] { try? FileManager.default.removeItem(at: resultsDir.appendingPathComponent("\(stem).\(name).mp4")) }
            do { src = try RallyCut.source(movement: doc("movement"), points: doc("points")) } catch {
                noteTiming([String(localized: "回合视频没剪：\(error.localizedDescription)")])
                return
            }
            guard !src.rallies.isEmpty else { return }
            let probe = try await FrameReader(url: video)
            duration = probe.durationS
            probe.cancel()
            try Data(RallyCut.json(src, durationS: duration).serialized(indent: 1).utf8).write(to: cutURL, options: .atomic)
        }
        let rallies = src.rallies
        var jobs = Self.rallyJobs(src, durationS: duration)
        // the longest rallies are all of them: longest.mp4 is the same video as rallies.mp4
        var copies: [(from: String, to: String)] = []
        if jobs.count == 2 && jobs[1].2 == jobs[0].2 {
            copies.append((jobs[0].0, jobs[1].0))
            jobs.removeLast()
        }
        let writer = RallyVideoWriter(video: video, firstPTS: cp.firstPTS ?? 0) { [weak self] in self?.stopped ?? true }
        let weights = jobs.map { max(1, $0.2.reduce(0) { $0 + $1.durationS }) }
        let all = weights.reduce(0, +)
        let done = Fractions(jobs.count)
        let base = 0.5  // full.mp4 is the first half
        /// One video; nil when it was written, else why not (CancellationError: stopped, or the app went to the background).
        func cut(_ k: Int) async throws -> String? {
            let (name, text, clips) = jobs[k], w = weights[k]
            let out = resultsDir.appendingPathComponent("\(stem).\(name).mp4")
            let t0 = Date()
            do {
                try await PerfTrace.span("video." + name) { try await writer.write(clips, totalRallies: rallies.count, to: out) { f in
                    let sum = done.set(k, f * w)
                    progress(Progress(step: .video, fraction: base + (1 - base) * sum / all, detail: text + String(format: " %d%%", Int(f * 100))))
                } }
                let mb = Double((try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0) / 1e6
                notes.append(String(format: "%@.mp4：%d 段 %.0f 秒，%.1f MB，用时 %.0f 秒", name, clips.count, w, mb, Date().timeIntervalSince(t0)))
                return nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled || stopped { throw CancellationError() }
                if await MainActor.run(body: { UIApplication.shared.applicationState == .background }) {
                    throw CancellationError()  // goes on when the app is opened again
                }
                return "\(name).mp4 没剪成：\(error.localizedDescription)"
            }
        }
        let notes = Notes()
        var todo: [Int] = []
        for (k, (name, _, _)) in jobs.enumerated() {
            if FileManager.default.fileExists(atPath: resultsDir.appendingPathComponent("\(stem).\(name).mp4").path) { done.set(k, weights[k]) } else { todo.append(k) }
        }
        // all at once; one that fails then is cut again on its own (the encoder may give up when it is very busy)
        var again: [Int] = []
        if todo.count > 1 {
            again = try await withThrowingTaskGroup(of: (Int, String?).self) { g -> [Int] in
                for k in todo { g.addTask { (k, try await cut(k)) } }
                var failed: [Int] = []
                for try await (k, why) in g where why != nil { failed.append(k); notes.append(why! + "（同时剪的时候），单独再剪一遍") }
                return failed.sorted()
            }
        } else {
            again = todo
        }
        for k in again {
            done.set(k, 0)
            if let why = try await cut(k) { notes.append(why) }
        }
        let fm = FileManager.default
        var copied: [String] = []
        for c in copies {
            let from = resultsDir.appendingPathComponent("\(stem).\(c.from).mp4"), to = resultsDir.appendingPathComponent("\(stem).\(c.to).mp4")
            guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { continue }
            let tmp = resultsDir.appendingPathComponent(".writing.\(stem).\(c.to).mp4")
            try? fm.removeItem(at: tmp)
            do {
                try fm.copyItem(at: from, to: tmp)
                try fm.moveItem(at: tmp, to: to)
                copied.append("\(c.to).mp4：和 \(c.from).mp4 一样，复制")
            } catch {
                copied.append("\(c.to).mp4 没复制成：\(error.localizedDescription)")
            }
        }
        noteTiming(notes.all + copied)
    }

    // MARK: 1. court

    private func calibrate(_ progress: @escaping (Progress) -> Void) async throws {
        if FileManager.default.fileExists(atPath: courtURL.path) {
            if cp.calibration == nil { cp.calibration = ManualCourt.note(dir: dir) }  // placed by hand
            return
        }
        let cal = CourtAutoCalibration(video: video)
        let watcher = Task { while !Task.isCancelled { if stopped { cal.cancel() }; try? await Task.sleep(for: .milliseconds(300)) } }
        defer { watcher.cancel() }
        let res: CourtAutoCalibration.Result
        do {
            res = try await cal.run { text, f in progress(Progress(step: .calibrate, fraction: f, detail: text)) }
        } catch let need as ManualCourtNeeded {
            try ManualCourt.prepare(dir: dir, need)  // the picture and the near miss for ManualCourtView
            throw need
        }
        if let img = res.preview, let png = pngData(img) { try png.write(to: courtPNG) }
        try res.courtJSON.write(to: courtURL)
        cp.calibration = res.summary
    }

    // MARK: 2. TrackNet's background

    /// TrackNet's background: the median of ~300 frames spread over the recording.
    private func background(_ progress: @escaping (Progress) -> Void) async throws {
        if FileManager.default.fileExists(atPath: backgroundURL.path) { return }
        let reader = try await FrameReader(url: video)
        defer { reader.cancel() }
        let n = reader.frameCountEstimate
        let wanted = Set(RGBImage.medianFrames(frameCount: n))
        var imgs: [RGBImage] = []
        while let (i, sb) = try PerfTrace.span("bg.read", { try reader.nextSample() }) {
            if stopped { throw CancellationError() }
            try Task.checkCancellation()
            if i % 60 == 0 { progress(Progress(step: .background, fraction: Double(i) / Double(max(n, 1)), detail: String(localized: "读第 \(i)/\(n) 帧"))) }
            guard wanted.contains(i) else { continue }
            try PerfTrace.span("bg.pick") {
                let pb = try reader.upright(sb)
                imgs.append(withPixels(pb) { RGBImage.modelInput($0) })
            }
        }
        guard !imgs.isEmpty else { throw AnalysisError("读不出录像的画面") }
        progress(Progress(step: .background, fraction: 0.97, detail: String(localized: "算 \(imgs.count) 帧的中值")))
        let med = PerfTrace.span("bg.median") { RGBImage.median(imgs) }
        try Data(med.data).write(to: backgroundURL, options: .atomic)
    }

    // MARK: 3. the frames

    /// What the frame pass leaves in memory (when the same run goes on to step 4).
    struct FrameState {
        var people: PeopleAnalysis
        var peaks: [[(Double, Double, Double)]]
        var candidates: [[[Double]]]
        var frames: Int
        var fps: Double
        var size: (Int, Int)
    }

    private func newPeople(calib: CourtCalibration, fps: Double, size: (Int, Int)) throws -> PeopleAnalysis {
        var o = PeopleAnalysis.Options()
        o.singles = singles
        o.region = region
        return try PeopleAnalysis(calib: calib, fps: fps, frameSize: size, options: o)
    }

    private func frames(calib: CourtCalibration, models loaded: FrameModels?, progress: @escaping (Progress) -> Void) async throws -> FrameState {
        let probe = try await FrameReader(url: video)
        let fps = probe.fps > 0 ? probe.fps : 30, size = (probe.width, probe.height), estimate = probe.frameCountEstimate
        probe.cancel()
        if calib.frameSize != size {
            throw AnalysisError("球场标定的画面尺寸 \(calib.frameSize.0)x\(calib.frameSize.1) 和录像 \(size.0)x\(size.1) 不一致")
        }
        let keepCandidates = !ShuttleTracks.judgesCourts(calib)

        // what an earlier run already did
        let people = try newPeople(calib: calib, fps: fps, size: size)
        var pr = LogReader(url: peopleURL, length: cp.peopleBytes)
        _ = PeopleLog.replay(&pr, into: people)
        var sr = LogReader(url: shuttleURL, length: cp.shuttleBytes)
        var (peaks, candidates) = ShuttleLog.read(&sr)
        if peaks.count != cp.merged { cp.merged = peaks.count }
        // TrackNet merges 8 windows per frame: start 7 frames before the first frame still missing, and
        // keep only the frames after the warm-up (those are exactly what an uncut run gives)
        func restartFrame() -> Int { min(max(0, cp.merged - (ShuttleNet.seqLen - 1)), cp.decoded) }
        let start = restartFrame()
        // seek only to a frame whose presentation time an earlier run wrote down; otherwise read from
        // the beginning and count (decoding without the models is quick)
        let seekPTS = start > 0 && cp.restartFrame == start ? cp.restartPTS : nil
        let startS = seekPTS.map { max(0, $0 - 2) } ?? 0
        let peopleLog = try LogWriter(url: peopleURL, keep: cp.peopleBytes)
        let shuttleLog = try LogWriter(url: shuttleURL, keep: cp.shuttleBytes)

        let loaded = try loaded ?? FrameModels()
        let models = loaded.people, tracknet = loaded.tracknet
        if let v = ModelStore.installedVersion, cp.modelsVersions?.last != v {
            cp.modelsVersions = (cp.modelsVersions ?? []) + [v]
        }
        let bgData = try Data(contentsOf: backgroundURL)
        let bgPicture = tracknet.picture(RGBImage(width: ShuttleNet.width, height: ShuttleNet.height, data: [UInt8](bgData)))
        // the picture for TrackNet made on the GPU (same bytes as the CPU path; checked on the first frame)
        var gpuShrink = GPUShrink(valueBytes: tracknet.valueBytes)
        var gpuChecked = false
        let reader = try await FrameReader(url: video, startS: startS)
        defer { reader.cancel() }
        let roi = people.roi, filter = people.boxFilter()

        // Three lines of work at the same time, each in frame order (so every result is what one line
        // in a row gave): this loop decodes; `shuttleLine` shrinks each frame for TrackNet, runs it and
        // merges the heatmaps; the people line (three stages, below) runs detection + pose on every 2nd
        // frame. The Neural Engine and the CPU cores are then busy together instead of waiting for each other.
        let t0 = Date()
        let secondsBefore = cp.framesSeconds
        var lastCommit = Date()
        var framesThisRun = 0
        let shuttleLine = FrameLine(label: "shuttle", depth: 3)
        // the people line in three stages, each in frame order: the detector's input (CPU) -> detection,
        // box filter, pose and the choice of players (Neural Engine) -> shirt colours, thumbnail and the
        // record (CPU). The middle one keeps every step that depends on the frame before (the box filter
        // uses the players chosen there), so the results are those of one line.
        let peoplePrep = FrameLine(label: "people.prep", depth: 1)
        let peopleModels = FrameLine(label: "people.models", depth: 2)
        let peoplePost = FrameLine(label: "people.post", depth: 1)
        let peopleLines = [peoplePrep, peopleModels, peoplePost]
        let clock = FrameClock()

        // shuttle line state (touched only on shuttleLine, or here once it is idle)
        var window: [[UInt8]] = []
        var pending: [[[UInt8]]] = []
        let ensemble = WindowEnsemble()
        var nextMerged = start
        var seen = 0  // frames fed to TrackNet in this run
        let skipBelow = cp.merged
        // people line state
        let decodedBefore = cp.decoded
        var peopleDone = cp.decoded  // frames [0, peopleDone) went through the people line

        func emit(_ merged: [Float]) throws {
            let f = nextMerged
            nextMerged += 1
            guard f >= skipBelow else { return }
            let hm = Heatmap(merged)
            let p = hm.weakPeaks()
            let c = keepCandidates ? hm.blobCandidates() : []
            peaks.append(p)
            candidates.append(c)
            ShuttleLog.write(shuttleLog, peaks: p, candidates: keepCandidates ? c : nil)
        }
        func runPending() throws {
            guard !pending.isEmpty else { return }
            let t = now()
            let out = try autoreleasepool { try tracknet.run(pending) }
            clock.add(\.tracknet, now() - t)
            pending.removeAll(keepingCapacity: true)
            let t2 = now()
            try PerfTrace.span("shuttle.merge") { for w in out { try emit(ensemble.push(w)) } }
            clock.add(\.merge, now() - t2)
        }
        var recentPTS: [Int: Double] = [:]  // frame number → presentation time, the last frames read
        /// Waits for both lines to finish what they have, then writes the checkpoint.
        func commit() throws {
            shuttleLine.drain(); for l in peopleLines { l.drain() }
            cp.peopleBytes = try peopleLog.commit()
            cp.shuttleBytes = try shuttleLog.commit()
            cp.merged = peaks.count
            cp.decoded = max(cp.decoded, peopleDone)
            let r = restartFrame()
            if let p = recentPTS[r] { cp.restartFrame = r; cp.restartPTS = p }
            cp.frameTiming = clock.summary(frames: framesThisRun, seconds: Date().timeIntervalSince(t0), models: models,
                                           detectorUnits: models.detectorUnits)
            save()
        }

        var lastReport = Date.distantPast
        var firstK: Int?
        var last = start - 1
        do {
            while true {
                if stopped { throw CancellationError() }
                try shuttleLine.check(); for l in peopleLines { try l.check() }
                let r0 = now()
                guard let (k, sb) = try PerfTrace.span("frame.read", { try reader.nextSample() }) else { break }
                clock.add(\.decode, now() - r0)
                let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
                let i: Int
                if startS == 0 {
                    i = k  // read from the beginning: frame number = count
                    if k == 0 { cp.firstPTS = pts }
                    if i < start { continue }
                } else {
                    // seeked: the frame at restartPTS is frame `start`, the ones after it count on
                    if firstK == nil {
                        if let s = seekPTS, pts < s - 0.5 / fps { continue }
                        firstK = k
                    }
                    i = start + (k - firstK!)
                }
                recentPTS[i] = pts
                if recentPTS.count > 1024 { recentPTS = recentPTS.filter { $0.key > i - 512 } }
                let u0 = now()
                let pb = try PerfTrace.span("frame.upright") { try reader.upright(sb) }
                clock.add(\.decode, now() - u0)
                // TrackNet: every frame
                shuttleLine.add { [sb] in
                    _ = sb  // keep the decoded frame until this line has read it
                    let t = now()
                    let c0 = PerfTrace.on ? PerfTrace.threadCPU() : 0
                    var pic = gpuShrink?.picture(pb)
                    if pic == nil { gpuShrink = nil }  // a frame the GPU could not do: the CPU does the rest
                    if pic == nil || !gpuChecked {
                        let cpu = withPixels(pb) { img in tracknet.picture(RGBImage.modelInput(img)) }
                        if let p = pic, !gpuChecked {
                            gpuChecked = true
                            if p != cpu { gpuShrink = nil }  // never expected: then the CPU does every frame
                        }
                        pic = cpu
                    }
                    clock.add(\.shrink, now() - t)
                    if PerfTrace.on { PerfTrace.mark("shuttle.shrink", t, now(), cpu: PerfTrace.threadCPU() - c0) }
                    clock.set(shrinkOnGPU: gpuShrink != nil)
                    window.append(pic!)
                    if window.count > ShuttleNet.seqLen { window.removeFirst() }
                    seen += 1
                    if window.count == ShuttleNet.seqLen {
                        pending.append([bgPicture] + window)
                        if pending.count == tracknet.batch { try runPending() }
                    }
                }
                // people: every 2nd frame, unless an earlier run did this frame
                if i >= decodedBefore {
                    if people.shouldProcess(frameIndex: i) {
                        peoplePrep.add { [sb] in
                            let s0 = now()
                            let input = try PerfTrace.span("det.prep") { try withPixels(pb) { img in try models.prepareDetection(img, roi: roi) } }
                            clock.add(\.stagePrep, now() - s0)
                            peopleModels.add { [sb] in
                                let s1 = now()
                                let (pose, job) = try withPixels(pb) { img in
                                    let pose = try autoreleasepool { try models(img, prepared: input, filter: filter) }
                                    return (pose, PerfTrace.span("people.select") { people.select(frameIndex: i, pose: pose) })
                                }
                                clock.note(models)
                                clock.add(\.stageModels, now() - s1)
                                peoplePost.add { [sb] in
                                    _ = sb  // keep the decoded frame until the last stage has read it
                                    let a0 = now()
                                    if let job { PerfTrace.span("people.appearance") { withPixels(pb) { img in people.addAppearance(job, image: img) } } }
                                    PerfTrace.span("people.log") { PeopleLog.write(peopleLog, frame: i, pose: pose, appearance: people.lastAppearance) }
                                    let ms = now() - a0
                                    clock.add(\.appearance, ms)
                                    clock.add(\.stagePost, ms)
                                    peopleDone = i + 1
                                }
                            }
                        }
                    } else {
                        peoplePrep.add(holding: false) {
                            peopleModels.add(holding: false) { peoplePost.add(holding: false) { peopleDone = i + 1 } }
                        }
                    }
                }
                last = i
                framesThisRun += 1
                if Date().timeIntervalSince(lastCommit) > 15 {
                    cp.framesSeconds = secondsBefore + Date().timeIntervalSince(t0)
                    try PerfTrace.span("frame.commit") { try commit() }
                    try shuttleLine.check(); for l in peopleLines { try l.check() }
                    lastCommit = Date()
                }
                if Date().timeIntervalSince(lastReport) > 1 {
                    lastReport = Date()
                    let el = Date().timeIntervalSince(t0)
                    let rate = el > 5 ? Double(framesThisRun) / el : nil
                    let left = rate.map { Double(max(0, estimate - i)) / $0 }
                    progress(Progress(step: .frames, fraction: Double(i + 1) / Double(max(estimate, 1)),
                                      detail: String(localized: "第 \(i + 1)/\(estimate) 帧")
                                          + (rate.map { String(localized: " · \(String(format: "%.1f", $0)) 帧/秒") } ?? "")
                                          + (cp.runs > 1 ? String(localized: "（接着上次）") : ""),
                                      framesPerSecond: rate, etaSeconds: left.map { $0 + 60 },
                                      perf: clock.snapshot(frames: framesThisRun, detectorOnGPU: models.detectorUnits == .cpuAndGPU)))
                }
                if ProcessInfo.processInfo.thermalState == .critical {  // too hot: let it cool rather than be throttled hard
                    let s0 = now()
                    try await Task.sleep(for: .seconds(5))
                    PerfTrace.mark("frame.cooldown", s0, now())
                }
            }
            shuttleLine.drain(); for l in peopleLines { l.drain() }
            try shuttleLine.check(); for l in peopleLines { try l.check() }
        } catch {
            cp.framesSeconds = secondsBefore + Date().timeIntervalSince(t0)
            try? commit()  // keep what was done; the next run goes on from here
            throw error
        }
        let total = last + 1
        // the end: a video shorter than one window is padded with its last frame, then the open windows
        if seen > 0 && seen < ShuttleNet.seqLen && start == 0 {
            while window.count < ShuttleNet.seqLen { window.append(window[window.count - 1]) }
            pending.append([bgPicture] + window)
        }
        try runPending()
        let rest = ensemble.flush()
        for m in (seen < ShuttleNet.seqLen && start == 0 ? Array(rest.prefix(max(0, seen - 1))) : rest) { try emit(m) }
        if peaks.count > total { peaks.removeLast(peaks.count - total); candidates.removeLast(max(0, candidates.count - total)) }
        cp.totalFrames = total
        cp.framesSeconds = secondsBefore + Date().timeIntervalSince(t0)
        try commit()
        return FrameState(people: people, peaks: peaks, candidates: candidates, frames: total, fps: fps, size: size)
    }

    // MARK: 4. statistics, shuttle path, strokes, pictures

    /// Which models made these results: the frame pass's versions (a resumed run may have had others)
    /// and the one installed now (the tree models of the finishing steps). <stem>.models.json; the
    /// versions are ModelStore's (models/releases/<version>.json in the repository says what is in each).
    private func modelsDocument() -> JSON {
        let app = Bundle.main.infoDictionary
        return .object([
            ("models_version", ModelStore.installedVersion.map(JSON.string) ?? .null),
            ("frame_pass_models", .array((cp.modelsVersions ?? []).map(JSON.string))),
            ("app_version", .string("\(app?["CFBundleShortVersionString"] as? String ?? "?") (\(app?["CFBundleVersion"] as? String ?? "?"))")),
        ])
    }

    private func modelsLine() -> String {
        let now = ModelStore.installedVersion ?? "未知"
        let pass = cp.modelsVersions ?? []
        return pass.isEmpty || pass == [now] ? now : "\(now)（逐帧分析用的：\(pass.joined(separator: "、"))）"
    }

    /// What the stroke clips need (`makeShots`), when `finish` leaves them for later.
    struct ShotsJob {
        var strokes: [Technique.Stroke]
        var fps: Double
        var frames: Int
    }

    /// Returns the result files written. `shotsNow: false` leaves the stroke clips out and returns what
    /// they need (nil: none to cut).
    private func finish(calib: CourtCalibration, courtJSON: Data, state given: FrameState?,
                        progress: @escaping (Progress) -> Void, shotsNow: Bool = true) async throws -> (files: [URL], shots: ShotsJob?) {
        var st = given
        let readBack0 = now()
        if st == nil {  // a new run: read the logs back
            progress(Progress(step: .people, fraction: 0, detail: String(localized: "读回上次的结果")))
            let fps: Double, size: (Int, Int)
            if let m = FrameMeta.load(metaURL) {
                (fps, size) = (m.fps, (m.width, m.height))
            } else {
                let probe = try await FrameReader(url: video)
                (fps, size) = (probe.fps > 0 ? probe.fps : 30, (probe.width, probe.height))
                probe.cancel()
            }
            let people = try newPeople(calib: calib, fps: fps, size: size)
            var pr = LogReader(url: peopleURL, length: cp.peopleBytes)
            _ = PeopleLog.replay(&pr, into: people)
            var sr = LogReader(url: shuttleURL, length: cp.shuttleBytes)
            let (p, c) = ShuttleLog.read(&sr)
            st = FrameState(people: people, peaks: p, candidates: c, frames: cp.totalFrames ?? p.count, fps: fps, size: size)
            PerfTrace.mark("finish.readback", readBack0, now())
        }
        guard let st else { throw AnalysisError("没有逐帧分析的结果") }
        guard st.people.skeleton.count > 0 else { throw AnalysisError("录像里没有找到球员") }
        try? FrameMeta(fps: st.fps, width: st.size.0, height: st.size.1, frames: st.frames).save(metaURL)
        let hasVideo = FileManager.default.fileExists(atPath: video.path)
        let fm = FileManager.default
        try? fm.removeItem(at: resultsDir)
        try fm.createDirectory(at: resultsDir, withIntermediateDirectories: true)
        var files: [String: Data] = [:]
        let fps = st.fps, n = st.frames

        // people: tracking, movement, positioning, cards
        progress(Progress(step: .people, fraction: 0.1, detail: String(localized: "跟踪球员、算跑动和站位")))
        var result = PerfTrace.span("finish.people") { st.people.finish(names: names) }
        files["\(stem).court.json"] = courtJSON

        // shuttle path
        progress(Progress(step: .shuttle, fraction: 0.1, detail: String(localized: "从每帧的候选点连出球路")))
        let data = st.people.skeleton
        var peaks = st.peaks, candidates = st.candidates
        if let region {  // heatmap pixels of the full frame (512 x 288), like shuttle --region
            peaks = peaks.map { $0.filter { region.containsPx($0.0, $0.1, size: (512, 288)) } }
            candidates = candidates.map { $0.filter { $0.count >= 2 && region.containsPx($0[0], $0[1], size: (512, 288)) } }
        }
        let rows: [ShuttleRow], measured: [Bool]
        let path0 = now()
        if ShuttleTracks.judgesCourts(calib) {
            let hands = ShuttleTracks.hands(data, calib: calib, frames: n)
            (rows, measured) = ShuttleTracks.rowsFromPeaks(peaks, frameSize: st.size, calib: calib, fps: fps, frameStep: 1,
                                                           frames: n, hands: hands)
        } else {
            let cands = candidates.map { $0.map { ShuttleCandidate($0[0], $0[1], $0[2]) } }
            (rows, measured) = ShuttlePath.rowsFromCandidates(cands, frameSize: st.size, calib: calib, fps: fps, frames: n)
        }
        files["\(stem).shuttle.csv"] = Data(ShuttleCSV.write(rows, measured: measured).utf8)
        PerfTrace.mark("finish.shuttle", path0, now())
        let seenShare = rows.isEmpty ? 0 : Double(rows.filter { $0.visible != 0 }.count) / Double(rows.count)

        // hits, stroke types, points
        var strokeNote = ""
        var pointsDoc: JSON? = nil
        var strokesDoc: JSON? = nil
        var techniqueDoc: JSON? = nil
        var techniqueStrokes: [Technique.Stroke] = []
        let perSide = result.playersPerSide
        progress(Progress(step: .strokes, fraction: 0.1, detail: String(localized: "找击球")))
        var hitOpts = Hits.Options()
        hitOpts.model = Self.bundledTrees("hit_classifier", features: Hits.features)
        hitOpts.sideModel = Self.bundledTrees("hit_side_model", features: Hits.sideFeatureNames)
        let (hits, ctx) = PerfTrace.span("finish.hits") { Hits.run(rows: rows, measured: measured, data: data, court: calib, playersPerSide: perSide, opts: hitOpts) }
        let shuttle = ShuttleCSV.positions(rows, frames: (data.frame.last ?? 0) + 1)
        if let bst = PerfTrace.span("finish.bst.load", { BSTModel() }) {
            let bst0 = now()
            let prep = Strokes.prepare(data, ctx.tracking, hits: hits.map { Strokes.HitIn(frame: $0.frame, playerID: $0.playerID, side: $0.side) },
                                       shuttle: shuttle, calib: calib, fps: fps)
            var probs: [[Double]] = []
            for (k, clip) in prep.clips.enumerated() {
                if stopped { throw CancellationError() }
                if k % 20 == 0 { progress(Progress(step: .strokes, fraction: 0.2 + 0.7 * Double(k) / Double(max(1, prep.clips.count)), detail: String(localized: "认第 \(k + 1)/\(prep.clips.count) 拍的类型"))) }
                probs.append(try PerfTrace.span("bst.clip") { try bst.probs(clip) })
            }
            let strokes = Strokes.classify(prep, probs: probs, data: data, fps: fps)
            PerfTrace.mark("finish.strokes", bst0, now())
            let doc = Strokes.json(strokes, fps: fps, video: filename, weights: ["bst_CG_AP_JnB_bone.pt"])
            files["\(stem).strokes.json"] = Data(doc.serialized(indent: 1).utf8)
            strokesDoc = doc
            strokeNote = "\(strokes.count) 拍"
            progress(Progress(step: .points, fraction: 0.3, detail: String(localized: "判断每个回合谁得分")))
            let pts0 = now()
            let tracking = PlayerTracker.track(data, calib: calib, playersPerSide: perSide)
            let pts = Points.run(strokes: doc["strokes"]?.array ?? [], fps: fps, shuttle: shuttle, data: data, tracking: tracking,
                                 court: calib, playersPerSide: perSide, labels: rallyLabels, spans: rallySpans, video: filename)
            files["\(stem).points.json"] = Data(pts.serialized(indent: 1).utf8)
            PerfTrace.mark("finish.points", pts0, now())
            pointsDoc = pts
            // 逐拍分析 (`badminton technique`): the near-court player's strokes against the pro reference
            progress(Progress(step: .technique, fraction: 0.2, detail: String(localized: "量每一拍的动作，和职业比")))
            let tq0 = now()
            let reference = Technique.bundledReference()
            let tq = Technique.analyse(data, tracking: tracking, strokes: doc["strokes"]?.array ?? [], fps: fps,
                                       reference: reference, shuttle: shuttle)
            let tqDoc = Technique.json(tq, fps: fps, video: filename, inputs: .object([("strokes", .string("\(stem).strokes.json"))]),
                                       reference: reference, referenceName: reference == nil ? nil : Technique.referenceFileName)
            files["\(stem).technique.json"] = Data(tqDoc.serialized(indent: 1).utf8)
            techniqueDoc = tqDoc
            techniqueStrokes = tq
            PerfTrace.mark("finish.technique", tq0, now())
            strokeNote += "，\(tq.filter { $0.m.ok }.count) 拍算出了动作，\(StrokeShots.picked(tq).count) 拍有提示"
        } else {
            strokeNote = "App 里没有击球类型模型，跳过"
        }

        // movement and positioning: over the rallies of the points table (one list of rallies for the
        // whole result: the table, the statistics, the cards and the rally videos), so only now.
        // No hits found: the rallies guessed from how the players move stay.
        let mv0 = now()
        if let src = try? RallyCut.source(movement: nil, points: pointsDoc), src.fromHits {
            result = PeopleAnalysis.rebase(result, rallies: src.rallies)
        }
        files.merge(PeopleAnalysis.files(result, stem: stem, video: filename, court: "\(stem).court.json")) { a, _ in a }
        PerfTrace.mark("finish.movement", mv0, now())
        progress(Progress(step: .strokes, fraction: 0.9, detail: String(localized: "画跑动和站位卡片")))
        for (name, png) in PerfTrace.span("finish.cards", { Cards.render(result, stem: stem) }) { files[name] = png }

        // what the website gives the model for the AI report (review.py; numbers and text only)
        let rv0 = now()
        var extras: [(String, JSON)] = []
        if !result.positioning.isEmpty { extras.append(("positioning", .array(result.positioning.map(\.json)))) }
        let rallies = (result.movement["rallies"]?.array ?? []).map { ($0["start_s"]?.double ?? 0, $0["end_s"]?.double ?? 0) }
        let summary = Review.buildSummary(movement: result.movement, source: stem, extras: extras, calib: calib,
                                          shuttle: Review.shuttleStats(rows, fps: fps, rallies: rallies), points: pointsDoc.map(Review.pointsDigest),
                                          technique: techniqueDoc.map { Technique.digest($0) })
        files["\(stem).review.summary.json"] = Data(summary.serialized(indent: 1).utf8)
        files["\(stem).review.request.json"] = Data(Review.requestJSON(summary).serialized(indent: 1).utf8)

        // 教练报告 (`badminton findings` + `badminton coach-report`): what each player's short report may say,
        // the template reports and the prompt that 复制提示词 copies
        let findings = Findings.find(movement: result.movement, positioning: result.positioning.map(\.json), strokes: strokesDoc,
                                     points: pointsDoc, technique: techniqueDoc, sigma: Findings.sigma(fromSummary: summary), source: stem)
        files["\(stem).findings.json"] = Data(findings.serialized(indent: 1).utf8)
        files["\(stem).coach.json"] = Data(CoachReport.document(findings).serialized(indent: 1).utf8)

        // the layers of the 「跑位」 page's half court: stroke positions, ready positions, the 3 x 3 grid, the pair's formations
        files["\(stem).spots.json"] = Data(Spots.json(tracking: result.tracking, smoothed: result.smoothed.map(\.0), inPlay: result.inPlay,
                                                      strokes: strokesDoc?["strokes"]?.array ?? []).serialized(indent: nil).utf8)
        PerfTrace.mark("finish.report", rv0, now())

        // pictures: cover (list), frame (the web's analysis-region editor), court, numbered players
        progress(Progress(step: .pictures, fraction: 0.2, detail: String(localized: "封面和球员编号图")))
        let duration = Double(n) / fps
        let pic0 = now()
        if hasVideo, let img = try? await Self.frameImage(video, at: duration * 0.1) {
            if let j = jpeg(img, width: 640) { files["cover.jpg"] = j }
            if let j = jpeg(img, width: 1280) { files["frame.jpg"] = j }
        }
        if let d = try? Data(contentsOf: courtPNG), let src = CGImageSourceCreateWithData(d as CFData, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let j = jpeg(img, width: 1280) {
            files["court.jpg"] = j
        }
        if hasVideo, let pic = try? await playersPicture(result.tracking, data: data, fps: fps), let j = jpeg(pic, width: 1280) {
            files["players.jpg"] = j
        }

        PerfTrace.mark("finish.pictures", pic0, now())
        // timing note for the 处理 tab and for comparing with the Mac
        var lines = ["设备：\(deviceName())，\(st.size.0)x\(st.size.1)，\(String(format: "%.2f", fps)) 帧/秒，\(n) 帧（\(Fmt.clock(duration))）"]
        if let c = cp.calibration { lines.append("球场标定：\(c)") }
        lines.append(String(format: "逐帧分析 %.1f 分钟（%.2f 倍录像时长）", cp.framesSeconds / 60, cp.framesSeconds / max(duration, 1)))
        if cp.runs > 1 { lines.append("中途停过 \(cp.runs - 1) 次，接着上次分析") }
        if let t = cp.frameTiming { lines.append(t) }
        lines.append(String(format: "%.1f%% 的帧里有球；击球：%@", seenShare * 100, strokeNote))
        lines.append("模型版本：" + modelsLine())
        files["\(stem).device_timing.txt"] = Data(lines.joined(separator: "\n").utf8)
        files["\(stem).models.json"] = Data(modelsDocument().serialized(indent: 1).utf8)

        var out: [URL] = []
        for (name, d) in files.sorted(by: { $0.key < $1.key }) {
            let u = resultsDir.appendingPathComponent(name)
            try d.write(to: u)
            out.append(u)
        }
        // the pictures and slow-motion clips of the strokes with a note (stroke_shots.py): one more pass over the video
        let shots = StrokeShots.picked(techniqueStrokes).isEmpty || !hasVideo ? nil : ShotsJob(strokes: techniqueStrokes, fps: fps, frames: n)
        if shotsNow, let shots {
            out += try await makeShots(shots, progress: progress)
        }
        progress(Progress(step: .pictures, fraction: 1, detail: String(localized: "\(out.count) 个结果文件")))
        return (out, shotsNow ? nil : shots)
    }

    /// The pictures and slow-motion clips of the strokes with a note (stroke_shots.py): one more pass over the video.
    @discardableResult
    private func makeShots(_ job: ShotsJob, progress: @escaping (Progress) -> Void) async throws -> [URL] {
        let noted = StrokeShots.picked(job.strokes).count
        progress(Progress(step: .shots, fraction: 0, detail: String(localized: "从视频里截出有提示的 \(noted) 拍")))
        // iOS sometimes resets its media services in the middle of this pass over a 4K video (seen on
        // an iPhone 16 Pro Max, old and new frame pass alike: AVError.mediaServicesWereReset, -11819).
        // Then the pass is done once more from the start with a new reader; if it fails again the
        // analysis goes on without the clips (as with the rally videos) and says so in device_timing.txt.
        var tries = 0
        while true {
            tries += 1
            do {
                return try await PerfTrace.span("finish.shots") {
                    try await StrokeShots.make(video: video, strokes: job.strokes, fps: job.fps, nFrames: job.frames, dir: resultsDir,
                                               stem: stem, stop: { self.stopped }) { f in
                        progress(Progress(step: .shots, fraction: f, detail: String(localized: "截出有提示的 \(noted) 拍")))
                    }
                }
            } catch let e as NSError where e.domain == AVFoundationErrorDomain && e.code == AVError.mediaServicesWereReset.rawValue {
                if await MainActor.run(body: { UIApplication.shared.applicationState == .background }) {
                    throw CancellationError()  // goes on when the app is opened again
                }
                if tries < 2 { continue }
                // no half-written clips or pictures from the failed passes
                for u in (try? FileManager.default.contentsOfDirectory(at: resultsDir, includingPropertiesForKeys: nil)) ?? []
                where u.lastPathComponent.hasPrefix("\(stem).shot.") { try? FileManager.default.removeItem(at: u) }
                noteTiming(["击球短片没截成：\(e.localizedDescription)"])
                return []
            }
        }
    }

    /// The numbered players (`badminton label`): the frame where most players are seen, a yellow
    /// box and the number over each.
    private func playersPicture(_ tracking: Tracking, data: SkeletonData, fps: Double) async throws -> CGImage? {
        guard !tracking.tracks.isEmpty, !tracking.frame.isEmpty else { return nil }
        var best = 0, bestN = -1
        for i in tracking.frame.indices {
            let n = tracking.tracks.filter { i < $0.seen.count && $0.seen[i] }.count
            if n > bestN { bestN = n; best = i }
        }
        let frameNo = tracking.frame[best]
        guard let img = try await Self.frameImage(video, at: Double(frameNo) / fps) else { return nil }
        let w = img.width, h = img.height
        let scale = CGFloat(h) / 1080
        let r = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
        let ui = r.image { ctx in
            UIImage(cgImage: img).draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            let yellow = UIColor(red: 1, green: 1, blue: 0, alpha: 1)
            for t in tracking.tracks {
                guard best < t.detIndex.count, t.detIndex[best] >= 0, best < data.bbox.count else { continue }
                let b = data.bbox[best][t.detIndex[best]]
                guard b[0].isFinite else { continue }
                let rect = CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1])
                ctx.cgContext.setStrokeColor(yellow.cgColor)
                ctx.cgContext.setLineWidth(max(1, 2 * scale))
                ctx.cgContext.stroke(rect)
                let label = "\(t.id)" as NSString
                let font = UIFont.systemFont(ofSize: 44 * scale, weight: .heavy)
                let at = CGPoint(x: rect.minX, y: max(4, rect.minY - 54 * scale))
                label.draw(at: at, withAttributes: [.font: font, .foregroundColor: UIColor.black, .strokeColor: UIColor.black, .strokeWidth: 12])
                label.draw(at: at, withAttributes: [.font: font, .foregroundColor: yellow])
            }
        }
        return ui.cgImage
    }

    /// One frame of the recording (upright, SDR) as a picture.
    static func frameImage(_ video: URL, at t: Double) async throws -> CGImage? {
        let reader = try await FrameReader(url: video, startS: max(0, t))
        defer { reader.cancel() }
        guard let (_, sb) = try reader.nextSample() else { return nil }
        let pb = try reader.upright(sb)
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb),
              let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        return ctx.makeImage()
    }
}

/// The steps the app shows (and sends to the website as the job's progress, like the Mac node's).
enum DeviceStep: String, CaseIterable, Codable {
    case calibrate, background, frames, people, shuttle, strokes, points, technique, shots, pictures, video, upload

    var label: String {
        switch self {
        case .calibrate: return String(localized: "标定球场")
        case .background: return String(localized: "准备找球")
        case .frames: return String(localized: "逐帧找人和球")
        case .people: return String(localized: "跑动和站位")
        case .shuttle: return String(localized: "球的轨迹")
        case .strokes: return String(localized: "击球和类型")
        case .points: return String(localized: "回合得失分")
        case .technique: return String(localized: "击球动作")
        case .shots: return String(localized: "逐拍截图")
        case .pictures: return String(localized: "封面和卡片")
        case .video: return String(localized: "剪回合视频")
        case .upload: return String(localized: "上传结果")
        }
    }
}

/// The frames' rate and size, kept for `refinish` (which has no video to ask).
struct FrameMeta: Codable {
    var fps: Double
    var width: Int
    var height: Int
    var frames: Int
    static func load(_ url: URL) -> FrameMeta? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(FrameMeta.self, from: $0) } }
    func save(_ url: URL) throws { try JSONEncoder().encode(self).write(to: url) }
}

/// Calls `body` with the frame's pixels (BGRA), locked for reading.
func withPixels<T>(_ pb: CVPixelBuffer, _ body: (PixelImage) throws -> T) rethrows -> T {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    return try body(PixelImage(width: w, height: h, bytesPerRow: bpr, order: .bgra, data: UnsafeBufferPointer(start: base, count: bpr * h)))
}

/// JPEG of a picture, scaled to `width` (never up), quality 0.82.
func jpeg(_ img: CGImage, width: Int) -> Data? {
    var pic = img
    if img.width > width {
        let h = Int((Double(img.height) * Double(width) / Double(img.width)).rounded())
        guard let ctx = CGContext(data: nil, width: width, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: h))
        guard let s = ctx.makeImage() else { return nil }
        pic = s
    }
    let data = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dst, pic, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
    return CGImageDestinationFinalize(dst) ? data as Data : nil
}


extension DeviceAnalysis {
    /// A tree model of the downloaded models (ModelStore: <name>.json, trained on FineBadminton-20K, Apache-2.0);
    /// nil when the version has none or it does not fit, and then Hits runs without it, as on the Mac.
    static func bundledTrees(_ name: String, features: [String]) -> TreeModel? {
        guard let url = ModelStore.installedDir?.appendingPathComponent(name + ".json"),
              let text = try? String(contentsOf: url, encoding: .utf8),
              let doc = try? JSON.parse(text) else { return nil }
        return try? TreeModel(json: doc, features: features)
    }
}

/// One line of the frame pass (DeviceAnalysis.frames): work items run one after another, in the order
/// they were added, on a queue of their own. At most `depth` items that hold a decoded frame wait at a
/// time (the decoder waits for the line otherwise). After the first error the rest are skipped and
/// `check` throws it.
final class FrameLine: @unchecked Sendable {
    private let queue: DispatchQueue
    private let slots: DispatchSemaphore
    private let lock = NSLock()
    private var error: Error?
    private let label: String

    init(label: String, depth: Int) {
        self.label = label
        queue = DispatchQueue(label: "dev.llmat.badmintonanalysis.frames.\(label)", qos: .userInitiated)
        slots = DispatchSemaphore(value: depth)
    }

    func add(holding: Bool = true, _ work: @escaping () throws -> Void) {
        // the performance test (PerfTrace): how long the caller waited for a free slot (the line was full),
        // when the item was handed over, started and done. Only timestamps.
        let traced = holding && PerfTrace.on
        let w0 = traced ? now() : 0
        if holding { slots.wait() }
        let handed = traced ? now() : 0
        if traced { PerfTrace.mark("wait." + label, w0, handed) }
        let box = WorkBox(work)
        queue.async { [self] in
            defer { if holding { slots.signal() } }
            lock.lock(); let failed = error != nil; lock.unlock()
            if failed { return }
            if traced { pthread_setname_np("ba." + label) }  // so the test's thread list can tell the lines apart
            let c0 = traced ? PerfTrace.threadCPU() : 0, t0 = traced ? now() : 0
            do { try box.work() } catch { lock.lock(); self.error = self.error ?? error; lock.unlock() }
            if traced { PerfTrace.mark("line." + label, t0, now(), cpu: PerfTrace.threadCPU() - c0, extra: handed) }
        }
    }

    /// Waits until everything added so far is done.
    func drain() { queue.sync {} }

    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if let error { throw error }
    }

    private final class WorkBox: @unchecked Sendable {
        let work: () throws -> Void
        init(_ w: @escaping () throws -> Void) { work = w }
    }
}

/// Where the frame pass spends its time (milliseconds, all frames of this run), for device_timing.txt.
final class FrameClock: @unchecked Sendable {
    var decode = 0.0, shrink = 0.0, tracknet = 0.0, merge = 0.0, appearance = 0.0
    var shrinkOnGPU = false
    var stagePrep = 0.0, stageModels = 0.0, stagePost = 0.0  // busy time of the people line's three stages
    private let lock = NSLock()

    func add(_ k: ReferenceWritableKeyPath<FrameClock, Double>, _ ms: Double) {
        lock.lock(); self[keyPath: k] += ms; lock.unlock()
    }

    /// The people line's own counters as of now (called on that line after each frame), so that
    /// `snapshot` can be read from the decoding loop without touching the models.
    private var people = (prep: 0.0, det: 0.0, pose: 0.0, frames: 0)
    func note(_ m: PersonModels) {
        lock.lock(); people = (m.allPrepMs, m.detMs, m.poseMs, m.frames); lock.unlock()
    }

    /// The running totals, for the performance panel (PerfMonitor). Only reads.
    func snapshot(frames: Int, detectorOnGPU: Bool) -> PerfSnapshot {
        lock.lock(); defer { lock.unlock() }
        return PerfSnapshot(t: ProcessInfo.processInfo.systemUptime, frames: frames, decode: decode, shrink: shrink,
                            tracknet: tracknet, merge: merge, prep: people.prep, det: people.det, pose: people.pose,
                            appearance: appearance, peopleFrames: people.frames, detectorOnGPU: detectorOnGPU)
    }

    func set(shrinkOnGPU on: Bool) {
        lock.lock(); shrinkOnGPU = on; lock.unlock()
    }

    func summary(frames: Int, seconds: Double, models: PersonModels, detectorUnits: MLComputeUnits) -> String {
        lock.lock(); defer { lock.unlock() }
        let n = Double(max(frames, 1)), p = Double(max(models.frames, 1))
        let shuttle = (shrink + tracknet + merge) / n
        let stages = [stagePrep, stageModels, stagePost].map { $0 / p }
        let other = max(0, stages[1] - (models.detMs + models.poseMs + models.prepMs) / p)
        return String(format: """
            本次逐帧 %d 帧，%.1f 帧/秒（三条线同时跑，最慢的一条决定速度）\n\
            解码线：每帧 %.1f ms\n\
            找球线：每帧 %.1f ms = 缩图 %.1f（%@）+ TrackNet %.1f + 合并找峰 %.1f\n\
            找人线：每帧 %.1f ms（每 2 帧一次，分三段同时跑，最慢的一段决定速度：\
            检测的输入 %.1f ｜检测和骨架 %.1f = 检测 %.1f（%@）+ 骨架的输入 %.1f + 骨架 %.1f（平均 %.1f 人）+ 其他 %.1f ｜颜色、缩略图和记录 %.1f）
            """,
            frames, Double(frames) / max(seconds, 0.001),
            decode / n,
            shuttle, shrink / n, shrinkOnGPU ? "GPU" : "CPU", tracknet / n, merge / n,
            stages.max()! * p / n, stages[0], stages[1], models.detMs / p, detectorUnits == .cpuAndGPU ? "GPU" : "神经引擎",
            models.prepMs / p, models.poseMs / p, Double(models.persons) / p, other, stages[2])
    }
}

/// The frame pass's models, loaded ahead (DeviceAnalysis.run loads them while the court is found).
struct FrameModels: @unchecked Sendable {
    let people: PersonModels
    let tracknet: TrackNetModel
    init() throws {
        people = try PersonModels()
        tracknet = try TrackNetModel()
    }
}

/// The progress of steps running at the same time: a hidden step's progress is kept, not shown, until
/// `show` brings it forward (then its latest is shown at once).
final class ProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var hidden: Set<DeviceStep> = []
    private var last: [DeviceStep: DeviceAnalysis.Progress] = [:]
    private let out: (DeviceAnalysis.Progress) -> Void

    init(_ out: @escaping (DeviceAnalysis.Progress) -> Void) { self.out = out }

    func send(_ p: DeviceAnalysis.Progress) {
        lock.lock()
        last[p.step] = p
        let show = !hidden.contains(p.step)
        lock.unlock()
        if show { out(p) }
    }

    func hide(_ step: DeviceStep) { lock.lock(); hidden.insert(step); lock.unlock() }

    func show(_ step: DeviceStep) {
        lock.lock()
        let was = hidden.remove(step) != nil
        let p = last[step]
        lock.unlock()
        if was, let p { out(p) }
    }
}

/// Notes collected from tasks running at the same time.
final class Notes: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [String] = []
    func append(_ s: String) { lock.lock(); v.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return v }
}

/// How far each of several videos cut at the same time has got (seconds of output), summed for the progress.
final class Fractions: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [Double]
    init(_ n: Int) { v = Array(repeating: 0, count: n) }
    @discardableResult
    func set(_ k: Int, _ x: Double) -> Double { lock.lock(); defer { lock.unlock() }; v[k] = x; return v.reduce(0, +) }
}
