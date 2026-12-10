import Foundation
import XCTest
@testable import AnalysisKit

/// Automatic court calibration against autocal.py (fixture: export_golden.py autocal).
///
/// The image operations and the courts' final results are compared on every platform. The
/// intermediate steps (Hough segments, merged lines, groups, candidates) depend on details that
/// differ between builds of OpenCV and numpy (FMA contraction in HoughLinesP, numpy's SIMD
/// argsort on x86), so they are compared only when the fixture was written on an Apple Silicon
/// Mac, like the Mac node's.
final class AutoCalTests: XCTestCase {
    static var fixture: JSON?
    func golden() throws -> JSON {
        if let f = Self.fixture { return f }
        let f = try Golden.load("autocal")
        Self.fixture = f
        return f
    }
    var sameBuild: Bool { (try? golden())?["platform"]?.string == "Darwin-arm64" && Self.hostIsAppleSilicon }
    static var hostIsAppleSilicon: Bool {
        #if os(macOS) && arch(arm64)
        return true
        #else
        return false
        #endif
    }

    func testImageOps() throws {
        let o = try golden()["ops"]!
        let size = o["size"]!.ints
        let W = size[0], H = size[1]
        let img = ByteImage(width: W, height: H, channels: 3, data: lcgBytes(W * H * 3, seed: o["seed"]!.int!))
        same(AutoCalImage.gray(img).data.map(Int.init), o["gray"]!.ints, "BGR2GRAY")
        let white = AutoCalImage.minGR(img)
        XCTAssertEqual(white.data.map(Int.init), o["min_gr"]!.ints, "min of G and R")
        same(AutoCalImage.topHat(white, 7).data.map(Int.init), o["tophat7"]!.ints, "top-hat")
        same(AutoCal.lineMask(img, scale: 0.3).data.map(Int.init), o["line_mask"]!.ints, "line mask")
        var mask = AutoCalImage.gray(img)
        for i in mask.data.indices { mask.data[i] = mask.data[i] > 120 ? 255 : 0 }
        let dist = AutoCalImage.distanceTransform(mask)
        if sameBuild {
            same(dist.data, o["dist"]!.fs, "distance transform")
        } else {
            // OpenCV on x86 computes the 3x3 mask in float (0.955), on Apple Silicon in 16.16 fixed
            // point (0.95500183, what this port does): the same up to a few millionths
            let want = o["dist"]!.fs
            XCTAssertEqual(dist.data.count, want.count)
            let worst = zip(dist.data, want).map { abs($0 - $1) / max(1, $1) }.max() ?? 0
            XCTAssertLessThan(worst, 1e-5, "distance transform")
        }
        same(AutoCalImage.centreLines(mask).data.map(Int.init), o["centre"]!.ints, "centre lines")

        // INTER_AREA by 2 of a picture whose pixels are doubled (so the averages are exact)
        var big = ByteImage(width: 2 * W, height: 2 * H, channels: 3)
        for y in 0..<(2 * H) { for x in 0..<(2 * W) { for c in 0..<3 { big.data[(y * 2 * W + x) * 3 + c] = img.data[((y / 2) * W + x / 2) * 3 + c] } } }
        same(AutoCalImage.resizeArea(big, width: W, height: H).data.map(Int.init), o["area_half"]!.ints, "INTER_AREA")

        // phase correlation of a blurred picture against rolled copies of it, twice with the same first picture
        let ps = o["phase"]!
        let a0 = ps["a"]!.ints.map(Float.init)
        var a = a0
        let window = AutoCalImage.hanning(W, H)
        // The second call checks that cv2.phaseCorrelate windowed the first picture in place (OpenCV 5
        // on the Mac, which median_frame relies on); other OpenCV builds do not, so there only the first.
        let calls = sameBuild ? ps["results"]!.array!.count : 1
        for (roll, want) in zip(ps["rolls"]!.array!, ps["results"]!.array!).prefix(calls) {
            let (dy, dx) = (roll[0].int!, roll[1].int!)
            var b = [Float](repeating: 0, count: W * H)
            for y in 0..<H { for x in 0..<W { b[((y + dy + H) % H) * W + (x + dx + W) % W] = a0[y * W + x] } }
            let (shift, response) = AutoCalImage.phaseCorrelate(&a, &b, window, width: W, height: H)
            XCTAssertEqual(shift.x, want["shift"]![0].d, accuracy: 1e-4)
            XCTAssertEqual(shift.y, want["shift"]![1].d, accuracy: 1e-4)
            XCTAssertEqual(response, want["response"]!.d, accuracy: 1e-4)
        }

        // lens.rectify
        let r = o["rectify"]!
        let (flat, A, valid) = AutoCalImage.rectify(img, Lens(k1: r["k1"]!.d)!)
        XCTAssertEqual([flat.width, flat.height], r["size"]!.ints)
        XCTAssertEqual(A[0, 2], r["A"]![0][2].d); XCTAssertEqual(A[1, 2], r["A"]![1][2].d)
        let want = decodeRLE(r["bgr"]!.string!, width: flat.width, height: flat.height, channels: 3)
        let off = zip(flat.data, want).filter { abs(Int($0) - Int($1)) > 1 }.count
        XCTAssertLessThan(off, flat.data.count / 200, "rectify: \(off) values differ by more than 1")
        same(valid!.map { $0 ? 1 : 0 }, decodeRLE(r["valid"]!.string!, width: flat.width, height: flat.height, channels: 1).map(Int.init), "rectify valid")

        // median of frames, one of them from a moved camera
        let m = o["median"]!
        let ms = m["size"]!.ints
        let frames = m["frames"]!.array!.map { ByteImage(width: ms[0], height: ms[1], channels: 3, data: $0.ints.map(UInt8.init)) }
        XCTAssertEqual(AutoCalImage.medianFrame(frames).data.map(Int.init), m["out"]!.ints, "median frame")
    }

