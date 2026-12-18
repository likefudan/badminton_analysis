import AnalysisKit
import Foundation

/// Where an analysis on the phone stands, written next to its logs so that a run cut off (iOS ended
/// the background time, the app was closed, the phone restarted) goes on from there.
struct Checkpoint: Codable {
    enum Stage: String, Codable { case calibrate, background, frames, finish, video, done }
    var stage: Stage = .calibrate
    var calibration: String?        // "采用第 1 秒的画面，线条重合度 92%"
    var firstPTS: Double?           // presentation time of frame 0 (kept for reference)
    // where the next run starts reading (DeviceAnalysis.restartFrame) and that frame's presentation time:
    // a resumed read seeks there and counts frames from it. Frame numbers are decoded-frame counts (as
    // on the Mac), which a time × frame rate does not give for a recording with dropped frames.
    var restartFrame: Int?
    var restartPTS: Double?
    var decoded = 0                 // frames [0, decoded) went through detection + pose (every 2nd)
    var peopleBytes: UInt64 = 0     // people.log up to here belongs to them
    var merged = 0                  // shuttle heatmaps of frames [0, merged) are in shuttle.log
    var shuttleBytes: UInt64 = 0
    var totalFrames: Int?           // set when the frame pass reached the end
    var framesSeconds = 0.0         // time spent in the frame pass, all runs together
    var frameTiming: String?        // where the last run of the frame pass spent its time (FrameClock)
    var seconds: [String: Double] = [:]  // per step
    var runs = 0                    // how often the analysis was started (1 = never cut off)
    var modelsVersions: [String]?   // model versions (ModelStore) the frame pass ran with, in order (resumed runs may differ)

    static func load(_ url: URL) -> Checkpoint? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Checkpoint.self, from: d)
    }

    func save(_ url: URL) throws {
        let d = try JSONEncoder().encode(self)
        try d.write(to: url, options: .atomic)
    }
}

/// Little-endian binary records appended to a log file; `commit` flushes and returns the length that
/// is complete (what the checkpoint records). A reopened log is first cut back to that length.
final class LogWriter {
    let url: URL
    private let handle: FileHandle
    private var buffer = Data()
    private(set) var length: UInt64

    init(url: URL, keep: UInt64) throws {
        self.url = url
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: keep)
        try handle.seekToEnd()
        length = keep
    }

    deinit { try? handle.close() }

    func i32(_ v: Int) { var x = Int32(v).littleEndian; withUnsafeBytes(of: &x) { buffer.append(contentsOf: $0) } }
    func u8(_ v: UInt8) { buffer.append(v) }
    func f64(_ v: Double) { var x = v.bitPattern.littleEndian; withUnsafeBytes(of: &x) { buffer.append(contentsOf: $0) } }
    func f32s(_ v: [Float]) {
        i32(v.count)
        v.withUnsafeBufferPointer { p in
            for f in p { var x = f.bitPattern.littleEndian; withUnsafeBytes(of: &x) { buffer.append(contentsOf: $0) } }
        }
    }

    func commit() throws -> UInt64 {
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            length += UInt64(buffer.count)
            buffer.removeAll(keepingCapacity: true)
        }
        try handle.synchronize()
        return length
    }
}

struct LogReader {
    let data: Data
    var at = 0
    init(url: URL, length: UInt64) {
        let d = (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data()
        data = d.prefix(Int(min(UInt64(d.count), length)))
    }
    var done: Bool { at >= data.count }

    mutating func i32() -> Int {
        let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: Int32.self) }
        at += 4
        return Int(Int32(littleEndian: v))
    }
    mutating func u8() -> UInt8 { let v = data[data.startIndex + at]; at += 1; return v }
    mutating func f64() -> Double {
        let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt64.self) }
        at += 8
        return Double(bitPattern: UInt64(littleEndian: v))
    }
    mutating func f32s() -> [Float] {
        let n = i32()
        var out = [Float](repeating: 0, count: n)
        data.withUnsafeBytes { raw in
            for k in 0..<n { out[k] = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at + 4 * k, as: UInt32.self))) }
        }
        at += 4 * n
        return out
    }
}

