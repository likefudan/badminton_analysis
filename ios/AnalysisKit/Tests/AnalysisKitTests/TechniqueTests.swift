import Foundation
import XCTest
@testable import AnalysisKit

/// Technique.swift (逐拍分析) against technique.py (scripts/export_golden_technique.py).
final class TechniqueTests: XCTestCase {
    func points(_ j: JSON) -> [[Point]] { j.array!.map { $0.array!.map(\.point) } }

    func calibration(_ j: JSON) throws -> CourtCalibration {
        var pts: [(String, Point)] = []
        if case let .object(o)? = j["image_points"] { pts = o.map { ($0.0, $0.1.point) } }
        else { pts = j["image_points"]!.array!.map { ($0[0].string!, $0[1].point) } }
        var lens: Lens? = nil
        if let l = j["lens"] {
            if let a = l.array, a.count == 2 { lens = Lens(k1: a[0].d, k2: a[1].d) }
            else if l["k1"] != nil { lens = Lens(k1: l["k1"]?.d ?? 0, k2: l["k2"]?.d ?? 0) }
        }
        let size = j["frame_size"]!.ints
        return try CourtCalibration(imagePoints: pts, frameSize: (size[0], size[1]), lens: lens)
    }

    func skeleton(_ s: JSON, fps: Double, size: (Int, Int)) -> SkeletonData {
        let valid = s["valid"]!.array!.map(\.bools)
        var data = SkeletonData(fps: fps, frameSize: size, slots: valid.first?.count ?? 4)
        data.frame = s["frame"]!.ints
        data.timeS = s["time_s"]!.ds
        data.valid = valid
        data.bbox = s["bbox"]!.array!.map { $0.array!.map(\.box) }
        data.keypoints = s["keypoints"]!.array!.map { $0.array!.map(\.points) }
        data.scores = s["scores"]!.array!.map { $0.array!.map(\.ds) }
        data.courtXY = s["court_xy"]!.array!.map(\.points)
        data.side = s["side"]!.array!.map(\.ints)
        return data
    }

    func assertSameText(_ a: String, _ b: String, _ what: String) {
        if a == b { return }
        let la = a.components(separatedBy: "\n"), lb = b.components(separatedBy: "\n")
        var diffs: [String] = []
        for (k, (x, y)) in zip(la, lb).enumerated() where x != y { diffs.append("line \(k + 1): swift \(x.prefix(200)) | python \(y.prefix(200))") }
        XCTFail("\(what): \(diffs.count) lines differ (\(la.count) vs \(lb.count) lines)\n" + diffs.prefix(12).joined(separator: "\n"))
    }

    func testReferenceIsThePackagesFile() throws {
        let g = try Golden.load("technique")
        XCTAssertEqual(Technique.bundledReference(), g["reference"]!)
    }

    func testPercentile() throws {
        for c in try Golden.load("technique")["percentile"]!.array! {
            let p = Technique.percentileOf(c["value"]!.d, c["ref"]!)
            if c["out"]! == .null { XCTAssertNil(p) } else { XCTAssertEqual(p, c["out"]!.d, "\(c.serialized(indent: nil))") }
        }
    }

    func testFillAndSmooth() throws {
        for (i, c) in try Golden.load("technique")["fill"]!.array!.enumerated() {
            let out = Technique.fillAndSmooth(points(c["kp"]!), c["seen"]!.array!.map(\.bools), fps: c["fps"]!.d)
            assertClose(out.flatMap { $0 }, points(c["out"]!).flatMap { $0 }, 1e-9, "fill \(i)")
        }
    }

    func testStrokeWindows() throws {
        var exact = 0
        let units = try Golden.load("technique")["units"]!.array!
        for c in units {
            let shuttle = c["shuttle"].flatMap { $0 == .null ? nil : $0.point }
            let kp = points(c["kp"]!), sc = c["sc"]!.array!.map(\.ds)
            let m = Technique.strokeMetrics(kp, sc, c["t"]!.ds, fps: c["fps"]!.d, group: c["group"]!.string!, shuttle: shuttle)
            var fields = m.jsonFields
            if m.ok { fields.append(("prep", m.prep.map { .array($0.map { .array($0.map { .array([.double($0.x), .double($0.y)]) }) }) } ?? .null)) }
            var d = Diff(tol: 1e-9)
            d.compare(.object(fields), c["result"]!)
            d.check("\(c["name"]!.string!) (\(c["group"]!.string!))")
            if d.problems.isEmpty { exact += 1 }
            let box = Technique.playerBox(kp, sc)
            XCTAssertEqual(box.map { JSON.array($0.map { .int($0) }) } ?? .null, c["box"]!, "box \(c["name"]!.string!)")
        }
        print("technique units: \(exact)/\(units.count) the same")
    }

    func runCase(_ c: JSON, data: SkeletonData, calib: CourtCalibration, fps: Double, shuttle: [Point]) {
        let name = c["name"]!.string!
        let tracking = PlayerTracker.track(data, calib: calib, playersPerSide: c["per_side"]!.int!)
        let ref = c["reference"]!.bool! ? Technique.bundledReference() : nil
        let res = Technique.analyse(data, tracking: tracking, strokes: c["strokes"]!.array!, fps: fps,
                                    sides: c["sides"]!.array!.map { $0.string! }, includeReview: c["include_review"]!.bool!,
                                    reference: ref, shuttle: name.contains("no_reference") ? shuttle.map { _ in Point.nan } : shuttle)
        let doc = Technique.json(res, fps: fps, video: "match.mp4", reference: ref, referenceName: ref == nil ? nil : Technique.referenceFileName)
        let text = doc.serialized(indent: 1)
        assertSameText(text, c["technique"]!.string!, "\(name): technique.json")
        let py = try! JSON.parse(c["technique"]!.string!)
        assertSameText(Technique.digest(py).serialized(indent: 1), c["digest"]!.string!, "\(name): digest")
    }

    func testMatch() throws {
        let g = try Golden.load("technique")
        let m = try Golden.load("shuttle_match")
        let size = m["frame_size"]!.ints, fps = m["fps"]!.d
        let data = skeleton(m["skeleton"]!, fps: fps, size: (size[0], size[1]))
        let calib = try calibration(m["calibration"]!)
        let rows = m["rows"]!.array!.map { a -> ShuttleRow in let v = a.ints; return ShuttleRow(v[0], v[1], v[2], v[3]) }
        let shuttle = ShuttleCSV.positions(rows, frames: data.frame.last! + 1)
        for c in g["matches"]!.array! { runCase(c, data: data, calib: calib, fps: fps, shuttle: shuttle) }
    }

    /// export_golden_technique.py real … on recordings processed on the Mac (not in git).
    func testRealRecordings() throws {
        guard let dir = ProcessInfo.processInfo.environment["BADMINTON_TECHNIQUE_GOLDEN_DIR"] else {
            throw XCTSkip("BADMINTON_TECHNIQUE_GOLDEN_DIR not set")
        }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        for f in files {
            let g = try Golden.loadFile(f)
            let size = g["frame_size"]!.ints, fps = g["fps"]!.d
            let data = skeleton(g["skeleton"]!, fps: fps, size: (size[0], size[1]))
            let calib = try calibration(g["calibration"]!)
            let rows = g["rows"]!.array!.map { a -> ShuttleRow in let v = a.ints; return ShuttleRow(v[0], v[1], v[2], v[3]) }
            print("golden \(f.lastPathComponent)")
            runCase(g, data: data, calib: calib, fps: fps, shuttle: ShuttleCSV.positions(rows, frames: data.frame.last! + 1))
        }
    }
}