    func testNumpyArgsort() throws {
        guard sameBuild else { throw XCTSkip("argsort ties follow numpy's build: only checked against an Apple Silicon export") }
        for c in try golden()["ops"]!["argsort"]!.array! {
            var v = c["v"]!.array!.map { $0.double ?? .nan }
            if c["negate"]?.bool == true { v = v.map { -$0 } }
            same(NumPy.argsort(v), c["order"]!.ints, "argsort")
        }
    }

    func testRenderedCourts() throws {
        guard case let .object(courts)? = try golden()["courts"] else { return XCTFail("no courts") }
        for (name, c) in courts {
            let size = c["size"]!.ints
            let img = ByteImage(width: size[0], height: size[1], channels: 3,
                                data: decodeRLE(c["bgr"]!.string!, width: size[0], height: size[1], channels: 3))
            try compareTrace(name, img, c["trace"]!, pixelTol: 0.25 * Double(size[0]) / 1920)
        }
    }

    /// Court from clicked markers, lens estimated from the frame (calibrate --points, ManualCal).
    func testManualCalibration() throws {
        guard case let .object(courts)? = try golden()["courts"] else { return XCTFail("no courts") }
        for (name, c) in courts {
            guard let m = c["manual"] else { continue }
            let size = c["size"]!.ints
            let img = ByteImage(width: size[0], height: size[1], channels: 3,
                                data: decodeRLE(c["bgr"]!.string!, width: size[0], height: size[1], channels: 3))
            let pts = m["points"]!.array!.map { p -> (String, Point) in
                let xy = p.array![1].ds
                return (p.array![0].string!, Point(xy[0], xy[1]))
            }
            let calib = try ManualCal.calibrate(img, points: pts)
            if let want = m["lens"], case .object = want {
                guard let lens = calib.lens else { XCTFail("\(name): no lens found"); continue }
                XCTAssertEqual(lens.k1, want["k1"]!.d, accuracy: 2e-3, "\(name): lens k1")
                XCTAssertEqual(lens.k2, want["k2"]!.d, accuracy: 2e-3, "\(name): lens k2")
            } else {
                XCTAssertNil(calib.lens, "\(name): lens")
            }
            XCTAssertEqual(calib.reprojectionErrorPx, m["reprojection_error_px"]!.d, accuracy: 0.05, "\(name): error")
            let H = m["H"]!.array!.map(\.ds)
            let probe = calib.toCourt(Point(Double(size[0]) / 2, Double(size[1]) * 0.6))
            let flat = calib.undistort(Point(Double(size[0]) / 2, Double(size[1]) * 0.6))
            let w = H[2][0] * flat.x + H[2][1] * flat.y + H[2][2]
            XCTAssertEqual(probe.x, (H[0][0] * flat.x + H[0][1] * flat.y + H[0][2]) / w, accuracy: 0.02, "\(name): court x")
            XCTAssertEqual(probe.y, (H[1][0] * flat.x + H[1][1] * flat.y + H[1][2]) / w, accuracy: 0.02, "\(name): court y")
            // the markers of a court come back where they are
            let again = ManualCal.guess(calib)
            XCTAssertGreaterThanOrEqual(again.count, 4, "\(name): markers in the picture")
        }
    }

