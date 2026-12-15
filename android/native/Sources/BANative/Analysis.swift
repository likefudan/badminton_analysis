import AnalysisKit
import Foundation

/// The whole analysis of one recording on the phone: the iPhone's DeviceAnalysis (ios/BadmintonAnalysis/
/// Analysis/DeviceAnalysis.swift) with the NDK decoder and LiteRT. Steps and files are the same:
///
/// 1. court calibration; 2. TrackNet's background (median of the sampled frames); 3. one pass over the frames
/// (detection + pose every 2nd frame, TrackNet every frame, three lines at once); 4. tracking, movement,
/// positioning, the shuttle path, hits, stroke types, points, technique, the AI report's inputs, findings, spots.
///
/// The video steps (full.mp4, the rally videos, the stroke pictures and clips) and the pictures (cover, players,
/// court) are the app's (Kotlin, Media3): this returns what they need (pictures.json, cut.json, shots.json).
/// Everything is written to the job folder as it goes (checkpoint.json, people.log, shuttle.log), so a run that
/// is cut off goes on where it stopped.
///
/// Not ported: the movement / positioning PNG cards (the app draws the cards from the JSON), the GPU shrink
/// (the CPU path gives the same bytes), the performance trace.
final class Analysis {
    struct Models {
        var tracknet: String, detector: String, poseB1: String, poseB4: String
        var bst: String?
        var treesDir: String?     // hit_classifier.json, hit_side_model.json
        var version: String?      // the installed models' version (models.json)
        var accelerator = "best"  // best | npu | gpu | cpu
    }

    let dir: URL
    let video: String
    let stem: String
    let filename: String
    let singles: Bool
    let models: Models
    var names: [Int: String] = [:]
    var rallyLabels: [(frame: Int, winner: String)] = []
    var rallySpans: [Points.UserSpan] = []
    var region: Region?
    var device = "Android"
    var appVersion = "?"

    private let lock = NSLock()
    private var stopFlag = false
    private var progressJSON: JSON = .object([])
    private var cp: Checkpoint
    private var cpURL: URL { dir.appendingPathComponent("checkpoint.json") }
    var resultsDir: URL { dir.appendingPathComponent("results", isDirectory: true) }
    private var courtURL: URL { dir.appendingPathComponent("\(stem).court.json") }
    private var courtPNG: URL { dir.appendingPathComponent("\(stem).court.png") }
    private var backgroundURL: URL { dir.appendingPathComponent("background.rgb") }
    private var peopleURL: URL { dir.appendingPathComponent("people.log") }
    private var shuttleURL: URL { dir.appendingPathComponent("shuttle.log") }
    private var metaURL: URL { dir.appendingPathComponent("frames.json") }

    init(dir: URL, video: String, filename: String, singles: Bool, models: Models) {
        self.dir = dir
        self.video = video
        self.filename = filename
        self.stem = (filename as NSString).deletingPathExtension
        self.singles = singles
        self.models = models
        cp = Checkpoint.load(dir.appendingPathComponent("checkpoint.json")) ?? Checkpoint()
    }

    var checkpoint: Checkpoint { cp }

