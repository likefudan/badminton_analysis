import XCTest
@testable import AnalysisKit

/// Clothes.swift and Identity.swift against clothes.py / identity.py (scripts/export_golden_identity.py).
final class IdentityTests: XCTestCase {
    static var golden: JSON?
    func g() throws -> JSON {
        if Self.golden == nil { Self.golden = try Golden.load("identity") }
        return Self.golden!
    }

    func testPixelNames() throws {
        let p = try g()["pixels"]!
        let n = p["n"]!.int!
        let bytes = lcgBytes(3 * n, seed: p["seed"]!.int!)
        bytes.withUnsafeBufferPointer { buf in
            let img = PixelImage(width: n, height: 1, bytesPerRow: 3 * n, order: .bgr, data: buf)
            for c in p["cases"]!.array! {
                let gains = c["gains"]?.array.map { $0.map { Float($0.d) } }
                let fl = c["floor"]?.array.map { $0.map { $0.int! } }
                let floor = fl.map { ($0[0], $0[1], $0[2]) }
                // cv2's HSV on Apple silicon (the macOS CI's Python) puts ~0.3% of the pixels' hue or saturation one off from the
                // x86 / integer result Appearance.hsv gives; allow that, and check the names from cv2's own HSV
                let want = c["hsv"]!.ints
                var off = 0, bad = 0
                var names: [Int] = []
                for x in 0..<n {
                    let (h, s, v) = Clothes.hsv(img, x, 0, gains)
                    let w = Array(want[3 * x..<3 * x + 3])
                    if [h, s, v] != w {
                        let dh = min(abs(h - w[0]), 180 - abs(h - w[0]))
                        if dh <= 1 && abs(s - w[1]) <= 1 && v == w[2] { off += 1 } else { bad += 1 }
                    }
                    names.append(Clothes.name(w[0], w[1], w[2], floor: floor, white: c["white"]!.d))
                }
                XCTAssertEqual(bad, 0, "hsv with gains \(String(describing: gains)): \(bad) pixels differ")
                XCTAssertLessThan(off, n / 100, "hsv: too many pixels one off")
                same(names, c["names"]!.ints, "names, white \(c["white"]!.d)")
            }
        }
    }

    func testPictures() throws {
        for pic in try g()["pictures"]!.array! {
            let name = pic["name"]!.string!
            let w = pic["width"]!.int!, h = pic["height"]!.int!
            let bytes = decodeRLE(pic["image"]!.string!, width: w, height: h, channels: 3)
            let cj = pic["calibration"]!
            let calib: CourtCalibration? = cj == .null ? nil : try calibration(from: cj)
            let boxes = pic["boxes"]!.array!.map(\.box)
            let kps = pic["keypoints"]!.array!.map(\.points)
            let scs = pic["scores"]!.array!.map(\.ds)
            bytes.withUnsafeBufferPointer { buf in
                let img = PixelImage(width: w, height: h, bytesPerRow: 3 * w, order: .bgr, data: buf)
                if let calib {
                    let ref = Clothes.whiteReference(img, calib: calib)
                    XCTAssertEqual(ref, pic["white_ref"].flatMap { $0 == .null ? nil : $0.ds }, "\(name): white reference")
                }
                var light = Clothes.Light()
                light.update(img, calib: calib)
                XCTAssertEqual(light.gains, pic["gains"].flatMap { $0 == .null ? nil : $0.ds }, "\(name): gains")
                XCTAssertEqual(light.white, pic["light_white"]!.d, "\(name): white")
                let c = Clothes.frame(img, boxes: boxes, keypoints: kps, scores: scs, light: light)
                let want = pic["clothes"]!.array!.map(\.fs)
                for (k, (a, b)) in zip(c, want).enumerated() {
                    XCTAssert(zip(a, b).allSatisfy { $0 == $1 || ($0.isNaN && $1.isNaN) }, "\(name): person \(k) clothes \(a) vs \(b)")
                }
                XCTAssertEqual(c.map { Clothes.describe($0.map(Double.init)) }, pic["words"]!.array!.map { $0.string! }, "\(name): words")
            }
        }
    }

