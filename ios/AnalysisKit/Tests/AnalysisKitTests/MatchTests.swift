import XCTest
@testable import AnalysisKit

/// A whole match, step by step: player selection -> tracking -> movement -> positioning.
final class MatchTests: XCTestCase {

    func testSyntheticDoubles() throws { try runSynthetic("synthetic") }

    /// Singles rally clips: an edit cut found by the tracker, a far jump smash, glitches.
    func testSyntheticSinglesWithCuts() throws { try runSynthetic("singles") }

    func runSynthetic(_ name: String) throws {
        let g = try Golden.load(name)
        let calib = try calibration(from: g["calibration"]!)
        let fps = g["fps"]!.d
        let selector = PlayerSelector(calib: calib, playersPerSide: g["players_per_side_select"]?.int ?? 2)
        let filter = selector.boxFilter()!
        var data = SkeletonData(fps: fps, frameSize: calib.frameSize, slots: 4)
        var filterBad = 0
        for (i, raw) in g["raw"]!.array!.enumerated() {
            let pose = PoseResult(bboxes: raw["bboxes"]!.array!.map(\.box),
                                  keypoints: raw["keypoints"]!.array!.map(\.points),
                                  scores: raw["scores"]!.array!.map(\.ds))
            let keep = pose.count > 0 ? filter(pose.bboxes) : []
            if keep != g["box_filter"]![i].bools { filterBad += 1 }
            let players = selector(pose.select(keep.indices.filter { keep[$0] }), timeS: Double(2 * i) / fps)
            data.record(frameIndex: 2 * i, players: players)
        }
        XCTAssertEqual(filterBad, 0, "box filter differs in \(filterBad) frames")
        try compareSkeleton(data, g["skeleton"]!)
        try compareSteps(data, calib: calib, golden: g)
    }

    /// Real recordings exported on the Mac (`export_golden.py real ...`), when available.
    func testRealRecordings() throws {
        guard let dir = ProcessInfo.processInfo.environment["BADMINTON_GOLDEN_DIR"] else {
            throw XCTSkip("BADMINTON_GOLDEN_DIR not set: no real recordings to compare")
        }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".autocal.json") }  // those are for AutoCalTests
        if files.isEmpty { throw XCTSkip("no golden files in \(dir)") }
        for f in files {
            let g = try Golden.loadFile(f)
            let cj = g["calibration"]!
            var pts: [(String, Point)] = []
            if case let .object(o)? = cj["image_points"] { pts = o.map { ($0.0, $0.1.point) } }
            var lens: Lens? = nil
            if let l = cj["lens"] { lens = Lens(k1: l["k1"]?.d ?? 0, k2: l["k2"]?.d ?? 0) }
            let size = cj["frame_size"]!.ints
            let calib = try CourtCalibration(imagePoints: pts, frameSize: (size[0], size[1]), lens: lens)
            let s = g["skeleton"]!
            let valid = s["valid"]!.array!.map(\.bools)
            var data = SkeletonData(fps: g["fps"]!.d, frameSize: (size[0], size[1]), slots: valid.first?.count ?? 4)
            data.frame = s["frame"]!.ints
            data.timeS = s["time_s"]!.ds
            data.valid = valid
            data.bbox = s["bbox"]!.array!.map { $0.array!.map(\.box) }
            data.keypoints = s["keypoints"]!.array!.map { $0.array!.map(\.points) }
            data.scores = s["scores"]!.array!.map { $0.array!.map(\.ds) }
            data.courtXY = s["court_xy"]!.array!.map(\.points)
            data.side = s["side"]!.array!.map(\.ints)
            print("golden \(f.lastPathComponent): \(data.count) frames")
            try compareSteps(data, calib: calib, golden: g)
        }
    }

    func compareSkeleton(_ data: SkeletonData, _ s: JSON) throws {
        XCTAssertEqual(data.frame, s["frame"]!.ints)
        assertClose(data.timeS, s["time_s"]!.ds, 1e-12, "time")
        XCTAssertEqual(data.valid, s["valid"]!.array!.map(\.bools), "valid")
        XCTAssertEqual(data.side, s["side"]!.array!.map(\.ints), "side")
        assertClose(data.courtXY.flatMap { $0 }, s["court_xy"]!.array!.flatMap(\.points), 1e-6, "court xy")
        assertClose(data.bbox.flatMap { $0 }.flatMap { [$0[0], $0[1], $0[2], $0[3]] },
                    s["bbox"]!.array!.flatMap { $0.array!.map(\.box) }.flatMap { [$0[0], $0[1], $0[2], $0[3]] }, 1e-9, "boxes")
    }

    func compareSteps(_ data: SkeletonData, calib: CourtCalibration, golden g: JSON) throws {
        let features: [[[Float]?]]? = g["features"].flatMap { f -> [[[Float]?]]? in
            guard let rows = f.array else { return nil }
            return rows.map { $0.array!.map { v -> [Float]? in
                let x = v.fs
                return x.contains(where: \.isNaN) ? nil : x
            } }
        }
        let cutsIn = g["cuts_in"]?.array.map { $0.map { $0.bool ?? false } }
        var tr = PlayerTracker.track(data, calib: calib, playersPerSide: g["players_per_side"]!.int!, features: features, cuts: cutsIn)
        if case let .object(names)? = g["names"] {
            for k in tr.tracks.indices { tr.tracks[k].name = names.first { Int($0.0) == tr.tracks[k].id }?.1.string ?? "" }
        }
        // Positions may differ by ~1e-7 m: the homography is refined further than OpenCV does
        // (see UnitsTests.testCalibrationAndLens). Everything discrete must be identical.
        let posTol = 1e-5
        let gt = g["tracking"]!
        XCTAssertEqual(tr.cuts, gt["cuts"]!.bools, "cuts")
        let want = gt["tracks"]!.array!
        XCTAssertEqual(tr.tracks.count, want.count, "number of tracks")
        for (t, w) in zip(tr.tracks, want) {
            XCTAssertEqual(t.side, w["side"]!.int!)
            XCTAssertEqual(t.detIndex, w["det_index"]!.ints, "track \(t.id) detections")
            XCTAssertEqual(t.seen, w["seen"]!.bools, "track \(t.id) seen")
            XCTAssertEqual(t.airborne, w["airborne"]!.bools, "track \(t.id) airborne")
            assertClose(t.rawXY, w["raw_xy"]!.points, posTol, "track \(t.id) raw")
            assertClose(t.xy, w["xy"]!.points, posTol, "track \(t.id) xy")
            if let cov = t.measCov, let wc = w["meas_cov"]?.array {
                // relative to the matrix size (trace): the homography differs from cv2's by up to ~4e-5
                // relative in its smallest entries on real recordings (same cause as posTol), which moves
                // the covariance by ~1e-6 of its size
                let a = cov.flatMap { [$0[0], $0[1], $0[2], $0[3]] }, b = wc.flatMap { $0.array!.flatMap(\.ds) }
                let rel = a.indices.map { i -> Double in
                    let m = i / 4 * 4, size = abs(b[m]) + abs(b[m + 3])
                    return a[i].isNaN && b[i].isNaN ? 0 : abs(a[i] - b[i]) / max(size, 1e-9)
                }
                assertClose(rel, Array(repeating: 0, count: rel.count), 1e-5, "track \(t.id) cov (relative)")
            }
        }
        let res = Movement.analyse(tr)
        XCTAssertEqual(res.inPlay, g["in_play"]!.bools, "in play")
        for (k, (s, w)) in zip(res.smoothed, g["smoothed"]!.array!).enumerated() {
            assertClose(s.0, w["pos"]!.points, posTol, "smoothed pos \(k)")
            assertClose(s.1, w["vel"]!.points, 10 * posTol, "smoothed vel \(k)")
        }
        var d = Diff(tol: 1e-9)
        d.compare(res.json, g["movement"]!)
        d.check("movement.json")
        let reps = Positioning.analysePairs(tr, inPlay: res.inPlay)
        var p = Diff(tol: 1e-9)
        p.compare(.array(reps.map(\.json)), g["positioning"]!)
        p.check("positioning.json")
        if let lines = g["positioning_summary"]?.array {
            XCTAssertEqual(reps.map { Positioning.summaryLines($0.json) }, lines.map { ($0.array ?? []).compactMap(\.string) })
        }
        // the same over rallies as the hits give them (the points table's rallies)
        if let hits = g["hit_rallies"]?.array {
            let resH = Movement.analyse(tr, rallies: hits.map { ($0.array![0].double!, $0.array![1].double!) })
            XCTAssertEqual(resH.inPlay, g["in_play_hits"]!.bools, "in play (hit rallies)")
            var dh = Diff(tol: 1e-9)
            dh.compare(resH.json, g["movement_hits"]!)
            dh.check("movement.json (hit rallies)")
            var ph = Diff(tol: 1e-9)
            ph.compare(.array(Positioning.analysePairs(tr, inPlay: resH.inPlay).map(\.json)), g["positioning_hits"]!)
            ph.check("positioning.json (hit rallies)")
        }
    }
}

