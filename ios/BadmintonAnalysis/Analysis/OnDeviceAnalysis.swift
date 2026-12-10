import AnalysisKit
import CoreML
import CoreVideo
import Foundation

/// The "people" half of `badminton analyze` on the phone: frames -> detection + pose (every
/// `stride`th frame, as the Mac) -> AnalysisKit.PeopleAnalysis -> the same result files as the
/// Mac node writes (movement.json, positioning.json, report.json, the cards).
final class OnDeviceAnalysis {
    struct Progress {
        var frame = 0, total = 0
        var elapsedS = 0.0
        var stage = ""
        var fraction: Double { total > 0 ? min(1, Double(frame) / Double(total)) : 0 }
        var framesPerSecond: Double { elapsedS > 0 ? Double(frame) / elapsedS : 0 }
    }

    struct Output {
        var dir: URL
        var files: [URL]
        var seconds: Double
        var timing: String
        var summary: [String]
    }

    let video: URL
    let calib: CourtCalibration
    let courtJSON: Data
    let stem: String
    let names: [Int: String]
    var options = PeopleAnalysis.Options()
    private(set) var cancelled = false

    init(video: URL, stem: String, courtJSON: Data, names: [Int: String] = [:], singles: Bool = false) throws {
        self.video = video
        self.stem = stem
        self.courtJSON = courtJSON
        self.calib = try CourtCalibration.load(json: courtJSON)
        self.names = names
        options.singles = singles
    }

    func cancel() { cancelled = true }

    func run(into dir: URL, progress: @escaping (Progress) -> Void) async throws -> Output {
        let t0 = now()
        var p = Progress(stage: "加载模型")
        progress(p)
        let models = try PersonModels()
        let reader = try await FrameReader(url: video)
        if calib.frameSize != (reader.width, reader.height) {
            throw AnalysisError("球场标定的画面尺寸 \(calib.frameSize.0)x\(calib.frameSize.1) 和录像 \(reader.width)x\(reader.height) 不一致")
        }
        let people = try PeopleAnalysis(calib: calib, fps: reader.fps, frameSize: (reader.width, reader.height), options: options)
        let roi = people.roi, filter = people.boxFilter()
        p.total = reader.frameCountEstimate
        p.stage = reader.isHDR ? "检测和骨架（HDR 转 SDR）" : "检测和骨架"
        let tStart = now()
        var readMs = 0.0, appearanceMs = 0.0
        while !cancelled {
            let r0 = now()
            guard let (i, sb) = try reader.nextSample() else { break }
            readMs += now() - r0
            if people.shouldProcess(frameIndex: i) {
                let r1 = now()
                let pb = try reader.upright(sb)
                readMs += now() - r1
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
                let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
                let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
                let img = PixelImage(width: w, height: h, bytesPerRow: bpr, order: .bgra,
                                     data: UnsafeBufferPointer(start: base, count: bpr * h))
                let pose = try autoreleasepool { try models(img, roi: roi, filter: filter) }
                let a0 = now()
                people.add(frameIndex: i, pose: pose, image: img)
                appearanceMs += now() - a0
            }
            p.frame = i + 1
            if i % 30 == 0 {
                p.elapsedS = (now() - tStart) / 1000
                progress(p)
            }
        }
        reader.cancel()
        if cancelled { throw CancellationError() }
        p.elapsedS = (now() - tStart) / 1000
        p.stage = "跟踪、跑动和站位"
        progress(p)
        let f0 = now()
        let result = people.finish(names: names)
        var files = PeopleAnalysis.files(result, stem: stem, video: video.lastPathComponent, court: "\(stem).court.json")
        let finishMs = now() - f0
        p.stage = "画卡片"
        progress(p)
        let c0 = now()
        for (name, png) in Cards.render(result, stem: stem) { files[name] = png }
        let cardMs = now() - c0
        files["\(stem).court.json"] = courtJSON
        files["\(stem).skeleton.bin"] = SkeletonDump.data(people.skeleton)
        files["\(stem).skeleton.json"] = SkeletonDump.header(people.skeleton)
        let total = (now() - t0) / 1000
        let processed = people.skeleton.count
        let timing = String(format: """
            设备：%@\n录像：%dx%d，%.2f 帧/秒，%d 帧（%.0f 秒）%@，处理了 %d 帧（每 %d 帧一次）\n\
            总耗时 %.1f 秒（%.1f 分钟），相当于录像时长的 %.2f 倍\n\
            每处理一帧：读帧 %.1f ms，前处理 %.1f ms，检测 %.1f ms，骨架 %.1f ms（平均 %.1f 人），颜色和缩略图 %.1f ms\n\
            跟踪和统计 %.1f 秒，画卡片 %.1f 秒；温度：%@
            """,
            deviceName(), reader.width, reader.height, reader.fps, p.frame, reader.durationS, reader.isHDR ? "，HDR" : "",
            processed, options.stride,
            total, total / 60, total / max(reader.durationS, 1),
            readMs / Double(max(processed, 1)), models.allPrepMs / Double(max(processed, 1)), models.detMs / Double(max(processed, 1)),
            models.poseMs / Double(max(processed, 1)), Double(models.persons) / Double(max(processed, 1)),
            appearanceMs / Double(max(processed, 1)), finishMs / 1000, cardMs / 1000, thermalName())
        files["\(stem).device_timing.txt"] = Data(timing.utf8)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var urls: [URL] = []
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            let u = dir.appendingPathComponent(name)
            try data.write(to: u)
            urls.append(u)
        }
        var summary: [String] = []
        if case let .object(mv) = result.movement, case let .array(players)? = mv.first(where: { $0.0 == "players" })?.1 {
            for pl in players {
                guard case let .object(o) = pl else { continue }
                func v(_ k: String) -> JSON? { o.first { $0.0 == k }?.1 }
                let id = v("id")?.serialized(indent: nil) ?? "?"
                let dist = v("distance_m")?.double ?? .nan
                summary.append(String(format: "球员 %@：%.0f 米", id, dist))
            }
        }
        for rep in result.positioning { summary.append(contentsOf: Positioning.summaryLines(rep.json)) }
        return Output(dir: dir, files: urls, seconds: total, timing: timing, summary: summary)
    }
}