    func stop() { lock.lock(); stopFlag = true; lock.unlock() }
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return stopFlag }

    /// The latest progress: {"step", "fraction", "detail", "fps"?, "eta_s"?}.
    var progress: JSON { lock.lock(); defer { lock.unlock() }; return progressJSON }
    private func report(_ step: String, _ fraction: Double, _ detail: String, fps: Double? = nil, eta: Double? = nil) {
        var o: [(String, JSON)] = [("step", .string(step)), ("fraction", .double(min(1, max(0, fraction)))), ("detail", .string(detail))]
        if let fps { o.append(("fps", .double(fps))) }
        if let eta { o.append(("eta_s", .double(eta))) }
        lock.lock(); progressJSON = .object(o); lock.unlock()
    }

    private func save() { try? cp.save(cpURL) }

    /// Runs (or goes on with) steps 1-4. Ends with the checkpoint at stage `.video`: the app then makes the
    /// videos and pictures and calls `markDone`.
    func run() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cp.runs += 1
        save()
        if cp.stage == .calibrate {
            let t0 = Date()
            try calibrate()
            cp.seconds["calibrate"] = Date().timeIntervalSince(t0)
            cp.stage = .background
            save()
        }
        let courtJSON = try Data(contentsOf: courtURL)
        let calib = try CourtCalibration.load(json: courtJSON)
        if cp.stage == .background {
            let t0 = Date()
            try background()
            cp.seconds["background"] = Date().timeIntervalSince(t0)
            cp.stage = .frames
            save()
        }
        var state: FrameState?
        if cp.stage == .frames {
            state = try frames(calib: calib)
            cp.stage = .finish
            save()
        }
        if cp.stage == .finish {
            let t0 = Date()
            try finish(calib: calib, courtJSON: courtJSON, state: state)
            cp.seconds["finish"] = Date().timeIntervalSince(t0)
            cp.stage = .video
            save()
        }
    }

    /// 「重跑后处理」 without the video: step 4 again from the logs with `names`, `rallyLabels`, `rallySpans`.
    func refinish() throws {
        guard let courtJSON = try? Data(contentsOf: courtURL), let calib = try? CourtCalibration.load(json: courtJSON) else {
            throw BridgeError("这台手机上没有这段录像的球场标定")
        }
        guard cp.totalFrames != nil, FileManager.default.fileExists(atPath: metaURL.path) else { throw BridgeError("这台手机上没有这段录像的逐帧结果") }
        try finish(calib: calib, courtJSON: courtJSON, state: nil)
    }

    /// The app made the videos: the analysis is done; `seconds` = how long the video step took.
    func markDone(videoSeconds: Double?) {
        if let s = videoSeconds { cp.seconds["video"] = (cp.seconds["video"] ?? 0) + s }
        cp.stage = .done
        save()
    }

    // MARK: 1. court

    private func calibrate() throws {
        if FileManager.default.fileExists(atPath: courtURL.path) {
            if cp.calibration == nil { cp.calibration = ManualCourt.note(dir: dir) }  // placed by hand
            return
        }
        let cal = CourtAutoCalibration(video: video)
        cal.stopped = { [weak self] in self?.stopped ?? true }
        let res: CourtAutoCalibration.Result
        do {
            res = try cal.run { text, f in self.report("calibrate", f, text) }
        } catch let need as ManualCourtNeeded {
            try ManualCourt.prepare(dir: dir, need)
            throw need
        }
        try RawPicture.write(res.preview, to: courtPNG)
        try res.courtJSON.write(to: courtURL)
        cp.calibration = res.summary
    }

    // MARK: 2. TrackNet's background

    private func background() throws {
        if FileManager.default.fileExists(atPath: backgroundURL.path) { return }
        let reader = try FrameReader(path: video)
        let n = reader.frameCountEstimate
        let wanted = Set(RGBImage.medianFrames(frameCount: n))
        var imgs: [RGBImage] = []
        let last = wanted.max() ?? 0
        while let (i, f) = try reader.next() {
            if stopped { throw CancellationError() }
            if i % 60 == 0 { report("background", Double(i) / Double(max(n, 1)), "读第 \(i)/\(n) 帧") }
            if wanted.contains(i) { imgs.append(f.withPixels { RGBImage.modelInput($0) }) }
            if i >= last { break }
        }
        guard !imgs.isEmpty else { throw BridgeError("读不出录像的画面") }
        report("background", 0.97, "算 \(imgs.count) 帧的中值")
        try Data(RGBImage.median(imgs).data).write(to: backgroundURL)
    }

    // MARK: 3. the frames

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

    private func load(_ path: String) throws -> LiteRTModel {
        switch models.accelerator {
        case "best": return try LiteRTModel.best(path: path)
        default: return try LiteRTModel(path: path, accelerator: LiteRTModel.Accelerator(rawValue: models.accelerator) ?? .cpu)
        }
    }

    private func frames(calib: CourtCalibration) throws -> FrameState {
        let probe = try FrameReader(path: video)
        let fps = probe.fps > 0 ? probe.fps : 30, size = (probe.width, probe.height), estimate = probe.frameCountEstimate
        if calib.frameSize != size {
            throw BridgeError("球场标定的画面尺寸 \(calib.frameSize.0)x\(calib.frameSize.1) 和录像 \(size.0)x\(size.1) 不一致")
        }
        let keepCandidates = !ShuttleTracks.judgesCourts(calib)

        let people = try newPeople(calib: calib, fps: fps, size: size)
        var pr = LogReader(url: peopleURL, length: cp.peopleBytes)
        _ = PeopleLog.replay(&pr, into: people)
        var sr = LogReader(url: shuttleURL, length: cp.shuttleBytes)
        var (peaks, candidates) = ShuttleLog.read(&sr)
        if peaks.count != cp.merged { cp.merged = peaks.count }
        func restartFrame() -> Int { min(max(0, cp.merged - (ShuttleNet.seqLen - 1)), cp.decoded) }
        let start = restartFrame()
        let seekPTS = start > 0 && cp.restartFrame == start ? cp.restartPTS : nil
        let startS = seekPTS.map { max(0, $0 - 2) } ?? 0
        let peopleLog = try LogWriter(url: peopleURL, keep: cp.peopleBytes)
        let shuttleLog = try LogWriter(url: shuttleURL, keep: cp.shuttleBytes)

        let personModels = try PersonRunner(detector: try load(models.detector), pose: [try load(models.poseB1), try load(models.poseB4)])
        let tracknet = try TrackNetRunner(model: try load(models.tracknet))
        if let v = models.version, cp.modelsVersions?.last != v { cp.modelsVersions = (cp.modelsVersions ?? []) + [v] }
        let bgData = try Data(contentsOf: backgroundURL)
        let bgPicture = TrackNetRunner.picture(RGBImage(width: ShuttleNet.width, height: ShuttleNet.height, data: [UInt8](bgData)))
        let reader = try FrameReader(path: video, startS: startS)
        let roi = people.roi, filter = people.boxFilter()

        // three lines, each in frame order (DeviceAnalysis.frames): this loop decodes; the shuttle line shrinks
        // each frame and runs TrackNet; the people line (three stages) runs detection + pose on every 2nd frame
        let t0 = Date()
        let secondsBefore = cp.framesSeconds
        var lastCommit = Date()
        var framesThisRun = 0
        let shuttleLine = FrameLine(label: "shuttle", depth: 3)
        let peoplePrep = FrameLine(label: "people.prep", depth: 1)
        let peopleModels = FrameLine(label: "people.models", depth: 2)
        let peoplePost = FrameLine(label: "people.post", depth: 1)
        let peopleLines = [peoplePrep, peopleModels, peoplePost]
        let clock = FrameClock()

        var window: [[Float]] = []
        var pending: [[[Float]]] = []
        let ensemble = WindowEnsemble()
        var nextMerged = start
        var seen = 0
        let skipBelow = cp.merged
        let decodedBefore = cp.decoded
        var peopleDone = cp.decoded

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
            let out = try tracknet.run(pending)
            clock.add(\.tracknet, now() - t)
            pending.removeAll(keepingCapacity: true)
            let t2 = now()
            for w in out { try emit(ensemble.push(w)) }
            clock.add(\.merge, now() - t2)
        }
        var recentPTS: [Int: Double] = [:]
        func commit() throws {
            shuttleLine.drain(); for l in peopleLines { l.drain() }
            cp.peopleBytes = try peopleLog.commit()
            cp.shuttleBytes = try shuttleLog.commit()
            cp.merged = peaks.count
            cp.decoded = max(cp.decoded, peopleDone)
            let r = restartFrame()
            if let p = recentPTS[r] { cp.restartFrame = r; cp.restartPTS = p }
            cp.frameTiming = clock.summary(frames: framesThisRun, seconds: Date().timeIntervalSince(t0), models: personModels,
                                           accelerators: [personModels.detector.accelerator.rawValue, tracknet.model.accelerator.rawValue])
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
                guard let (k, frame) = try reader.next() else { break }
                clock.add(\.decode, now() - r0)
                let pts = frame.pts
                let i: Int
                if startS == 0 {
                    i = k
                    if k == 0 { cp.firstPTS = pts }
                    if i < start { continue }
                } else {
                    if firstK == nil {
                        if let s = seekPTS, pts < s - 0.5 / fps { continue }
                        firstK = k
                    }
                    i = start + (k - firstK!)
                }
                recentPTS[i] = pts
                if recentPTS.count > 1024 { recentPTS = recentPTS.filter { $0.key > i - 512 } }
                // TrackNet: every frame
                shuttleLine.add {
                    let t = now()
                    let pic = frame.withPixels { TrackNetRunner.picture(RGBImage.modelInput($0)) }
                    clock.add(\.shrink, now() - t)
                    window.append(pic)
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
                        peoplePrep.add {
                            let s0 = now()
                            let input = frame.withPixels { personModels.prepareDetection($0, roi: roi) }
                            clock.add(\.stagePrep, now() - s0)
                            peopleModels.add {
                                let s1 = now()
                                let (pose, job) = try frame.withPixels { img in
                                    let pose = try personModels(img, prepared: input, filter: filter)
                                    return (pose, people.select(frameIndex: i, pose: pose))
                                }
                                clock.note(personModels)
                                clock.add(\.stageModels, now() - s1)
                                peoplePost.add {
                                    let a0 = now()
                                    if let job { frame.withPixels { people.addAppearance(job, image: $0) } }
                                    PeopleLog.write(peopleLog, frame: i, pose: pose, appearance: people.lastAppearance)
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
                    try commit()
                    try shuttleLine.check(); for l in peopleLines { try l.check() }
                    lastCommit = Date()
                }
                if Date().timeIntervalSince(lastReport) > 1 {
                    lastReport = Date()
                    let el = Date().timeIntervalSince(t0)
                    let rate = el > 5 ? Double(framesThisRun) / el : nil
                    let left = rate.map { Double(max(0, estimate - i)) / $0 }
                    report("frames", Double(i + 1) / Double(max(estimate, 1)),
                           "第 \(i + 1)/\(estimate) 帧" + (rate.map { " · \(String(format: "%.1f", $0)) 帧/秒" } ?? "") + (cp.runs > 1 ? "（接着上次）" : ""),
                           fps: rate, eta: left.map { $0 + 60 })
                }
            }
            shuttleLine.drain(); for l in peopleLines { l.drain() }
            try shuttleLine.check(); for l in peopleLines { try l.check() }
        } catch {
            cp.framesSeconds = secondsBefore + Date().timeIntervalSince(t0)
            try? commit()
            throw error
        }
        let total = last + 1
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

    private func modelsDocument() -> JSON {
        .object([
            ("models_version", models.version.map(JSON.string) ?? .null),
            ("frame_pass_models", .array((cp.modelsVersions ?? []).map(JSON.string))),
            ("app_version", .string(appVersion)),
            ("platform", .string("android")),
        ])
    }

    private func modelsLine() -> String {
        let now = models.version ?? "未知"
        let pass = cp.modelsVersions ?? []
        return pass.isEmpty || pass == [now] ? now : "\(now)（逐帧分析用的：\(pass.joined(separator: "、"))）"
    }

    static func trees(_ dir: String?, _ name: String, features: [String]) -> TreeModel? {
        guard let dir, let text = try? String(contentsOfFile: "\(dir)/\(name).json", encoding: .utf8),
              let doc = try? JSON.parse(text) else { return nil }
        return try? TreeModel(json: doc, features: features)
    }

    private func finish(calib: CourtCalibration, courtJSON: Data, state given: FrameState?) throws {
        var st = given
        if st == nil {
            report("people", 0, "读回上次的结果")
            let fps: Double, size: (Int, Int)
            if let m = FrameMeta.load(metaURL) {
                (fps, size) = (m.fps, (m.width, m.height))
            } else {
                let probe = try FrameReader(path: video)
                (fps, size) = (probe.fps > 0 ? probe.fps : 30, (probe.width, probe.height))
            }
            let people = try newPeople(calib: calib, fps: fps, size: size)
            var pr = LogReader(url: peopleURL, length: cp.peopleBytes)
            _ = PeopleLog.replay(&pr, into: people)
            var sr = LogReader(url: shuttleURL, length: cp.shuttleBytes)
            let (p, c) = ShuttleLog.read(&sr)
            st = FrameState(people: people, peaks: p, candidates: c, frames: cp.totalFrames ?? p.count, fps: fps, size: size)
        }
        guard let st else { throw BridgeError("没有逐帧分析的结果") }
        guard st.people.skeleton.count > 0 else { throw BridgeError("录像里没有找到球员") }
        try? FrameMeta(fps: st.fps, width: st.size.0, height: st.size.1, frames: st.frames).save(metaURL)
        let fm = FileManager.default
        try? fm.removeItem(at: resultsDir)
        try fm.createDirectory(at: resultsDir, withIntermediateDirectories: true)
        var files: [String: Data] = [:]
        let fps = st.fps, n = st.frames

        report("people", 0.1, "跟踪球员、算跑动和站位")
        var result = st.people.finish(names: names)
        files["\(stem).court.json"] = courtJSON

        report("shuttle", 0.1, "从每帧的候选点连出球路")
        let data = st.people.skeleton
        var peaks = st.peaks, candidates = st.candidates
        if let region {
            peaks = peaks.map { $0.filter { region.containsPx($0.0, $0.1, size: (512, 288)) } }
            candidates = candidates.map { $0.filter { $0.count >= 2 && region.containsPx($0[0], $0[1], size: (512, 288)) } }
        }
        let rows: [ShuttleRow], measured: [Bool]
        if ShuttleTracks.judgesCourts(calib) {
            let hands = ShuttleTracks.hands(data, calib: calib, frames: n)
            (rows, measured) = ShuttleTracks.rowsFromPeaks(peaks, frameSize: st.size, calib: calib, fps: fps, frameStep: 1, frames: n, hands: hands)
        } else {
            let cands = candidates.map { $0.map { ShuttleCandidate($0[0], $0[1], $0[2]) } }
            (rows, measured) = ShuttlePath.rowsFromCandidates(cands, frameSize: st.size, calib: calib, fps: fps, frames: n)
        }
        files["\(stem).shuttle.csv"] = Data(ShuttleCSV.write(rows, measured: measured).utf8)
        let seenShare = rows.isEmpty ? 0 : Double(rows.filter { $0.visible != 0 }.count) / Double(rows.count)

        var strokeNote = ""
        var pointsDoc: JSON? = nil, strokesDoc: JSON? = nil, techniqueDoc: JSON? = nil
        var techniqueStrokes: [Technique.Stroke] = []
        let perSide = result.playersPerSide
        report("strokes", 0.1, "找击球")
        var hitOpts = Hits.Options()
        hitOpts.model = Self.trees(models.treesDir, "hit_classifier", features: Hits.features)
        hitOpts.sideModel = Self.trees(models.treesDir, "hit_side_model", features: Hits.sideFeatureNames)
        let (hits, ctx) = Hits.run(rows: rows, measured: measured, data: data, court: calib, playersPerSide: perSide, opts: hitOpts)
        let shuttle = ShuttleCSV.positions(rows, frames: (data.frame.last ?? 0) + 1)
        if let path = models.bst, let bst = try? BSTRunner(path: path) {
            let prep = Strokes.prepare(data, ctx.tracking, hits: hits.map { Strokes.HitIn(frame: $0.frame, playerID: $0.playerID, side: $0.side) },
                                       shuttle: shuttle, calib: calib, fps: fps)
            var probs: [[Double]] = []
            for (k, clip) in prep.clips.enumerated() {
                if stopped { throw CancellationError() }
                if k % 20 == 0 { report("strokes", 0.2 + 0.7 * Double(k) / Double(max(1, prep.clips.count)), "认第 \(k + 1)/\(prep.clips.count) 拍的类型") }
                probs.append(try bst.probs(clip))
            }
            let strokes = Strokes.classify(prep, probs: probs, data: data, fps: fps)
            let doc = Strokes.json(strokes, fps: fps, video: filename, weights: ["bst_CG_AP_JnB_bone.pt"])
            files["\(stem).strokes.json"] = Data(doc.serialized(indent: 1).utf8)
            strokesDoc = doc
            strokeNote = "\(strokes.count) 拍"
            report("points", 0.3, "判断每个回合谁得分")
            let tracking = PlayerTracker.track(data, calib: calib, playersPerSide: perSide)
            let pts = Points.run(strokes: doc["strokes"]?.array ?? [], fps: fps, shuttle: shuttle, data: data, tracking: tracking,
                                 court: calib, playersPerSide: perSide, labels: rallyLabels, spans: rallySpans, video: filename)
            files["\(stem).points.json"] = Data(pts.serialized(indent: 1).utf8)
            pointsDoc = pts
            report("technique", 0.2, "量每一拍的动作，和职业比")
            let reference = Technique.bundledReference()
            let tq = Technique.analyse(data, tracking: tracking, strokes: doc["strokes"]?.array ?? [], fps: fps, reference: reference, shuttle: shuttle)
            let tqDoc = Technique.json(tq, fps: fps, video: filename, inputs: .object([("strokes", .string("\(stem).strokes.json"))]),
                                       reference: reference, referenceName: reference == nil ? nil : Technique.referenceFileName)
            files["\(stem).technique.json"] = Data(tqDoc.serialized(indent: 1).utf8)
            techniqueDoc = tqDoc
            techniqueStrokes = tq
            strokeNote += "，\(tq.filter { $0.m.ok }.count) 拍算出了动作，\(StrokeShots.picked(tq).count) 拍有提示"
        } else {
            strokeNote = "没有击球类型模型，跳过"
        }

        if let src = try? RallyCut.source(movement: nil, points: pointsDoc), src.fromHits {
            result = PeopleAnalysis.rebase(result, rallies: src.rallies)
        }
        files.merge(PeopleAnalysis.files(result, stem: stem, video: filename, court: "\(stem).court.json")) { a, _ in a }

        var extras: [(String, JSON)] = []
        if !result.positioning.isEmpty { extras.append(("positioning", .array(result.positioning.map(\.json)))) }
        let rallies = (result.movement["rallies"]?.array ?? []).map { ($0["start_s"]?.double ?? 0, $0["end_s"]?.double ?? 0) }
        let summary = Review.buildSummary(movement: result.movement, source: stem, extras: extras, calib: calib,
                                          shuttle: Review.shuttleStats(rows, fps: fps, rallies: rallies), points: pointsDoc.map(Review.pointsDigest),
                                          technique: techniqueDoc.map { Technique.digest($0) })
        files["\(stem).review.summary.json"] = Data(summary.serialized(indent: 1).utf8)
        files["\(stem).review.request.json"] = Data(Review.requestJSON(summary).serialized(indent: 1).utf8)
        let findings = Findings.find(movement: result.movement, positioning: result.positioning.map(\.json), strokes: strokesDoc,
                                     points: pointsDoc, technique: techniqueDoc, sigma: Findings.sigma(fromSummary: summary), source: stem)
        files["\(stem).findings.json"] = Data(findings.serialized(indent: 1).utf8)
        files["\(stem).coach.json"] = Data(CoachReport.document(findings).serialized(indent: 1).utf8)
        files["\(stem).spots.json"] = Data(Spots.json(tracking: result.tracking, smoothed: result.smoothed.map(\.0), inPlay: result.inPlay,
                                                      strokes: strokesDoc?["strokes"]?.array ?? []).serialized(indent: nil).utf8)

        // what the app draws and cuts (Kotlin): pictures, the rally list for the videos, the stroke shots
        report("pictures", 0.2, "封面和球员编号图")
        let duration = Double(n) / fps
        var pictures: [JSON] = [
            .object([("name", .string("cover.jpg")), ("time_s", .double(duration * 0.1)), ("width", .int(640))]),
            .object([("name", .string("frame.jpg")), ("time_s", .double(duration * 0.1)), ("width", .int(1280))]),
        ]
        if fm.fileExists(atPath: courtPNG.path) { pictures.append(.object([("name", .string("court.jpg")), ("from", .string(courtPNG.path)), ("width", .int(1280))])) }
        if let p = playersPicture(result.tracking, data: data, fps: fps) { pictures.append(p) }
        files["pictures.json"] = Data(JSON.object([("pictures", .array(pictures))]).serialized(indent: 1).utf8)
        if let src = try? RallyCut.source(movement: files["\(stem).movement.json"].flatMap { try? JSON.parse(String(decoding: $0, as: UTF8.self)) },
                                          points: pointsDoc), !src.rallies.isEmpty {
            files["\(stem).cut.json"] = Data(RallyCut.json(src, durationS: duration).serialized(indent: 1).utf8)
        }
        let picks = StrokeShots.picked(techniqueStrokes)
        files["shots.json"] = Data(StrokeShots.plan(picks, fps: fps, nFrames: n, size: st.size).serialized(indent: 1).utf8)

        var lines = ["设备：\(device)，\(st.size.0)x\(st.size.1)，\(String(format: "%.2f", fps)) 帧/秒，\(n) 帧（\(clock(duration))）"]
        if let c = cp.calibration { lines.append("球场标定：\(c)") }
        lines.append(String(format: "逐帧分析 %.1f 分钟（%.2f 倍录像时长）", cp.framesSeconds / 60, cp.framesSeconds / max(duration, 1)))
        if cp.runs > 1 { lines.append("中途停过 \(cp.runs - 1) 次，接着上次分析") }
        if let t = cp.frameTiming { lines.append(t) }
        lines.append(String(format: "%.1f%% 的帧里有球；击球：%@", seenShare * 100, strokeNote))
        lines.append("模型版本：" + modelsLine())
        files["\(stem).device_timing.txt"] = Data(lines.joined(separator: "\n").utf8)
        files["\(stem).models.json"] = Data(modelsDocument().serialized(indent: 1).utf8)

        for (name, d) in files.sorted(by: { $0.key < $1.key }) { try d.write(to: resultsDir.appendingPathComponent(name)) }
        report("pictures", 1, "\(files.count) 个结果文件")
    }

    /// The numbered players picture (`badminton label`): the frame where most players are seen, and each
    /// one's box and number, for the app to draw.
    private func playersPicture(_ tracking: Tracking, data: SkeletonData, fps: Double) -> JSON? {
        guard !tracking.tracks.isEmpty, !tracking.frame.isEmpty else { return nil }
        var best = 0, bestN = -1
        for i in tracking.frame.indices {
            let n = tracking.tracks.filter { i < $0.seen.count && $0.seen[i] }.count
            if n > bestN { bestN = n; best = i }
        }
        var boxes: [JSON] = []
        for t in tracking.tracks {
            guard best < t.detIndex.count, t.detIndex[best] >= 0, best < data.bbox.count else { continue }
            let b = data.bbox[best][t.detIndex[best]]
            guard b[0].isFinite else { continue }
            boxes.append(.object([("id", .int(t.id)), ("box", .array([.double(b[0]), .double(b[1]), .double(b[2]), .double(b[3])]))]))
        }
        return .object([("name", .string("players.jpg")), ("frame", .int(tracking.frame[best])),
                        ("time_s", .double(Double(tracking.frame[best]) / fps)), ("width", .int(1280)), ("boxes", .array(boxes))])
    }
}

/// The frames' rate and size, kept for `refinish`.
struct FrameMeta: Codable {
    var fps: Double
    var width: Int
    var height: Int
    var frames: Int
    static func load(_ url: URL) -> FrameMeta? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(FrameMeta.self, from: $0) } }
    func save(_ url: URL) throws { try JSONEncoder().encode(self).write(to: url) }
}

