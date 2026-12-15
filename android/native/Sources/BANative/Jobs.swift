import AnalysisKit
import Foundation

/// The analyses Kotlin runs, by job folder. `analysisRun` blocks (Kotlin calls it on a worker thread of its
/// foreground service); `analysisProgress` and `analysisStop` come from other threads meanwhile.
///
/// analysisRun / analysisRefinish argument:
///   {"dir", "video", "filename", "singles", "names": {"1": "小王"}, "rally_winners": {"<frame>": "near"},
///    "rally_edits": [{"start_s", "end_s", "winner"?}], "region": {...}?, "device", "app_version",
///    "models": {"tracknet", "detector", "pose_b1", "pose_b4", "bst"?, "trees_dir"?, "version"?, "accelerator"?}}
/// result: {"stage", "results": "<dir>/results", "seconds": {...}} or {"manual_court": {...}} or {"stopped": true}
enum Jobs {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var running: [String: Analysis] = [:]

    static func make(_ a: JSON) throws -> Analysis {
        guard let dir = a["dir"]?.string, let video = a["video"]?.string, let m = a["models"] else { throw BridgeError("缺少 dir / video / models") }
        func path(_ k: String) throws -> String {
            guard let p = m[k]?.string else { throw BridgeError("缺少模型 \(k)") }
            return p
        }
        let models = Analysis.Models(tracknet: try path("tracknet"), detector: try path("detector"), poseB1: try path("pose_b1"),
                                     poseB4: try path("pose_b4"), bst: m["bst"]?.string, treesDir: m["trees_dir"]?.string,
                                     version: m["version"]?.string, accelerator: m["accelerator"]?.string ?? "best")
        let x = Analysis(dir: URL(fileURLWithPath: dir, isDirectory: true), video: video,
                         filename: a["filename"]?.string ?? (video as NSString).lastPathComponent,
                         singles: a["singles"]?.bool ?? false, models: models)
        if case .object(let kv)? = a["names"] {
            x.names = Dictionary(kv.compactMap { k, v in Int(k).flatMap { id in v.string.map { (id, $0) } } }) { a, _ in a }
        }
        if case .object(let kv)? = a["rally_winners"] {
            x.rallyLabels = kv.compactMap { k, v in Int(k).flatMap { f in v.string.map { (frame: f, winner: $0) } } }.sorted { $0.frame < $1.frame }
        }
        x.rallySpans = (a["rally_edits"]?.array ?? []).compactMap { e in
            guard let s = e["start_s"]?.double, let t = e["end_s"]?.double else { return nil }
            return Points.UserSpan(startS: s, endS: t, winner: e["winner"]?.string)
        }
        if let r = a["region"], r != .null { x.region = Region.from(r) }
        if let d = a["device"]?.string { x.device = d }
        if let v = a["app_version"]?.string { x.appVersion = v }
        return x
    }

    private static func summary(_ x: Analysis) -> JSON {
        let cp = x.checkpoint
        return .object([("stage", .string(cp.stage.rawValue)), ("results", .string(x.resultsDir.path)),
                        ("frames", cp.totalFrames.map(JSON.int) ?? .null),
                        ("seconds", .object(cp.seconds.sorted { $0.key < $1.key }.map { ($0.key, JSON.double($0.value)) }))])
    }

    static func run(_ a: JSON) throws -> JSON {
        let x = try make(a)
        let key = x.dir.path
        lock.lock()
        if running[key] != nil { lock.unlock(); throw BridgeError("这段录像已经在分析") }
        running[key] = x
        lock.unlock()
        defer { lock.lock(); running[key] = nil; lock.unlock() }
        do {
            try x.run()
        } catch is CancellationError {
            return .object([("stopped", .bool(true)), ("stage", .string(x.checkpoint.stage.rawValue))])
        } catch let need as ManualCourtNeeded {
            return .object([("manual_court", .object([("message", .string(need.message)), ("picture", .string(x.dir.appendingPathComponent("court.manual.png").path)),
                                                      ("guess", .string(x.dir.appendingPathComponent("court.guess.json").path))]))])
        }
        return summary(x)
    }

    static func refinish(_ a: JSON) throws -> JSON {
        let x = try make(a)
        try x.refinish()
        return summary(x)
    }

    static func progress(_ a: JSON) -> JSON {
        lock.lock(); defer { lock.unlock() }
        guard let dir = a["dir"]?.string, let x = running[dir] else { return .object([("running", .bool(false))]) }
        var o: [(String, JSON)] = [("running", .bool(true))]
        if case .object(let kv) = x.progress { o += kv }
        return .object(o)
    }

    static func stop(_ a: JSON) -> JSON {
        lock.lock(); defer { lock.unlock() }
        guard let dir = a["dir"]?.string, let x = running[dir] else { return .object([("running", .bool(false))]) }
        x.stop()
        return .object([("running", .bool(true))])
    }

    /// The videos are made: stage done. {"dir", "video", "models"..., "video_seconds"}.
    static func done(_ a: JSON) throws -> JSON {
        let x = try make(a)
        x.markDone(videoSeconds: a["video_seconds"]?.double)
        return summary(x)
    }