/// The per-frame poses, for comparing with the Mac's .skeleton.npz (scripts/compare_device.py):
/// float32 little-endian, frame-major: per frame P slots of [valid, bbox 4, keypoints 17x2, scores 17, court x y, side].
enum SkeletonDump {
    static let perSlot = 1 + 4 + 34 + 17 + 2 + 1

    static func data(_ s: SkeletonData) -> Data {
        var out = [Float](); out.reserveCapacity(s.count * s.slots * perSlot)
        for f in 0..<s.count {
            for p in 0..<s.slots {
                out.append(s.valid[f][p] ? 1 : 0)
                let b = s.bbox[f][p]
                out += [Float(b[0]), Float(b[1]), Float(b[2]), Float(b[3])]
                for k in s.keypoints[f][p] { out += [Float(k.x), Float(k.y)] }
                out += s.scores[f][p].map(Float.init)
                out += [Float(s.courtXY[f][p].x), Float(s.courtXY[f][p].y), Float(s.side[f][p])]
            }
        }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func header(_ s: SkeletonData) -> Data {
        let j = JSON.object([("fps", .double(s.fps)), ("frame_size", .array([.int(s.frameSize.0), .int(s.frameSize.1)])),
                             ("slots", .int(s.slots)), ("per_slot", .int(perSlot)),
                             ("layout", .string("valid, bbox[4], keypoints[17][2], scores[17], court_xy[2], side")),
                             ("frame", .array(s.frame.map { .int($0) }))])
        return Data(j.serialized(indent: nil).utf8)
    }
}

func deviceName() -> String {
    var u = utsname()
    uname(&u)
    return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}
