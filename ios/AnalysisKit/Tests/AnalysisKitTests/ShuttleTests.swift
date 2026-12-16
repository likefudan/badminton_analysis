import Foundation
import XCTest
@testable import AnalysisKit

/// The shuttle part of the port against scripts/export_golden_shuttle.py.
final class ShuttleTests: XCTestCase {

    // MARK: helpers

    func noiseImage(_ w: Int, _ h: Int, seed: Int, tile: (Int, Int) = (97, 61)) -> RGBImage {
        let (tw, th) = tile
        let t = lcgBytes(tw * th * 3, seed: seed)
        var out = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { out[(y * w + x) * 3 + c] = t[((y % th) * tw + (x % tw)) * 3 + c] } } }
        return RGBImage(width: w, height: h, data: out)
    }

    func bytes(_ j: JSON?) -> [UInt8] { [UInt8](Data(base64Encoded: j!.string!)!) }

    func assertBytes(_ a: [UInt8], _ b: [UInt8], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, "\(what): size", file: file, line: line)
        let bad = zip(a, b).filter { $0 != $1 }.count
        let worst = zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertEqual(bad, 0, "\(what): \(bad) of \(a.count) bytes differ (at most by \(worst))", file: file, line: line)
    }

    /// Both calibration forms: [[name, [x, y]], ...] + lens [k1, k2], or the court.json object.
    func anyCalibration(_ j: JSON) throws -> CourtCalibration {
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

    func weakPeaks(_ j: JSON) -> [[(Double, Double, Double)]] {
        j.array!.map { f in f.array!.map { r in let a = r.ds; return (a[0], a[1], a[2]) } }
    }

    func rows(_ j: JSON) -> [ShuttleRow] { j.array!.map { let a = $0.ints; return ShuttleRow(a[0], a[1], a[2], a[3]) } }

    func assertRows(_ a: [ShuttleRow], _ b: [ShuttleRow], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, "\(what): rows", file: file, line: line)
        let bad = zip(a, b).enumerated().filter { $0.element.0 != $0.element.1 }.map { "\($0.offset): \($0.element.0) vs \($0.element.1)" }
        XCTAssert(bad.isEmpty, "\(what): \(bad.count) rows differ: \(bad.prefix(5))", file: file, line: line)
    }

    // MARK: units

    func testModelInputPicture() throws {
        let g = try Golden.load("shuttle_units")
        let r = g["resize"]!
        let img = noiseImage(640, 360, seed: 11)
        assertBytes(img.resizeBicubic(160, 90).data, bytes(r["bicubic_640x360_to_160x90"]), "Pillow bicubic, shrink")
        assertBytes(img.resizeBicubic(700, 300).data, bytes(r["bicubic_640x360_to_700x300"]), "Pillow bicubic, mixed")
        let part = img.crop((0, 0, 300, 180))
        assertBytes(part.shrinkArea(3).data, bytes(r["area3_300x180"]), "OpenCV area 3x")
        assertBytes(part.shrinkArea(2).data, bytes(r["area2_300x180"]), "OpenCV area 2x")
        guard case let .object(full)? = g["model_input"] else { return XCTFail("model_input") }
        for (name, v) in full {
            let res: RGBImage
            if name.hasPrefix("crop") {
                let rc = v["rect"]!.ints
                res = noiseImage(1920, 1080, seed: 7).modelInput(rect: (rc[0], rc[1], rc[2], rc[3]))
            } else {
                let wh = name.split(separator: "x").map { Int($0)! }
                res = noiseImage(wh[0], wh[1], seed: v["seed"]!.int!).modelInput()
            }
            XCTAssertEqual(res.width, 512); XCTAssertEqual(res.height, 288)
            let sums = (0..<288).map { y in res.data[(y * 512 * 3)..<((y + 1) * 512 * 3)].reduce(0) { $0 + Int($1) } }
            XCTAssertEqual(sums, v["row_sums"]!.ints, "\(name): row sums")
            if let first = v["first_row"] { assertBytes(Array(res.data[0..<(512 * 3)]), bytes(first), "\(name): first row") }
        }
        let m = g["median"]!
        let imgs = (0..<5).map { noiseImage(7, 5, seed: 20 + $0, tile: (7, 5)) }
        assertBytes(RGBImage.median(imgs).data, bytes(m["odd"]), "median of 5")
        assertBytes(RGBImage.median(Array(imgs.prefix(4))).data, bytes(m["even"]), "median of 4")
        XCTAssertEqual(RGBImage.medianFrames(frameCount: 1000), m["frames_1000"]!.ints)
        XCTAssertEqual(RGBImage.medianFrames(frameCount: 70000), m["frames_70000"]!.ints)
    }

    func testWindowEnsemble() throws {
        let e = try Golden.load("shuttle_units")["ensemble"]!
        assertClose(ShuttleNet.ensembleWeight(8), e["weights"]!.ds, 1e-15, "weights")
        let ens = WindowEnsemble(8)
        var merged: [[Float]] = []
        for w in e["windows"]!.array! { merged.append(ens.push(w.array!.map(\.fs))) }
        merged += ens.flush()
        let want = e["merged"]!.array!.map(\.ds)
        XCTAssertEqual(merged.count, want.count)
        for (k, (a, b)) in zip(merged, want).enumerated() { assertClose(a.map(Double.init), b, 1e-6, "frame \(k)") }
    }

    func gaussHeatmap(_ m: JSON) -> Heatmap {
        var hm = [Double](repeating: 0, count: 288 * 512)
        for b in m["blobs"]!.array! {
            let a = b.ds
            for y in 0..<288 { for x in 0..<512 {
                let dx = Double(x) - a[0], dy = Double(y) - a[1]
                hm[y * 512 + x] += a[3] * exp(-(dx * dx + dy * dy) / (2 * a[2] * a[2]))
            } }
        }
        if let r = m["ring"]?.ds {
            for y in 0..<288 { for x in 0..<512 {
                let d = ((Double(x) - r[0]) * (Double(x) - r[0]) + (Double(y) - r[1]) * (Double(y) - r[1])).squareRoot()
                if d >= r[2] && d <= r[3] { hm[y * 512 + x] = r[4] }
                if d <= r[2] / 3 { hm[y * 512 + x] = r[4] }
            } }
        }
        return Heatmap(hm.map { Float(($0 * 256).rounded(.toNearestOrEven) / 256) })
    }

    func testHeatmapPeaksAndBlobs() throws {
        for (k, m) in try Golden.load("shuttle_units")["heatmaps"]!.array!.enumerated() {
            let hm = gaussHeatmap(m)
            XCTAssertEqual(Double(hm.v.max()!), m["max"]!.d, accuracy: 1e-9, "map \(k) max")
            let wp = hm.weakPeaks(), want = m["weak_peaks"]!.array!.map(\.ds)
            XCTAssertEqual(wp.count, want.count, "map \(k): weak peaks")
            for (a, b) in zip(wp, want) {
                XCTAssertEqual(a.0, b[0], "map \(k) peak x"); XCTAssertEqual(a.1, b[1], "map \(k) peak y")
                XCTAssertEqual(a.2, b[2], accuracy: 1e-7)
            }
            let bc = hm.blobCandidates(), wb = m["candidates"]!.array!.map(\.ds)
            XCTAssertEqual(bc.count, wb.count, "map \(k): blobs")
            for (a, b) in zip(bc, wb) { assertClose(a, b, 1e-6, "map \(k) blob") }
        }
    }

    func testCameraFromCalibration() throws {
        let g = try Golden.load("shuttle_units")
        for key in ["camera", "camera_lens"] {
            let c = g[key]!
            let cam = try Camera.from(try anyCalibration(c["calibration"]!))
            XCTAssertEqual(cam.f, c["f"]!.d, accuracy: 1e-6 * c["f"]!.d, key)
            let R = c["R"]!.array!.map(\.ds)
            assertClose([cam.R.r0, cam.R.r1, cam.R.r2].flatMap { [$0.x, $0.y, $0.z] }, R.flatMap { $0 }, 1e-6, "\(key) R")
            assertClose([cam.t.x, cam.t.y, cam.t.z], c["t"]!.ds, 1e-5, "\(key) t")
            let pts = c["points"]!.array!.map { let a = $0.ds; return Vec3(a[0], a[1], a[2]) }
            assertClose(pts.map { cam.project($0) }, c["project"]!.points, 1e-3, "\(key) project")
            if let d = c["depth"] { assertClose(pts.map { cam.depth($0) }, d.ds, 1e-5, "\(key) depth") }
            if let cen = c["center"] { assertClose([cam.center.x, cam.center.y, cam.center.z], cen.ds, 1e-5, "center") }
            if let j = c["judges_courts"] { XCTAssertEqual(ShuttleTracks.judgesCourts(try anyCalibration(c["calibration"]!)), j.bool!) }
        }
        let calib = try anyCalibration(g["camera"]!["calibration"]!)
        let cam = try Camera.from(calib)
        let dist = ShuttlePath.CourtDistance(calib, cam)
        for p in g["court_distance"]!.array! {
            let xy = p["xy"]!.point, acc = p["acc"]!.point
            let span = dist.airspace(xy)
            if let w = p["airspace"]?.array { assertClose([span?.0 ?? .nan, span?.1 ?? .nan], w.map(\.d), 1e-5, "airspace span") } else { XCTAssertNil(span) }
            let s = dist.fromGravity(xy, acc)
            if p["from_gravity"]! != .null { XCTAssertEqual(s ?? .nan, p["from_gravity"]!.d, accuracy: 1e-6 * p["from_gravity"]!.d) } else { XCTAssertNil(s) }
        }
        let floor = ShuttlePath.floorTest(calib, cam)
        XCTAssertEqual(g["floor"]!["xy"]!.points.map(floor), g["floor"]!["on_floor"]!.bools)
        let mask = ShuttlePath.airspace(cam)
        let probe = g["airspace"]!["xy"]!.points, inside = g["airspace"]!["inside"]!.bools
        let bad = zip(probe, inside).filter { mask.contains($0.0.x, $0.0.y) != $0.1 }.count
        XCTAssertLessThanOrEqual(bad, 6, "airspace mask: \(bad) of \(probe.count) probes differ (outline pixels)")
        for f in g["polyfit"]!.array! {
            let c = Poly.fit(f["x"]!.ds, f["y"]!.ds, f["deg"]!.int!)
            assertRelClose(c.map { Point($0, 0) }, f["coef"]!.ds.map { Point($0, 0) }, 1e-8, "polyfit")
            XCTAssertEqual(Poly.val(c, f["at"]!.d), f["val"]!.d, accuracy: 1e-7)
        }
    }

    func testFlightFit() throws {
        let g = try Golden.load("shuttle_units")
        let calib = try anyCalibration(g["camera"]!["calibration"]!)
        let ff = g["flight_fit"]!
        let tracks: [ShuttleTracks.Tracklet] = ff["tracks"]!.array!.map { t in
            t.array!.map { let a = $0.ds; return ShuttleTracks.TrackPoint(f: Int(a[0]), ci: Int(a[1]), x: a[2], y: a[3], peak: a[4]) }
        }
        let fits = ShuttleTracks.FlightFit(calib, try Camera.from(calib), fps: ff["fps"]!.d).fit(tracks)
        for (a, w) in zip(fits, ff["fits"]!.array!.map(\.ds)) {
            XCTAssertEqual(a.0, w[0], accuracy: 0.05, "rms px")
            XCTAssertEqual(a.1, w[1], accuracy: 1e-9, "share above this court")
            XCTAssertEqual(a.2, w[2], accuracy: 0.05 * w[2], "distance")
        }
    }

    // MARK: the scene beside the court

    func testRowsFromPeaks() throws {
        let g = try Golden.load("shuttle_scene")
        let calib = try anyCalibration(g["calibration"]!)
        let size = g["frame_size"]!.ints, fps = g["fps"]!.d
        let weak = weakPeaks(g["weak"]!)
        let h = g["hands"]!
        let hands = ShuttleTracks.Hands(wrists: h["wrists"]!.array!.map(\.points), bodyH: h["body_h"]!.array!.map(\.ds))
        for key in ["peaks", "peaks_step2"] {
            let w = g[key]!
            let step = w["step"]!.int!
            let sub = stride(from: 0, to: weak.count, by: step).map { weak[$0] }
            let (r, m) = ShuttleTracks.rowsFromPeaks(sub, frameSize: (size[0], size[1]), calib: calib, fps: fps, frameStep: step,
                                                    frames: weak.count, hands: step == 1 ? hands : nil)
            assertRows(r, rows(w["rows"]!), key)
            XCTAssertEqual(m, w["measured"]!.bools, "\(key): measured")
        }
        // intermediate: tracklets and their weights
        let w = g["peaks"]!
        var cands = ShuttleTracks.frameCandidates(weak)
        let grid = ShuttlePath.staticMap(cands.map { $0.filter { $0.score >= 0.3 } }, minCount: ShuttlePath.staticMinCount(fps))
        cands = cands.map { $0.filter { !ShuttlePath.isStatic(grid, $0.x, $0.y) } }
        let px = cands.map { $0.map { ShuttleCandidate($0.x * Double(size[0]) / 512, $0.y * Double(size[1]) / 288, $0.score) } }
        let tracks = ShuttleTracks.link(px, width: size[0], fps: fps).filter { $0.count >= 4 || $0.map(\.peak).max()! >= 0.5 }
        XCTAssertEqual(tracks.map { $0.flatMap { [$0.f, $0.ci] } }, w["tracks"]!.array!.map { $0.array!.flatMap(\.ints) }, "tracklets")
        let weights = ShuttleTracks.trackWeights(tracks, calib: calib, cam: try Camera.from(calib), fps: fps)
        let hd = ShuttleTracks.handDistance(tracks, hands)
        let final = zip(zip(weights, hd), tracks).map { $0.0.1.isFinite && $0.0.1 > 1.5 && $0.1.count >= 8 ? 0.15 : $0.0.0 }
        assertClose(final, w["weights"]!.ds, 1e-12, "tracklet weights")

        let c = g["candidates"]!
        let blobs = weak.map { $0.map { ShuttleCandidate($0.0, $0.1, $0.2) } }
        let (r1, m1) = ShuttlePath.rowsFromCandidates(blobs, frameSize: (size[0], size[1]), calib: calib, fps: fps)
        assertRows(r1, rows(c["rows"]!), "rows_from_candidates")
        XCTAssertEqual(m1, c["measured"]!.bools)
        let (r2, _) = ShuttlePath.rowsFromCandidates(blobs, frameSize: (size[0], size[1]), calib: nil, fps: fps)
        assertRows(r2, rows(c["rows_no_calib"]!), "rows_from_candidates without calibration")
        XCTAssertEqual(ShuttleCSV.write([ShuttleRow(0, 1, 5, 6), ShuttleRow(1, 0, 0, 0)], measured: [false, false]),
                       "Frame,Visibility,X,Y,Source\r\n0,1,5,6,interpolated\r\n1,0,0,0,\r\n")
    }

    // MARK: hits, strokes, points

    func testSyntheticMatch() throws { try runMatch(try Golden.load("shuttle_match"), "match", models: true) }

    func testRealRecordings() throws {
        guard let dir = ProcessInfo.processInfo.environment["BADMINTON_SHUTTLE_GOLDEN_DIR"] else {
            throw XCTSkip("BADMINTON_SHUTTLE_GOLDEN_DIR not set: no real recordings to compare")
        }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        if files.isEmpty { throw XCTSkip("no golden files in \(dir)") }
        for f in files.sorted(by: { $0.path < $1.path }) {
            print("golden \(f.lastPathComponent)")
            try runMatch(try Golden.loadFile(f), f.lastPathComponent, models: false)
        }
    }

    func runMatch(_ g: JSON, _ name: String, models: Bool) throws {
        let calib = try anyCalibration(g["calibration"]!)
        let size = g["frame_size"]!.ints, fps = g["fps"]!.d
        let data = skeleton(g["skeleton"]!, fps: fps, size: (size[0], size[1]))
        let perSide = g["players_per_side"]!.int!
        let rws = rows(g["rows"]!), measured = g["measured"]!.bools
        let tracking = PlayerTracker.track(data, calib: calib, playersPerSide: perSide)
        let tol = 0.0101  // values written rounded to 2 decimals may land on either side of a rounding step

        var variants: [(String, Hits.Options)] = [("plain", Hits.Options())]
        if models {
            let hm = try TreeModel(json: g["hit_model"]!, features: Hits.features)
            let sm = try TreeModel(json: g["side_model"]!, features: Hits.sideFeatureNames)
            var o = Hits.Options(); o.model = hm; o.sideModel = sm
            variants.append(("models", o))
            o.classifier = "full"
            variants.append(("models_full", o))
        }
        var plain: [Hits.Hit] = []
        var ctx: Hits.Context? = nil
        for (vn, opts) in variants {
            let (hits, c) = Hits.run(rows: rws, measured: measured, data: data, court: calib, playersPerSide: perSide, opts: opts, tracking: tracking)
            if vn == "plain" { plain = hits; ctx = c }
            var d = Diff(tol: tol)
            d.compare(Hits.json(hits, fps: fps)["hits"]!, g["hits_" + vn]!)
            d.check("\(name): hits (\(vn))")
        }
        // intermediate: player signals, candidates and the classifier features
        let c = ctx!
        for (p, w) in zip(c.players, g["signals"]!.array!) {
            XCTAssertEqual(p.id, w["id"]!.int!); XCTAssertEqual(p.measured, w["measured"]!.bools, "\(name): pose measured")
            assertClose(p.bodyH, w["body_h"]!.ds, 1e-9, "\(name): body height")
        }
        let cands = Hits.candidates(c.shuttle, c.players, fps: fps, frameH: Double(size[1]), Hits.Options())
        let wc = g["candidates"]!.array!
        XCTAssertEqual(cands.map(\.frame), wc.map { $0["frame"]!.int! }, "\(name): candidate frames")
        XCTAssertEqual(cands.map(\.origin), wc.map { $0["origin"]!.string! }, "\(name): candidate origins")
        assertClose(cands.map(\.kink), wc.map { $0["kink"]!.d }, 1e-9, "\(name): kinks")
        assertClose(cands.flatMap(\.distBH).map { $0.isInfinite ? .nan : $0 }, wc.flatMap { $0["dist_bh"]!.ds }, 1e-9, "\(name): wrist distance")
        assertClose(cands.flatMap(\.wrist), wc.flatMap { $0["wrist"]!.ds }, 1e-9, "\(name): wrist speed")
        let X = Hits.candidateFeatures(cands, c.shuttle, c.players, fps: fps, frameH: Double(size[1]), frameW: Double(size[0]))
        assertClose(X.flatMap { $0 }, g["candidate_features"]!.array!.flatMap(\.ds), 1e-9, "\(name): classifier features")
        if let axis = Hits.courtAxis(calib) {
            let sf = Hits.sideFeatures(cands, c.shuttle, c.players, fps: fps, frameH: Double(size[1]), axis: axis)
            assertClose(sf.flatMap { $0 }, g["side_features"]!.array!.flatMap(\.ds), 1e-6, "\(name): side features")
        }

        // strokes: clips for BST, then the type from the given probabilities
        let shuttle = ShuttleCSV.positions(rws, frames: (data.frame.last ?? 0) + 1)
        let prep = Strokes.prepare(data, tracking, hits: plain.map { Strokes.HitIn(frame: $0.frame, playerID: $0.playerID, side: $0.side) },
                                   shuttle: shuttle, calib: calib, fps: fps)
        let clips = g["clips"]!.array!
        XCTAssertEqual(prep.clips.count, g["clip_count"]?.int ?? clips.count, "\(name): clips")
        for (k, (a, w)) in zip(prep.clips, clips).enumerated() {
            XCTAssertEqual(a.length, w["length"]!.int!, "\(name): clip \(k) length")
            XCTAssertEqual(a.okShare, w["ok_share"]!.d, accuracy: 1e-12, "\(name): clip \(k) ok share")
            func flat(_ j: JSON) -> [Double] { if let a = j.array { return a.flatMap(flat) }; return [j.d] }
            assertClose(a.pose.map(Double.init), flat(w["pose"]!), 2e-6, "\(name): clip \(k) pose")
            assertClose(a.pos.map(Double.init), flat(w["pos"]!), 2e-6, "\(name): clip \(k) pos")
            assertClose(a.shuttle.map(Double.init), flat(w["shuttle"]!), 1e-7, "\(name): clip \(k) shuttle")
        }
        let physics = try g["physics_model"].flatMap { $0 == .null ? nil : try TreeModel(json: $0, features: Strokes.physicsFeatures) }
        let strokes = Strokes.classify(prep, probs: g["bst_probs"]!.array!.map(\.ds), data: data, fps: fps, physics: physics)
        var d = Diff(tol: tol)
        d.compare(.array(Strokes.json(strokes, fps: fps)["strokes"]!.array!), g["strokes"]!)
        d.check("\(name): strokes")

        // points
        let pts = Points.run(strokes: Strokes.json(strokes, fps: fps)["strokes"]!.array!, fps: fps, shuttle: shuttle, data: data,
                             tracking: tracking, court: calib, playersPerSide: perSide)
        var p = Diff(tol: tol)
        p.compare(pts, g["points"]!)
        p.check("\(name): points")
        let labels = g["labels"]!.array!.map { (frame: $0["frame"]!.int!, winner: $0["winner"]!.string!) }
        let lab = Points.run(strokes: Strokes.json(strokes, fps: fps)["strokes"]!.array!, fps: fps, shuttle: shuttle, data: data,
                             tracking: tracking, court: calib, playersPerSide: perSide, labels: labels)
        var q = Diff(tol: tol)
        q.compare(lab, g["points_labelled"]!)
        q.check("\(name): points with a person's calls")

        // a rally's start and end set by hand: that rally is exactly the span, with the hits in it and the winner given
        let real = pts["rallies"]!.array!.filter { $0["dead_ball"]?.bool == false }
        if let r = real.first, let a = r["start_s"]?.double, let b = r["end_s"]?.double {
            let span = Points.UserSpan(startS: max(0, a - 1), endS: b + 0.5, winner: "far")
            let ed = Points.run(strokes: Strokes.json(strokes, fps: fps)["strokes"]!.array!, fps: fps, shuttle: shuttle, data: data,
                                tracking: tracking, court: calib, playersPerSide: perSide, spans: [span])
            let rows = ed["rallies"]!.array!
            let mine = rows.first { $0["edited"] != nil }
            XCTAssertNotNil(mine, "\(name): edited rally")
            XCTAssertEqual(mine?["start_s"]?.double, span.startS)
            XCTAssertEqual(mine?["end_s"]?.double, span.endS)
            XCTAssertEqual(mine?["winner_side"]?.string, "far")
            XCTAssertEqual(mine?["confidence"]?.string, "manual")
            XCTAssertGreaterThanOrEqual(mine?["hits"]?.int ?? 0, r["hits"]?.int ?? 0)
            for (x, y) in zip(rows, rows.dropFirst()) {
                XCTAssertLessThanOrEqual(x["end_s"]!.double!, y["start_s"]!.double! + 1e-9, "\(name): rallies overlap")
            }
        }
        // a rally added by hand with no hit in it, its end a moment past the next rally's start: the next rally keeps
        // 0.1 s clear of it (it used to start inside it, and the app took it for the added one)
        let rows0 = pts["rallies"]!.array!
        if real.count >= 2, let i = rows0.firstIndex(where: { $0 == real[1] }), i > 0,
           let a = rows0[i]["start_s"]?.double, let before = rows0[i - 1]["end_s"]?.double, a - before > 1.5 {
            let span = Points.UserSpan(startS: max(before + 0.3, a - 3), endS: a + 0.2, winner: "near")
            let ed = Points.run(strokes: Strokes.json(strokes, fps: fps)["strokes"]!.array!, fps: fps, shuttle: shuttle, data: data,
                                tracking: tracking, court: calib, playersPerSide: perSide, spans: [span])
            let rows = ed["rallies"]!.array!
            XCTAssertNil(rows.first { $0["edited"] != nil }, "\(name): an empty span makes no rally")
            let next = rows.first { ($0["start_s"]?.double ?? 0) >= span.startS }
            XCTAssertNotNil(next, "\(name): the rally after the span")
            XCTAssertGreaterThanOrEqual(next?["start_s"]?.double ?? 0, span.endS + Points.userGapS - 1e-9, "\(name): keeps clear of the span")
            let prev = rows.last { ($0["end_s"]?.double ?? 0) <= span.endS }
            XCTAssertLessThanOrEqual(prev?["end_s"]?.double ?? 0, span.startS - Points.userGapS + 1e-9, "\(name): the rally before keeps clear")
        } else {
            XCTFail("\(name): no gap before the second rally to test an added span in")
        }
    }
}