func clock(_ s: Double) -> String {
    let t = Int(max(0, s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

/// The stroke pictures and clips (the iPhone's StrokeShots, the Mac's stroke_shots.py): which strokes, and
/// where to cut. The app (Kotlin) makes <stem>.shot.<frame>.jpg and .mp4 from this plan.
enum StrokeShots {
    static let stillOffsetsS = [-0.3, 0.0, 0.2]
    static let clipS = (-0.8, 0.5)
    static let panelHeight = 360
    static let clipHeight = 480
    static let gap = 4
    static let maxShots = 150

    struct Pick { let frame: Int; let box: [Int] }

    static func picked(_ strokes: [Technique.Stroke]) -> [Pick] {
        let rows = strokes.compactMap { s -> Pick? in
            guard s.m.ok, !(s.notes ?? []).isEmpty, let b = s.box, b.count == 4 else { return nil }
            return Pick(frame: s.frame, box: b)
        }
        return Array(rows.sorted { $0.frame < $1.frame }.prefix(maxShots))
    }

    static func cropBox(_ box: [Int], width: Int, height: Int) -> (Int, Int, Int, Int) {
        let x0 = Double(box[0]), y0 = Double(box[1]), x1 = Double(box[2]), y1 = Double(box[3])
        let bh = max(y1 - y0, 20.0)
        var top = y0 - 0.45 * bh
        let bottom = y1 + 0.1 * bh
        var ch = bottom - top
        var cw = max((x1 - x0) + 0.9 * bh, 0.8 * ch)
        let cx = (x0 + x1) / 2
        ch = min(ch, Double(height)); cw = min(cw, Double(width))
        let left = min(max(cx - cw / 2, 0), Double(width) - cw)
        top = min(max(top, 0), Double(height) - ch)
        let w = Int(cw) / 2 * 2, h = Int(ch) / 2 * 2
        return (Int(left), Int(top), max(w, 2), max(h, 2))
    }

    static func scaledWidth(_ w: Int, _ h: Int, to height: Int) -> Int {
        if h == height { return w }
        return max(2, Int((Double(w) * Double(height) / Double(h)).rounded(.toNearestOrEven)) / 2 * 2)
    }

    /// shots.json: per stroke the hit frame, the crop (x, y, w, h of the upright frame), the clip's frames and
    /// size, the three still frames.
    static func plan(_ picks: [Pick], fps: Double, nFrames: Int, size: (Int, Int)) -> JSON {
        .object([
            ("panel_height", .int(panelHeight)), ("gap", .int(gap)), ("fps", .double(fps)),
            ("shots", .array(picks.map { p in
                let first = max(0, p.frame + Int((clipS.0 * fps).rounded(.toNearestOrEven)))
                let last = min(nFrames - 1, p.frame + Int((clipS.1 * fps).rounded(.toNearestOrEven)))
                let crop = cropBox(p.box, width: size.0, height: size.1)
                let ch = min(clipHeight, crop.3 / 2 * 2)
                let cw = scaledWidth(crop.2, crop.3, to: ch)
                let stills = stillOffsetsS.map { min(nFrames - 1, max(0, p.frame + Int(($0 * fps).rounded(.toNearestOrEven)))) }
                return .object([("frame", .int(p.frame)), ("crop", .array([.int(crop.0), .int(crop.1), .int(crop.2), .int(crop.3)])),
                                ("clip_first", .int(first)), ("clip_last", .int(last)), ("clip_size", .array([.int(cw), .int(ch)])),
                                ("stills", .array(stills.map(JSON.int)))])
            })),
        ])
    }
}

/// One line of the frame pass: work items run one after another on a queue of their own, at most `depth`
/// holding a decoded frame at a time. After the first error the rest are skipped and `check` throws it.
final class FrameLine: @unchecked Sendable {
    private let queue: DispatchQueue
    private let slots: DispatchSemaphore
    private let lock = NSLock()
    private var error: Error?

    init(label: String, depth: Int) {
        queue = DispatchQueue(label: "ba.frames.\(label)", qos: .userInitiated)
        slots = DispatchSemaphore(value: depth)
    }

    func add(holding: Bool = true, _ work: @escaping () throws -> Void) {
        if holding { slots.wait() }
        let box = WorkBox(work)
        queue.async { [self] in
            defer { if holding { slots.signal() } }
            lock.lock(); let failed = error != nil; lock.unlock()
            if failed { return }
            do { try box.work() } catch { lock.lock(); self.error = self.error ?? error; lock.unlock() }
        }
    }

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
    var stagePrep = 0.0, stageModels = 0.0, stagePost = 0.0
    private let lock = NSLock()

    func add(_ k: ReferenceWritableKeyPath<FrameClock, Double>, _ ms: Double) {
        lock.lock(); self[keyPath: k] += ms; lock.unlock()
    }

    private var people = (prep: 0.0, det: 0.0, pose: 0.0, frames: 0)
    func note(_ m: PersonRunner) {
        lock.lock(); people = (m.prepMs, m.detMs, m.poseMs, m.frames); lock.unlock()
    }

    func summary(frames: Int, seconds: Double, models: PersonRunner, accelerators: [String]) -> String {
        lock.lock(); defer { lock.unlock() }
        let n = Double(max(frames, 1)), p = Double(max(models.frames, 1))
        let shuttle = (shrink + tracknet + merge) / n
        let stages = [stagePrep, stageModels, stagePost].map { $0 / p }
        let other = max(0, stages[1] - (models.detMs + models.poseMs + models.prepMs) / p)
        return String(format: """
            本次逐帧 %d 帧，%.1f 帧/秒（三条线同时跑，最慢的一条决定速度；硬件：检测 %@，找球 %@）\n\
            解码线：每帧 %.1f ms\n\
            找球线：每帧 %.1f ms = 缩图 %.1f（CPU）+ TrackNet %.1f + 合并找峰 %.1f\n\
            找人线：每帧 %.1f ms（每 2 帧一次，分三段同时跑：检测的输入 %.1f ｜检测和骨架 %.1f = 检测 %.1f + 骨架的输入 %.1f + 骨架 %.1f（平均 %.1f 人）+ 其他 %.1f ｜颜色、缩略图和记录 %.1f）
            """,
            frames, Double(frames) / max(seconds, 0.001), accelerators[0], accelerators[1],
            decode / n,
            shuttle, shrink / n, tracknet / n, merge / n,
            stages.max()! * p / n, stages[0], stages[1], models.detMs / p, models.prepMs / p, models.poseMs / p,
            Double(models.persons) / p, other, stages[2])
    }
}