    /// Median frames of recordings (export_golden.py autocal-real), when available.
    func testRealRecordings() throws {
        guard let dir = ProcessInfo.processInfo.environment["BADMINTON_GOLDEN_DIR"] else {
            throw XCTSkip("BADMINTON_GOLDEN_DIR not set: no real recordings to compare")
        }
        let base = URL(fileURLWithPath: dir)
        let files = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".autocal.json") }
        if files.isEmpty { throw XCTSkip("no *.autocal.json in \(dir)") }
        for f in files.sorted(by: { $0.path < $1.path }) {
            let g = try Golden.loadFile(f)
            for t in g["times"]!.array! {
                let size = t["size"]!.ints
                let name = "\(g["video"]!.string!) @ \(t["time"]!.d)s"
                let frames = try t["frames"]!.array!.map { try ByteImage(width: size[0], height: size[1], channels: 3,
                                                                         data: [UInt8](Data(contentsOf: base.appendingPathComponent($0.string!)))) }
                let med = try ByteImage(width: size[0], height: size[1], channels: 3,
                                        data: [UInt8](Data(contentsOf: base.appendingPathComponent(t["median"]!.string!))))
                if !frames.isEmpty {
                    let mine = AutoCalImage.medianFrame(frames)
                    same(mine.data, med.data, "\(name): median frame")
                }
                let t0 = Date()
                try compareTrace(name, med, t, pixelTol: 0.25 * Double(size[0]) / 1920)
                print("\(name): \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
            }
        }
    }

    func compareTrace(_ name: String, _ img: ByteImage, _ trace: JSON, pixelTol: Double) throws {
        var got: AutoCalibration?
        var error: String?
        var searches: [AutoCal.Trace] = []
        AutoCal.trace = { searches.append($0) }
        defer { AutoCal.trace = nil }
        do { got = try AutoCal.calibrate(img) } catch let e as AutoCalibrationError { error = e.description; got = e.result }
        XCTAssertEqual(error, trace["error"]?.string, "\(name): error")
        if sameBuild {
            let want = trace["searches"]!.array!
            XCTAssertEqual(searches.count, want.count, "\(name): number of searches")
            for (k, (s, w)) in zip(searches, want).enumerated() {
                let tag = "\(name) search \(k)"
                if let n = w["mask_pixels"]?.int { XCTAssertEqual(s.maskPixels, n, "\(tag): mask pixels") }
                if let n = w["centre_pixels"]?.int { XCTAssertEqual(s.centrePixels, n, "\(tag): centre pixels") }
                if let h = w["hough"]?.array {
                    let wh = h.map(\.ints)
                    XCTAssertEqual(s.hough.map { [$0.0, $0.1, $0.2, $0.3] }, wh, "\(tag): Hough segments")
                    if s.hough.count != wh.count { continue }
                }
                if let lines = w["lines"]?.array {
                    XCTAssertEqual(s.lines.count, lines.count, "\(tag): lines")
                    for (a, b) in zip(s.lines, lines) {
                        // exact: the line normal comes from the same Accelerate dgesdd as numpy's, sign included
                        XCTAssertEqual(a.support, b["support"]!.d, "\(tag): line support")
                        let abc = b["abc"]!.ds
                        let sgn = (a.abc.x * abc[0] + a.abc.y * abc[1]) < 0 ? -1.0 : 1.0
                        XCTAssertEqual(a.abc.x * sgn, abc[0], accuracy: 1e-7, "\(tag): line")
                        XCTAssertEqual(a.abc.y * sgn, abc[1], accuracy: 1e-7, "\(tag): line")
                        XCTAssertEqual(a.abc.z * sgn, abc[2], accuracy: 1e-4, "\(tag): line")
                    }
                }
                if let fam = w["families"]?.array { XCTAssertEqual(s.families, fam.map(\.ints), "\(tag): line groups") }
                if let n = w["candidates"]?.int { XCTAssertEqual(s.candidates, n, "\(tag): candidates") }
                if let c = w["confidence"]?.double, let sc = s.confidence { XCTAssertEqual(sc, c, accuracy: 1e-3, "\(tag): confidence") }
            }
        }
        guard let want = trace["result"] else { XCTAssertNil(got, "\(name): Python found no court"); return }
        guard let got else { XCTFail("\(name): no court (\(error ?? ""))"); return }
        let r = want
        XCTAssertEqual(got.linesFound, r["lines_found"]!.int!, "\(name): lines found")
        XCTAssertEqual(got.linesVisible, r["lines_visible"]!.int!, "\(name): lines visible")
        XCTAssertEqual(got.confidence, r["confidence"]!.d, accuracy: 0.01, "\(name): confidence")
        if case let .object(l)? = r["lens"] {
            let k1 = l.first { $0.0 == "k1" }!.1.d
            XCTAssertEqual(got.calib.lens?.k1 ?? 0, k1, accuracy: 2e-3, "\(name): lens k1")
        } else {
            XCTAssertNil(got.calib.lens, "\(name): Python used no lens")
        }
        guard case let .object(pts)? = r["image_points"] else { return XCTFail("image points") }
        let mine = Dictionary(uniqueKeysWithValues: got.calib.imagePoints)
        XCTAssertEqual(Set(mine.keys), Set(pts.map(\.0)), "\(name): markers")
        var worst = 0.0
        for (k, v) in pts { if let p = mine[k] { worst = max(worst, (p - v.point).norm) } }
        XCTAssertLessThanOrEqual(worst, max(pixelTol, 0.05), "\(name): markers up to \(worst) px apart")
        print("\(name): confidence \(got.confidence) vs \(r["confidence"]!.d), markers within \(String(format: "%.3f", worst)) px")
    }
}

