import XCTest
@testable import AnalysisKit

final class UnitsTests: XCTestCase {
    static var units: JSON!
    override class func setUp() { units = try! Golden.load("units") }
    var u: JSON { Self.units }

    func testDetectorTail() {
        let g = u["detector"]!
        let boxes = g["boxes"]!.array!.map(\.box), scores = g["scores"]!.ds
        XCTAssertEqual(Detector.nms(boxes, scores, iouThr: 0.65), g["nms_065"]!.ints)
        let got = Detector.personBoxes(boxes, scores, ratio: g["ratio"]!.d)
        let want = g["person_boxes"]!.array!.map(\.box)
        XCTAssertEqual(got.count, want.count)
        assertClose(got.flatMap { [$0[0], $0[1], $0[2], $0[3]] }, want.flatMap { [$0[0], $0[1], $0[2], $0[3]] }, 1e-9, "person boxes")
    }

    func testSimCCDecode() {
        let g = u["simcc"]!
        let (c, s) = PoseModel.centerScale(g["box"]!.box)
        assertClose([c.x, c.y, s.x, s.y], g["center"]!.ds + g["scale"]!.ds, 1e-9, "centre/scale")
        let warp = PoseModel.warpMatrix(center: c, scale: s)
        assertClose(warp.flatMap { $0 }, g["warp"]!.array!.flatMap(\.ds), 1e-6, "warp matrix")
        let (kp, sc) = PoseModel.decode(simccX: g["simcc_x"]!.fs, simccY: g["simcc_y"]!.fs, keypoints: 17, center: c, scale: s)
        assertClose(kp, g["keypoints"]!.points, 1e-6, "keypoints")
        assertClose(sc, g["scores"]!.ds, 1e-7, "scores")
    }

    func testCalibrationAndLens() throws {
        let g = u["calibration"]!
        let calib = try calibration(from: g)
        // OpenCV stops its Levenberg-Marquardt refinement after 10 steps, short of the minimum
        // that Homography.fit reaches, so the two differ by ~1e-6 relative (~0.01 mm on court).
        let H = calib.H.m.a, want = g["H"]!.array!.flatMap(\.ds)
        assertClose(H.map { $0 / H[8] }, want.map { $0 / want[8] }, 1e-5 * (want.map(abs).max()!), "homography")
        XCTAssertEqual(calib.reprojectionErrorPx, g["reprojection_error_px"]!.d, accuracy: 1e-3)
        assertRelClose(g["probe_image"]!.points.map(calib.toCourt), g["to_court"]!.points, 2e-5, "to court")
        assertRelClose(g["probe_court"]!.points.map(calib.toImage), g["to_image"]!.points, 2e-6, "to image")
        let roi = detectionROI(calib)
        XCTAssertEqual([roi.0, roi.1, roi.2, roi.3], g["roi"]!.ints)
        let lens = calib.lens!
        assertClose(g["probe_image"]!.points.map { lens.undistort($0, (3840, 2160)) }, g["undistort"]!.points, 1e-9, "undistort")
        assertClose(g["probe_image"]!.points.map { lens.distort($0, (3840, 2160)) }, g["distort"]!.points, 1e-7, "distort")

        let six = Array(g["image_points"]!.array!.prefix(g["plain_points"]!.int!)).map { ($0[0].string!, $0[1].point) }
        let plain = try CourtCalibration(imagePoints: six, frameSize: (3840, 2160))
        assertRelClose(g["probe_image"]!.points.map(plain.toCourt), g["plain_to_court"]!.points, 2e-5, "plain to court")
        let r = detectionROI(plain)
        XCTAssertEqual([r.0, r.1, r.2, r.3], g["plain_roi"]!.ints)
    }

    func testRegion() {
        let g = u["region"]!
        let region = Region.from(g["region"]!)!
        let got = g["uv"]!.points.map { region.contains($0.x, $0.y) }
        XCTAssertEqual(got, g["inside"]!.bools)
    }

