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
    /// strokes.mp4, strokes.state.json, skeleton.npz, strokes.json for the website's stroke labelling (StrokePack)
    var labelPackDir: URL { dir.appendingPathComponent("labelpack", isDirectory: true) }
    /// Settings 「分析时做击球类型标注材料」 (on unless turned off)
    static var makeLabelPack: Bool { UserDefaults.standard.object(forKey: "makeLabelPack") as? Bool ?? true }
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
        return try await finish(calib: calib, courtJSON: courtJSON, state: nil, progress: progress)
    }

    func run(progress: @escaping (Progress) -> Void) async throws -> [URL] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cp.runs += 1
        save()
        if cp.stage == .calibrate {
            let t0 = Date()
            try await calibrate(progress)
            cp.seconds["calibrate"] = Date().timeIntervalSince(t0)
            cp.stage = .background
            save()
        }
        let courtJSON = try Data(contentsOf: courtURL)
        let calib = try CourtCalibration.load(json: courtJSON)
        if cp.stage == .background {
            let t0 = Date()
            try await background(progress)
            cp.seconds["background"] = Date().timeIntervalSince(t0)
            cp.stage = .frames
            save()
        }
        var state: FrameState?
        if cp.stage == .frames {
            state = try await frames(calib: calib, progress: progress)
            cp.stage = .finish
            save()
        }
        if cp.stage == .finish || cp.stage == .done {
            let t0 = Date()
            _ = try await finish(calib: calib, courtJSON: courtJSON, state: state, progress: progress)
            cp.seconds["finish"] = Date().timeIntervalSince(t0)
            cp.stage = .video
            save()
        }
        if cp.stage == .video {
            let t0 = Date()
            try await rallyVideos(progress)
            cp.seconds["video"] = (cp.seconds["video"] ?? 0) + Date().timeIntervalSince(t0)
            cp.stage = .done
            save()
        }
        return ((try? FileManager.default.contentsOfDirectory(at: resultsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: 5. the rally videos

    /// rallies.mp4 and longest.mp4 (`badminton cut`, RallyVideoWriter). One that is already written is
    /// kept, so a run cut off in the middle only redoes the video it was on. A video that cannot be
    /// written does not fail the analysis (as on the Mac): the note goes into device_timing.txt.
    /// In the background a failure (iOS may refuse the encoder) pauses instead, to try again in the app.
    private func rallyVideos(_ progress: @escaping (Progress) -> Void) async throws {
        let movementURL = resultsDir.appendingPathComponent("\(stem).movement.json")
        guard let d = try? Data(contentsOf: movementURL), let mv = try? JSON.parse(String(decoding: d, as: UTF8.self)) else { return }
        let rallies = RallyCut.rallies(movement: mv)
        guard !rallies.isEmpty else { return }
        let probe = try await FrameReader(url: video)
        let duration = probe.durationS
        probe.cancel()
        var jobs: [(String, String, [RallyCut.Clip])] = [
            ("rallies", "剪只有回合的精简版", RallyCut.plan(rallies, durationS: duration)),
        ]
        if RallyCut.top > 0 {
            let idx = RallyCut.longest(rallies, top: RallyCut.top)
            jobs.append(("longest", "剪最长的 \(idx.count) 个回合", RallyCut.plan(idx.map { rallies[$0] }, durationS: duration, numbers: idx.map { $0 + 1 })))
        }
        let writer = RallyVideoWriter(video: video, firstPTS: cp.firstPTS ?? 0) { [weak self] in self?.stopped ?? true }
        let weights = jobs.map { max(1, $0.2.reduce(0) { $0 + $1.durationS }) }
        let all = weights.reduce(0, +)
        var before = 0.0
        var notes: [String] = []
        for ((name, text, clips), w) in zip(jobs, weights) {
            defer { before += w }
            let out = resultsDir.appendingPathComponent("\(stem).\(name).mp4")
            if FileManager.default.fileExists(atPath: out.path) { continue }
            let t0 = Date()
            do {
                try await writer.write(clips, totalRallies: rallies.count, to: out) { f in
                    progress(Progress(step: .video, fraction: (before + f * w) / all, detail: text + String(format: " %d%%", Int(f * 100))))
                }
                let mb = Double((try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0) / 1e6
                notes.append(String(format: "%@.mp4：%d 段 %.0f 秒，%.1f MB，用时 %.0f 秒", name, clips.count, w, mb, Date().timeIntervalSince(t0)))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if await MainActor.run(body: { UIApplication.shared.applicationState == .background }) {
                    throw CancellationError()  // goes on when the app is opened again
                }
                notes.append("\(name).mp4 没剪成：\(error.localizedDescription)")
            }
        }
        let timing = resultsDir.appendingPathComponent("\(stem).device_timing.txt")
        if !notes.isEmpty, let old = try? String(contentsOf: timing, encoding: .utf8) {
            try? (old + "\n" + notes.joined(separator: "\n")).write(to: timing, atomically: true, encoding: .utf8)
        }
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

    private func background(_ progress: @escaping (Progress) -> Void) async throws {
        if FileManager.default.fileExists(atPath: backgroundURL.path) { return }
        let reader = try await FrameReader(url: video)
        defer { reader.cancel() }
        let n = reader.frameCountEstimate
        let wanted = Set(RGBImage.medianFrames(frameCount: n))
        var imgs: [RGBImage] = []
        while let (i, sb) = try reader.nextSample() {
            if stopped { throw CancellationError() }
            if i % 60 == 0 { progress(Progress(step: .background, fraction: Double(i) / Double(max(n, 1)), detail: "读第 \(i)/\(n) 帧")) }
            guard wanted.contains(i) else { continue }
            let pb = try reader.upright(sb)
            imgs.append(withPixels(pb) { RGBImage.modelInput($0) })
        }
        guard !imgs.isEmpty else { throw AnalysisError("读不出录像的画面") }
        progress(Progress(step: .background, fraction: 0.97, detail: "算 \(imgs.count) 帧的中值"))
        let med = RGBImage.median(imgs)
        try Data(med.data).write(to: backgroundURL)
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

    private func frames(calib: CourtCalibration, progress: @escaping (Progress) -> Void) async throws -> FrameState {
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

        let models = try PersonModels()
        let tracknet = try TrackNetModel()
        let bgData = try Data(contentsOf: backgroundURL)
        let bgPlanes = TrackNetModel.planes(RGBImage(width: ShuttleNet.width, height: ShuttleNet.height, data: [UInt8](bgData)))
        let reader = try await FrameReader(url: video, startS: startS)
        defer { reader.cancel() }
        let roi = people.roi, filter = people.boxFilter()

        var window: [[Float]] = []
        var pending: [[[Float]]] = []
        let ensemble = WindowEnsemble()
        var nextMerged = start
        var seen = 0  // frames fed to TrackNet in this run
        var last = start - 1
        let skipBelow = cp.merged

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
            let out = try autoreleasepool { try tracknet.run(pending) }
            pending.removeAll(keepingCapacity: true)
            for w in out { try emit(ensemble.push(w)) }
        }
        var recentPTS: [Int: Double] = [:]  // frame number → presentation time, the last frames read
        func commit() throws {
            cp.peopleBytes = try peopleLog.commit()
            cp.shuttleBytes = try shuttleLog.commit()
            cp.merged = peaks.count
            let r = restartFrame()
            if let p = recentPTS[r] { cp.restartFrame = r; cp.restartPTS = p }
            save()
        }

        let t0 = Date()
        let secondsBefore = cp.framesSeconds
        var lastCommit = Date(), lastReport = Date.distantPast
        var detMs = 0.0
        var framesThisRun = 0
        var firstK: Int?
        do {
            while true {
                if stopped { throw CancellationError() }
                guard let (k, sb) = try reader.nextSample() else { break }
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
                let pb = try reader.upright(sb)
                try withPixels(pb) { img in
                    // TrackNet: every frame
                    window.append(TrackNetModel.planes(RGBImage.modelInput(img)))
                    if window.count > ShuttleNet.seqLen { window.removeFirst() }
                    seen += 1
                    if window.count == ShuttleNet.seqLen {
                        pending.append([bgPlanes] + window)
                        if pending.count == tracknet.batch { try runPending() }
                    }
                    // people: every 2nd frame, unless an earlier run did this frame
                    if i >= cp.decoded {
                        if people.shouldProcess(frameIndex: i) {
                            let d0 = now()
                            let pose = try autoreleasepool { try models(img, roi: roi, filter: filter) }
                            detMs += now() - d0
                            people.add(frameIndex: i, pose: pose, image: img)
                            PeopleLog.write(peopleLog, frame: i, pose: pose, appearance: people.lastAppearance)
                        }
                        cp.decoded = i + 1
                    }
                }
                last = i
                framesThisRun += 1
                if Date().timeIntervalSince(lastCommit) > 15 {
                    cp.framesSeconds = secondsBefore + Date().timeIntervalSince(t0)
                    try commit()
                    lastCommit = Date()
                }
                if Date().timeIntervalSince(lastReport) > 1 {
                    lastReport = Date()
                    let el = Date().timeIntervalSince(t0)
                    let rate = el > 5 ? Double(framesThisRun) / el : nil
                    let left = rate.map { Double(max(0, estimate - i)) / $0 }
                    progress(Progress(step: .frames, fraction: Double(i + 1) / Double(max(estimate, 1)),
                                      detail: "第 \(i + 1)/\(estimate) 帧" + (rate.map { String(format: " · %.1f 帧/秒", $0) } ?? "")
                                          + (cp.runs > 1 ? "（接着上次）" : ""),
                                      framesPerSecond: rate, etaSeconds: left.map { $0 + 60 }))
                }
                if ProcessInfo.processInfo.thermalState == .critical {  // too hot: let it cool rather than be throttled hard
                    try await Task.sleep(for: .seconds(5))
                }
            }
        } catch {
            cp.framesSeconds = secondsBefore + Date().timeIntervalSince(t0)
            try? commit()  // keep what was done; the next run goes on from here
            throw error
        }
        let total = last + 1
        // the end: a video shorter than one window is padded with its last frame, then the open windows
        if seen > 0 && seen < ShuttleNet.seqLen && start == 0 {
            while window.count < ShuttleNet.seqLen { window.append(window[window.count - 1]) }
            pending.append([bgPlanes] + window)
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

    private func finish(calib: CourtCalibration, courtJSON: Data, state given: FrameState?,
                        progress: @escaping (Progress) -> Void) async throws -> [URL] {
        var st = given
        if st == nil {  // a new run: read the logs back
            progress(Progress(step: .people, fraction: 0, detail: "读回上次的结果"))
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
        progress(Progress(step: .people, fraction: 0.1, detail: "跟踪球员、算跑动和站位"))
        let result = st.people.finish(names: names)
        files.merge(PeopleAnalysis.files(result, stem: stem, video: filename, court: "\(stem).court.json")) { a, _ in a }
        progress(Progress(step: .people, fraction: 0.6, detail: "画跑动和站位卡片"))
        for (name, png) in Cards.render(result, stem: stem) { files[name] = png }
        files["\(stem).court.json"] = courtJSON

        // shuttle path
        progress(Progress(step: .shuttle, fraction: 0.1, detail: "从每帧的候选点连出球路"))
        let data = st.people.skeleton
        var peaks = st.peaks, candidates = st.candidates
        if let region {  // heatmap pixels of the full frame (512 x 288), like shuttle --region
            peaks = peaks.map { $0.filter { region.containsPx($0.0, $0.1, size: (512, 288)) } }
            candidates = candidates.map { $0.filter { $0.count >= 2 && region.containsPx($0[0], $0[1], size: (512, 288)) } }
        }
        let rows: [ShuttleRow], measured: [Bool]
        if ShuttleTracks.judgesCourts(calib) {
            let hands = ShuttleTracks.hands(data, calib: calib, frames: n)
            (rows, measured) = ShuttleTracks.rowsFromPeaks(peaks, frameSize: st.size, calib: calib, fps: fps, frameStep: 1,
                                                           frames: n, hands: hands)
        } else {
            let cands = candidates.map { $0.map { ShuttleCandidate($0[0], $0[1], $0[2]) } }
            (rows, measured) = ShuttlePath.rowsFromCandidates(cands, frameSize: st.size, calib: calib, fps: fps, frames: n)
        }
        files["\(stem).shuttle.csv"] = Data(ShuttleCSV.write(rows, measured: measured).utf8)
        let seenShare = rows.isEmpty ? 0 : Double(rows.filter { $0.visible != 0 }.count) / Double(rows.count)

        // hits, stroke types, points
        var strokeNote = ""
        var pointsDoc: JSON? = nil
        var techniqueDoc: JSON? = nil
        var techniqueStrokes: [Technique.Stroke] = []
        var strokesDoc: JSON? = nil
        let perSide = result.playersPerSide
        progress(Progress(step: .strokes, fraction: 0.1, detail: "找击球"))
        var hitOpts = Hits.Options()
        hitOpts.model = Self.bundledTrees("hit_classifier", features: Hits.features)
        hitOpts.sideModel = Self.bundledTrees("hit_side_model", features: Hits.sideFeatureNames)
        let (hits, ctx) = Hits.run(rows: rows, measured: measured, data: data, court: calib, playersPerSide: perSide, opts: hitOpts)
        let shuttle = ShuttleCSV.positions(rows, frames: (data.frame.last ?? 0) + 1)
        if let bst = BSTModel() {
            let prep = Strokes.prepare(data, ctx.tracking, hits: hits.map { Strokes.HitIn(frame: $0.frame, playerID: $0.playerID, side: $0.side) },
                                       shuttle: shuttle, calib: calib, fps: fps)
            var probs: [[Double]] = []
            for (k, clip) in prep.clips.enumerated() {
                if stopped { throw CancellationError() }
                if k % 20 == 0 { progress(Progress(step: .strokes, fraction: 0.2 + 0.7 * Double(k) / Double(max(1, prep.clips.count)), detail: "认第 \(k + 1)/\(prep.clips.count) 拍的类型")) }
                probs.append(try bst.probs(clip))
            }
            let strokes = Strokes.classify(prep, probs: probs, data: data, fps: fps)
            let doc = Strokes.json(strokes, fps: fps, video: filename, weights: ["bst_CG_AP_JnB_bone.pt"])
            files["\(stem).strokes.json"] = Data(doc.serialized(indent: 1).utf8)
            strokesDoc = doc
            strokeNote = "\(strokes.count) 拍"
            progress(Progress(step: .points, fraction: 0.3, detail: "判断每个回合谁得分"))
            let tracking = PlayerTracker.track(data, calib: calib, playersPerSide: perSide)
            let pts = Points.run(strokes: doc["strokes"]?.array ?? [], fps: fps, shuttle: shuttle, data: data, tracking: tracking,
                                 court: calib, playersPerSide: perSide, labels: rallyLabels, video: filename)
            files["\(stem).points.json"] = Data(pts.serialized(indent: 1).utf8)
            pointsDoc = pts
            // 逐拍分析 (`badminton technique`): the near-court player's strokes against the pro reference
            progress(Progress(step: .technique, fraction: 0.2, detail: "量每一拍的动作，和职业比"))
            let reference = Technique.bundledReference()
            let tq = Technique.analyse(data, tracking: tracking, strokes: doc["strokes"]?.array ?? [], fps: fps,
                                       reference: reference, shuttle: shuttle)
            let tqDoc = Technique.json(tq, fps: fps, video: filename, inputs: .object([("strokes", .string("\(stem).strokes.json"))]),
                                       reference: reference, referenceName: reference == nil ? nil : Technique.referenceFileName)
            files["\(stem).technique.json"] = Data(tqDoc.serialized(indent: 1).utf8)
            techniqueDoc = tqDoc
            techniqueStrokes = tq
            strokeNote += "，\(tq.filter { $0.m.ok }.count) 拍算出了动作，\(StrokeShots.picked(tq).count) 拍有提示"
        } else {
            strokeNote = "App 里没有击球类型模型，跳过"
        }

        // what the website gives the model for the AI report (review.py; numbers and text only)
        var extras: [(String, JSON)] = []
        if !result.positioning.isEmpty { extras.append(("positioning", .array(result.positioning.map(\.json)))) }
        let rallies = (result.movement["rallies"]?.array ?? []).map { ($0["start_s"]?.double ?? 0, $0["end_s"]?.double ?? 0) }
        let summary = Review.buildSummary(movement: result.movement, source: stem, extras: extras, calib: calib,
                                          shuttle: Review.shuttleStats(rows, fps: fps, rallies: rallies), points: pointsDoc.map(Review.pointsDigest),
                                          technique: techniqueDoc.map { Technique.digest($0) })
        files["\(stem).review.summary.json"] = Data(summary.serialized(indent: 1).utf8)
        files["\(stem).review.request.json"] = Data(Review.requestJSON(summary).serialized(indent: 1).utf8)

        // pictures: cover (list), frame (the web's analysis-region editor), court, numbered players
        progress(Progress(step: .pictures, fraction: 0.2, detail: "封面和球员编号图"))
        let duration = Double(n) / fps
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

        // timing note for the 处理 tab and for comparing with the Mac
        var lines = ["设备：\(deviceName())，\(st.size.0)x\(st.size.1)，\(String(format: "%.2f", fps)) 帧/秒，\(n) 帧（\(Fmt.clock(duration))）"]
        if let c = cp.calibration { lines.append("球场标定：\(c)") }
        lines.append(String(format: "逐帧分析 %.1f 分钟（%.2f 倍录像时长）", cp.framesSeconds / 60, cp.framesSeconds / max(duration, 1)))
        if cp.runs > 1 { lines.append("中途停过 \(cp.runs - 1) 次，接着上次分析") }
        lines.append(String(format: "%.1f%% 的帧里有球；击球：%@", seenShare * 100, strokeNote))
        files["\(stem).device_timing.txt"] = Data(lines.joined(separator: "\n").utf8)

        var out: [URL] = []
        for (name, d) in files.sorted(by: { $0.key < $1.key }) {
            let u = resultsDir.appendingPathComponent(name)
            try d.write(to: u)
            out.append(u)
        }
        // the pictures and slow-motion clips of the strokes with a note (stroke_shots.py): one more pass over the video
        let noted = StrokeShots.picked(techniqueStrokes).count
        if noted > 0 && hasVideo {
            progress(Progress(step: .shots, fraction: 0, detail: "从视频里截出有提示的 \(noted) 拍"))
            let shots = try await StrokeShots.make(video: video, strokes: techniqueStrokes, fps: fps, nFrames: n, dir: resultsDir, stem: stem,
                                                   stop: { self.stopped }) { f in
                progress(Progress(step: .shots, fraction: f, detail: "截出有提示的 \(noted) 拍"))
            }
            out += shots
        }
        // the website's stroke-type labelling material (stroke_pack.py), while the video is here
        if hasVideo, Self.makeLabelPack, let doc = strokesDoc, !(doc["strokes"]?.array ?? []).isEmpty {
            progress(Progress(step: .labels, fraction: 0, detail: "切每一拍的标注小视频"))
            let packDir = labelPackDir
            try? FileManager.default.removeItem(at: packDir)
            try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)
            let made = try await StrokePack.make(video: video, strokesDoc: doc, data: data, tracking: result.tracking, fps: fps, nFrames: n,
                                                 dir: packDir, filename: filename, stop: { self.stopped }) { f in
                progress(Progress(step: .labels, fraction: f, detail: "切每一拍的标注小视频"))
            }
            if !made.isEmpty {  // what training on the labels needs besides them (the Mac has no video of it)
                try data.npz().write(to: packDir.appendingPathComponent("skeleton.npz"))
                try Data(doc.serialized(indent: 1).utf8).write(to: packDir.appendingPathComponent("strokes.json"))
            }
        }
        progress(Progress(step: .pictures, fraction: 1, detail: "\(out.count) 个结果文件"))
        return out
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
    case calibrate, background, frames, people, shuttle, strokes, points, technique, shots, labels, pictures, video, upload

    var label: String {
        switch self {
        case .calibrate: return "标定球场"
        case .background: return "准备找球"
        case .frames: return "逐帧找人和球"
        case .people: return "跑动和站位"
        case .shuttle: return "球的轨迹"
        case .strokes: return "击球和类型"
        case .points: return "回合得失分"
        case .technique: return "击球动作"
        case .shots: return "逐拍截图"
        case .labels: return "击球标注材料"
        case .pictures: return "封面和卡片"
        case .video: return "剪回合视频"
        case .upload: return "上传结果"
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