/// Equal arrays, reported as a count and the first difference (not the whole arrays).
func same<T: Equatable>(_ a: [T], _ b: [T], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    if a.count != b.count { XCTFail("\(what): \(a.count) vs \(b.count) values", file: file, line: line); return }
    let bad = a.indices.filter { a[$0] != b[$0] }
    if let i = bad.first { XCTFail("\(what): \(bad.count) of \(a.count) differ, first at \(i): \(a[i]) vs \(b[i])", file: file, line: line) }
}

/// export_golden.rle: base64 of (value byte, LEB128 run length) per channel plane.
func decodeRLE(_ b64: String, width: Int, height: Int, channels: Int) -> [UInt8] {
    let bytes = [UInt8](Data(base64Encoded: b64)!)
    var out = [UInt8](repeating: 0, count: width * height * channels)
    var i = 0, c = 0, pos = 0
    let plane = width * height
    while i < bytes.count {
        let v = bytes[i]; i += 1
        var n = 0, shift = 0
        while true { let b = Int(bytes[i]); i += 1; n |= (b & 0x7F) << shift; shift += 7; if b & 0x80 == 0 { break } }
        for _ in 0..<n { out[pos * channels + c] = v; pos += 1 }
        if pos == plane { pos = 0; c += 1 }
    }
    return out
}