    func testColour() {
        let g = u["colour"]!
        let cube = g["cube_bgr"]!.array!.map(\.ints), hsv = g["cube_hsv"]!.array!.map(\.ints)
        var bad = 0
        for (c, w) in zip(cube, hsv) {
            let (h, s, v) = Appearance.hsv(b: c[0], g: c[1], r: c[2])
            if [h, s, v] != w { bad += 1; if bad < 5 { print("hsv \(c) -> \([h, s, v]) want \(w)") } }
        }
        XCTAssertEqual(bad, 0, "HSV conversion")

        // the LCG test image with a shirt painted in, as export_golden makes it
        let size = g["image_size"]!.ints, W = size[0], H = size[1]
        var img = lcgBytes(W * H * 3, seed: g["image_seed"]!.int!)
        let shirt = g["shirt"]!.ints
        for y in shirt[1]..<shirt[3] { for x in shirt[0]..<shirt[2] {
            let o = (y * W + x) * 3
            for (k, add) in [150, 40, 20].enumerated() { img[o + k] = UInt8((Int(img[o + k]) / 4 + add) & 255) }
        } }
        let kp = g["torso_keypoints"]!.points, sc = g["torso_scores"]!.ds
        let box = Appearance.torsoBox(kp, sc, width: W, height: H)!
        XCTAssertEqual([box.0, box.1, box.2, box.3], g["torso_box"]!.ints)
        img.withUnsafeBufferPointer { buf in
            let pi = PixelImage(width: W, height: H, bytesPerRow: W * 3, order: .bgr, data: buf)
            let hist = Appearance.histogram(pi, box)
            assertClose(hist.map(Double.init), g["hist"]!.ds, 1e-7, "torso histogram")
        }
        for (name, seed, w, h) in [("thumb_big", 11, 256, 144), ("thumb_odd", 13, 200, 100)] {
            let im = lcgBytes(w * h * 3, seed: seed)
            im.withUnsafeBufferPointer { buf in
                let t = Appearance.thumbnail(PixelImage(width: w, height: h, bytesPerRow: w * 3, order: .bgr, data: buf))
                let want = g[name]!.array!.flatMap(\.ds)
                // OpenCV's rounding of the area average differs by 1 grey level on a few pixels;
                // the thumbnails only feed the edit-cut test (mean difference > 20)
                assertClose(t.map(Double.init), want, 1.0, name)
                XCTAssertLessThan(zip(t, want).filter { Double($0) != $1 }.count, want.count / 100, name)
            }
        }
        let thumbs = g["thumbs"]!.array!.map { $0.array!.flatMap(\.fs) }
        XCTAssertEqual(Appearance.sceneCuts(thumbs), g["scene_cuts"]!.bools)
    }

    func testSmoothing() {
        let g = u["smoothing"]!
        assertClose(Movement.savgolCoeffs(window: 15, order: 2), g["coeffs_15_2_0"]!.ds, 1e-12, "savgol c0")
        assertClose(Movement.savgolCoeffs(window: 15, order: 2, deriv: 1), g["coeffs_15_2_1"]!.ds, 1e-12, "savgol c1")
        let t = g["t"]!.ds, xy = g["xy"]!.points
        let (p, v) = Movement.smoothTrack(xy, t)
        assertClose(p, g["savgol_pos"]!.points, 1e-9, "savgol pos")
        assertClose(v, g["savgol_vel"]!.points, 1e-8, "savgol vel")
        let cov = g["cov"]!.array!.map { m -> Cov2 in let r = m.array!.flatMap(\.ds); return Cov2(r[0], r[1], r[2], r[3]) }
        let (kp, kv) = Movement.kalmanSmooth(xy, t, cov)
        assertClose(kp, g["kalman_pos"]!.points, 1e-9, "kalman pos")
        assertClose(kv, g["kalman_vel"]!.points, 1e-8, "kalman vel")
        let vals = g["values"]!.ds
        guard case let .object(pcts)? = g["percentiles"] else { return XCTFail() }
        for (q, want) in pcts { XCTAssertEqual(PyMath.percentile(vals, Double(q)!), want.d, accuracy: 1e-12, "percentile \(q)") }
    }

    func testPythonStyleJSON() throws {
        XCTAssertEqual(JSON.pyFloat(0.1), "0.1")
        XCTAssertEqual(JSON.pyFloat(3), "3.0")
        XCTAssertEqual(JSON.pyFloat(1e-05), "1e-05")
        XCTAssertEqual(JSON.pyFloat(1.5e20), "1.5e+20")
        XCTAssertEqual(PyMath.round(2.675, 2), 2.67)  // the binary value is below 2.675
        XCTAssertEqual(PyMath.round(0.125, 2), 0.12)  // ties to even
        let j: JSON = .object([("a", .array([.int(1), .double(2.5)])), ("名字", .string("球员 1"))])
        XCTAssertEqual(j.serialized(indent: 1), "{\n \"a\": [\n  1,\n  2.5\n ],\n \"名字\": \"球员 1\"\n}")
        XCTAssertEqual(try JSON.parse(j.serialized()), j)
    }
}

final class NPZTests: XCTestCase {
    /// The zip layout np.load reads: local headers, central directory, end record; the .npy header padded to 64.
    func testLayout() throws {
        var z = NPZ()
        z.add("a", [1.5, -2], shape: [2])
        z.add("b", [3], shape: [])
        z.add("c", [true, false, true, true], shape: [2, 2])
        let d = z.data()
        XCTAssertEqual(Array(d.prefix(4)), [0x50, 0x4b, 0x03, 0x04])
        XCTAssertEqual(Array(d.suffix(22).prefix(4)), [0x50, 0x4b, 0x05, 0x06])
        XCTAssertEqual(CRC32.of(Data("123456789".utf8)), 0xCBF4_3926)
        let npy = NPZ.npy(.init(name: "c", kind: .b1, shape: [2, 2], bytes: Data([1, 0, 1, 1])))
        let hlen = Int(npy[8]) | Int(npy[9]) << 8
        XCTAssertEqual((10 + hlen) % 64, 0)
        XCTAssertTrue(String(decoding: npy[10..<(10 + hlen)], as: UTF8.self).contains("'shape': (2, 2)"))
    }
}