    func testWordsAndDistances() throws {
        let gj = try g()
        for (k, w) in gj["words"]!.array!.enumerated() {
            XCTAssertEqual(Clothes.describe(w["proto"]!.ds), w["describe"]!.string!, "words \(k)")
        }
        for (k, a) in gj["apart"]!.array!.enumerated() {
            let (x, y) = Clothes.describeApart(a["a"]!.ds, a["b"]!.ds)
            XCTAssertEqual([x, y], a["words"]!.array!.map { $0.string! }, "apart \(k)")
        }
        var bad = 0
        for d in gj["distance"]!.array! {
            let v = Identity.distance(d["a"]!.ds, d["b"]!.ds), want = d["d"]!.d
            if !(v == want || (v.isNaN && want.isNaN)) { bad += 1 }
        }
        XCTAssertEqual(bad, 0, "distances not bit for bit the same")
    }

    /// The synthetic doubles match (synthetic.json) with clothes: who is who over the whole match.
    func testMatches() throws {
        let syn = try Golden.load("synthetic")
        let calib = try calibration(from: syn["calibration"]!)
        let fps = syn["fps"]!.d
        let selector = PlayerSelector(calib: calib, playersPerSide: 2)
        let filter = selector.boxFilter()!
        var data = SkeletonData(fps: fps, frameSize: calib.frameSize, slots: 4)
        for (i, raw) in syn["raw"]!.array!.enumerated() {
            let pose = PoseResult(bboxes: raw["bboxes"]!.array!.map(\.box), keypoints: raw["keypoints"]!.array!.map(\.points),
                                  scores: raw["scores"]!.array!.map(\.ds))
            let keep = pose.count > 0 ? filter(pose.bboxes) : []
            data.record(frameIndex: 2 * i, players: selector(pose.select(keep.indices.filter { keep[$0] }), timeS: Double(2 * i) / fps))
        }
        let features: [[[Float]?]] = syn["features"]!.array!.map { $0.array!.map { v -> [Float]? in
            let x = v.fs
            return x.contains(where: \.isNaN) ? nil : x
        } }
        for m in try g()["matches"]!.array! {
            let name = m["name"]!.string!
            var d = data
            d.clothes = m["clothes"]!.array!.map { $0.array!.map(\.fs) }
            XCTAssert(d.hasClothes, name)
            let tr = PlayerTracker.track(d, calib: calib, playersPerSide: 2, features: m["features"]!.bool! ? features : nil)
            XCTAssertEqual(tr.cuts, m["cuts"]!.bools, "\(name): cuts")
            let want = m["tracks"]!.array!
            XCTAssertEqual(tr.tracks.count, want.count, "\(name): tracks")
            for (t, w) in zip(tr.tracks, want) {
                XCTAssertEqual(t.id, w["id"]!.int!)
                XCTAssertEqual(t.side, w["side"]!.int!)
                XCTAssertEqual(t.detIndex, w["det_index"]!.ints, "\(name): track \(t.id) detections")
                XCTAssertEqual(t.description, w["description"]!.string!, "\(name): track \(t.id) words")
                XCTAssertEqual(t.seen, w["seen"]!.bools, "\(name): track \(t.id) seen")
                XCTAssertEqual(t.airborne, w["airborne"]!.bools, "\(name): track \(t.id) airborne")
                assertClose(t.xy, w["xy"]!.points, 1e-5, "\(name): track \(t.id) xy")
            }
            let rep = try XCTUnwrap(tr.identity, name)
            for (side, key) in ["near", "far"].enumerated() {
                let w = m["identity"]![key]!
                XCTAssertEqual(rep[side].status, w["status"]!.string!, "\(name) \(key): status")
                XCTAssertEqual(rep[side].players, w["players"]!.array!.map { $0.string! }, "\(name) \(key): players")
                XCTAssertEqual(rep[side].separation, w["separation"]?.double, "\(name) \(key): separation")
                XCTAssertEqual(rep[side].droppedFrames, w["dropped_frames"]?.int, "\(name) \(key): dropped")
                XCTAssertEqual(rep[side].unassignedFrames, w["unassigned_frames"]?.int, "\(name) \(key): unassigned")
            }
            // and without clothes the ids are the tracker's own
            let plain = PlayerTracker.track(d, calib: calib, playersPerSide: 2, features: m["features"]!.bool! ? features : nil, useClothes: false)
            XCTAssertEqual(plain.tracks.map(\.detIndex), m["position_only"]!.array!.map(\.ints), "\(name): position only")
        }
    }
}