    /// The person placed the court markers: {"dir", "stem", "points": [["name", x, y], ...]}.
    static func saveCourt(_ a: JSON) throws -> JSON {
        guard let dir = a["dir"]?.string, let stem = a["stem"]?.string else { throw BridgeError("缺少 dir / stem") }
        let pts: [(String, Point)] = (a["points"]?.array ?? []).compactMap { p in
            guard let r = p.array, r.count == 3, let n = r[0].string, let x = r[1].double, let y = r[2].double else { return nil }
            return (n, Point(x, y))
        }
        let c = try ManualCourt.save(dir: URL(fileURLWithPath: dir, isDirectory: true), stem: stem, points: pts)
        return .object([("error_px", .double(c.reprojectionErrorPx))])
    }

    /// The court markers in the order they are asked for: [name, label (Chinese), x, y on the court in metres].
    static func courtMarkers() -> JSON {
        .object([("markers", .array(Court.markers.map {
            .array([.string($0.0), .string(ManualCal.labels[$0.0] ?? $0.0), .double($0.1.x), .double($0.1.y)])
        }))])
    }

    /// The court the placed points give (no lens: fitted when saving), for drawing its lines while placing:
    /// {"points": [[name, x, y]...], "width", "height"} -> {"lines": [[x0, y0, x1, y1]...], "error_px", "suspect"?}.
    static func courtFit(_ a: JSON) throws -> JSON {
        let pts: [(String, Point)] = (a["points"]?.array ?? []).compactMap { p in
            guard let r = p.array, r.count == 3, let n = r[0].string, let x = r[1].double, let y = r[2].double else { return nil }
            return (n, Point(x, y))
        }
        guard let w = a["width"]?.int, let h = a["height"]?.int, pts.count >= 4 else { return .object([]) }
        let c = try CourtCalibration(imagePoints: pts, frameSize: (w, h))
        var lines: [JSON] = []
        for (p0, p1) in Court.lines() {
            let p = c.toImage(p0), q = c.toImage(p1)
            lines.append(.array([.double(p.x), .double(p.y), .double(q.x), .double(q.y)]))
        }
        var o: [(String, JSON)] = [("lines", .array(lines)), ("error_px", .double(c.reprojectionErrorPx))]
        if let s = ManualCal.suspect(c), s.1 < c.reprojectionErrorPx / 2 && c.reprojectionErrorPx > 3 { o.append(("suspect", .string(s.0))) }
        return .object(o)
    }
}

/// What the app cuts after the analysis (the iPhone's DeviceAnalysis.rallyVideos / rallyJobs):
/// {"dir", "stem", "video"} -> {"first_pts", "duration_s", "total_rallies",
///   "jobs": [{"name": "rallies"|"longest", "clips": [{"start_s", "end_s", "labels": [{"number", "length_s", "at_s", "text"}]}]}]}.
/// Times are in the recording, counted from frame 0 (add first_pts for the file's own times). Writes cut.json
/// the first time, and plans from it after, so a run that goes on cuts the same list.
enum VideoPlan {
    static func make(_ a: JSON) throws -> JSON {
        guard let dir = a["dir"]?.string, let stem = a["stem"]?.string, let video = a["video"]?.string else { throw BridgeError("缺少 dir / stem / video") }
        let results = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("results")
        func doc(_ name: String) -> JSON? {
            guard let d = try? Data(contentsOf: results.appendingPathComponent("\(stem).\(name).json")) else { return nil }
            return try? JSON.parse(String(decoding: d, as: UTF8.self))
        }
        let cp = Checkpoint.load(URL(fileURLWithPath: dir).appendingPathComponent("checkpoint.json"))
        let probe = try FrameReader(path: video)
        var out: [(String, JSON)] = [("first_pts", .double(cp?.firstPTS ?? 0)), ("duration_s", .double(probe.durationS))]
        let src: RallyCut.Source, duration: Double?
        var note: String?
        if let old = doc("cut").flatMap(RallyCut.source(cut:)) {
            (src, duration) = old
        } else {
            do { src = try RallyCut.source(movement: doc("movement"), points: doc("points")) } catch {
                return .object(out + [("jobs", .array([])), ("note", .string("回合视频没剪：\(error)"))])
            }
            duration = probe.durationS
            if !src.rallies.isEmpty {
                try Data(RallyCut.json(src, durationS: duration).serialized(indent: 1).utf8).write(to: results.appendingPathComponent("\(stem).cut.json"), options: .atomic)
            } else { note = "没有回合，回合视频没剪" }
        }
        let rallies = src.rallies, total = rallies.count
        var jobs: [(String, [RallyCut.Clip])] = []
        if !rallies.isEmpty {
            jobs.append(("rallies", RallyCut.plan(rallies, durationS: duration, postS: src.postS)))
            if RallyCut.top > 0 {
                let idx = RallyCut.longest(rallies, top: RallyCut.top)
                jobs.append(("longest", RallyCut.plan(idx.map { rallies[$0] }, durationS: duration, postS: src.postS, numbers: idx.map { $0 + 1 })))
            }
        }
        out.append(("total_rallies", .int(total)))
        out.append(("jobs", .array(jobs.map { name, clips in
            .object([("name", .string(name)), ("clips", .array(clips.map { c in
                .object([("start_s", .double(c.startS)), ("end_s", .double(c.endS)),
                         ("labels", .array(c.labels.map { l in
                             .object([("number", .int(l.number)), ("length_s", .double(l.lengthS)), ("at_s", .double(l.atS)),
                                      ("text", .string(RallyCut.labelText(number: l.number, lengthS: l.lengthS, total: total)))])
                         }))])
            }))])
        })))
        if let note { out.append(("note", .string(note))) }
        return .object(out)
    }
}