final class PeopleAnalysisTests: XCTestCase {
    /// The app-facing wrapper gives the same movement.json as the step-by-step test.
    func testWrapperMatchesGolden() throws {
        let g = try Golden.load("synthetic")
        let calib = try calibration(from: g["calibration"]!)
        var opts = PeopleAnalysis.Options()
        opts.appearance = false
        let fps = g["fps"]!.d
        let people = try PeopleAnalysis(calib: calib, fps: fps, frameSize: calib.frameSize, options: opts)
        XCTAssertNotNil(people.roi)
        let filter = people.boxFilter()!
        for (i, raw) in g["raw"]!.array!.enumerated() {
            XCTAssertTrue(people.shouldProcess(frameIndex: 2 * i))
            XCTAssertFalse(people.shouldProcess(frameIndex: 2 * i + 1))
            let pose = PoseResult(bboxes: raw["bboxes"]!.array!.map(\.box), keypoints: raw["keypoints"]!.array!.map(\.points),
                                  scores: raw["scores"]!.array!.map(\.ds))
            let keep = filter(pose.bboxes)
            people.add(frameIndex: 2 * i, pose: pose.select(keep.indices.filter { keep[$0] }))
        }
        let res = people.finish(names: [1: "小王"])
        XCTAssertEqual(res.playersPerSide, 2)
        XCTAssertEqual(res.movement["players"]![0]["name"]!.string, "小王")
        let files = PeopleAnalysis.files(res, stem: "IMG_1", video: "IMG_1.MOV", court: "IMG_1.court.json")
        XCTAssertEqual(Set(files.keys), ["IMG_1.movement.json", "IMG_1.positioning.json", "IMG_1.report.json"])
        // without the torso colours the rallies (from the players' motion) still come out the same here
        var d = Diff(tol: 1e-9)
        d.compare(try JSON.parse(String(decoding: files["IMG_1.movement.json"]!, as: UTF8.self))["rallies"]!, g["movement"]!["rallies"]!)
        d.check("rallies")
    }
}