/// people.log: per processed frame, the pose model's people and the shirt colours / thumbnail.
enum PeopleLog {
    /// Appearance flag: 0 none, 1 shirt colours + thumbnail, 2 the same + clothes and the light correction.
    static func write(_ w: LogWriter, frame: Int, pose: PoseResult, appearance: PeopleAnalysis.Snapshot?) {
        w.i32(frame)
        w.i32(pose.bboxes.count)
        for k in 0..<pose.bboxes.count {
            let b = pose.bboxes[k]
            w.f64(b[0]); w.f64(b[1]); w.f64(b[2]); w.f64(b[3])
            w.i32(pose.keypoints[k].count)
            for p in pose.keypoints[k] { w.f64(p.x); w.f64(p.y) }
            for s in pose.scores[k] { w.f64(s) }
        }
        if let a = appearance {
            let withClothes = a.clothes != nil && a.light != nil
            w.u8(withClothes ? 2 : 1)
            w.i32(a.features.count)
            for f in a.features {
                if let f { w.u8(1); w.f32s(f) } else { w.u8(0) }
            }
            w.f32s(a.thumb)
            if withClothes, let c = a.clothes, let l = a.light {
                w.i32(c.count)
                for row in c { w.f32s(row) }
                w.u8(l.done ? 1 : 0)
                w.f64(l.white)
                if let g = l.gains { w.u8(1); for v in g { w.f64(v) } } else { w.u8(0) }
            }
        } else {
            w.u8(0)
        }
    }

    /// Replays every record into `people`; returns the last frame number (-1 if none).
    static func replay(_ r: inout LogReader, into people: PeopleAnalysis) -> Int {
        var last = -1
        while !r.done {
            let frame = r.i32()
            let n = r.i32()
            var boxes: [Box] = [], kps: [[Point]] = [], scs: [[Double]] = []
            for _ in 0..<n {
                boxes.append(Box(r.f64(), r.f64(), r.f64(), r.f64()))
                let k = r.i32()
                kps.append((0..<k).map { _ in Point(r.f64(), r.f64()) })
                scs.append((0..<k).map { _ in r.f64() })
            }
            var snap: PeopleAnalysis.Snapshot? = nil
            let flag = r.u8()
            if flag == 1 || flag == 2 {
                let slots = r.i32()
                let features = (0..<slots).map { _ in r.u8() == 1 ? r.f32s() : nil }
                snap = PeopleAnalysis.Snapshot(features: features, thumb: r.f32s())
                if flag == 2 {
                    let rows = r.i32()
                    snap?.clothes = (0..<rows).map { _ in r.f32s() }
                    var light = Clothes.Light()
                    light.done = r.u8() == 1
                    light.white = r.f64()
                    if r.u8() == 1 { light.gains = [r.f64(), r.f64(), r.f64()] }
                    snap?.light = light
                }
            }
            people.replay(frameIndex: frame, pose: PoseResult(bboxes: boxes, keypoints: kps, scores: scs), appearance: snap)
            last = frame
        }
        return last
    }
}

/// shuttle.log: per frame, in order, the faint peaks of the merged heatmap (weak_peaks) and, for a
/// long lens, the blob candidates.
enum ShuttleLog {
    static func write(_ w: LogWriter, peaks: [(Double, Double, Double)], candidates: [[Double]]?) {
        w.i32(peaks.count)
        for p in peaks { w.f64(p.0); w.f64(p.1); w.f64(p.2) }
        let c = candidates ?? []
        w.i32(c.count)
        for row in c { w.i32(row.count); for v in row { w.f64(v) } }
    }

    static func read(_ r: inout LogReader) -> (peaks: [[(Double, Double, Double)]], candidates: [[[Double]]]) {
        var peaks: [[(Double, Double, Double)]] = [], cands: [[[Double]]] = []
        while !r.done {
            let n = r.i32()
            peaks.append((0..<n).map { _ in (r.f64(), r.f64(), r.f64()) })
            let m = r.i32()
            cands.append((0..<m).map { _ in let k = r.i32(); return (0..<k).map { _ in r.f64() } })
        }
        return (peaks, cands)
    }
}
