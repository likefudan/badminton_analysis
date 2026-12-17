import Foundation
#if canImport(Android)
import Android  // exp(Float) on Android (Darwin gets it through Foundation)
#endif
import XCTest
@testable import AnalysisKit

/// The per-frame pixel code was rewritten for speed (pointer loops, fused passes, a peak search
/// that only looks at pixels above the threshold). These tests keep the straightforward versions
/// they replaced (`Ref`, copied unchanged) and check that the fast ones give the same bytes / floats
/// on random pictures of the sizes the app sees.
final class FastPathTests: XCTestCase {
    func image(_ w: Int, _ h: Int, seed: Int) -> RGBImage { RGBImage(width: w, height: h, data: lcgBytes(w * h * 3, seed: seed)) }

    /// A BGRA frame (row padding like a CVPixelBuffer) with the same pixels as `img`.
    func bgra(_ img: RGBImage, pad: Int = 64) -> (bytes: [UInt8], bpr: Int) {
        let bpr = img.width * 4 + pad
        var out = [UInt8](repeating: 7, count: bpr * img.height)
        for y in 0..<img.height { for x in 0..<img.width {
            let s = (y * img.width + x) * 3, d = y * bpr + x * 4
            // RGBImage is RGB; BGRA stores B first
            out[d] = img.data[s + 2]; out[d + 1] = img.data[s + 1]; out[d + 2] = img.data[s]; out[d + 3] = 255
        } }
        return (out, bpr)
    }

    func testBicubicPasses() {
        for (w, h, ow, oh, seed) in [(640, 360, 160, 90, 1), (640, 360, 700, 300, 2), (1280, 720, 512, 288, 3),
                                     (1920, 1080, 512, 288, 4), (300, 900, 512, 288, 5), (517, 291, 512, 288, 6)] {
            let img = image(w, h, seed: seed)
            XCTAssertEqual(img.resizeBicubic(ow, oh).data, Ref.resizeBicubic(img, ow, oh).data, "\(w)x\(h) -> \(ow)x\(oh)")
        }
    }

    func testShrinkArea() {
        for (w, h, k) in [(300, 180, 3), (300, 180, 2), (1280, 720, 4), (301, 181, 3)] {
            let img = image(w, h, seed: w + k)
            XCTAssertEqual(img.shrinkArea(k).data, Ref.shrinkArea(img, k).data, "\(w)x\(h) / \(k)")
        }
    }

    func testModelInputFromFrame() {
        // 4K (k = 3), 2.7K (k = 2), 1080p and 720p (k = 1: bicubic straight from the frame), portrait, odd
        for (w, h) in [(3840, 2160), (2704, 1520), (1920, 1080), (1280, 720), (1080, 1920), (2000, 1126)] {
            let img = image(w, h, seed: w)
            let (bytes, bpr) = bgra(img)
            let want = Ref.modelInput(img)
            bytes.withUnsafeBufferPointer { p in
                let px = PixelImage(width: w, height: h, bytesPerRow: bpr, order: .bgra, data: p)
                XCTAssertEqual(RGBImage.modelInput(px).data, want.data, "\(w)x\(h)")
            }
        }
    }

    func testWindowEnsemble() {
        var lcg = UInt64(12345)
        func rnd() -> Float { lcg = lcg &* 6364136223846793005 &+ 1442695040888963407; return Float(lcg >> 40) / Float(1 << 24) }
        let len = 97
        let a = WindowEnsemble(8), b = Ref.Ensemble(8)
        for _ in 0..<30 {
            let w = (0..<8).map { _ in (0..<len).map { _ in rnd() } }
            XCTAssertEqual(a.push(w), b.push(w))
        }
        XCTAssertEqual(a.flush(), b.flush())
    }

    func testWeakPeaks() {
        var lcg = UInt64(99)
        func rnd() -> Float { lcg = lcg &* 6364136223846793005 &+ 1442695040888963407; return Float(lcg >> 40) / Float(1 << 24) }
        for trial in 0..<6 {
            // mostly below the threshold, a few blobs and plateaus (ties), values on the edges
            var v = [Float](repeating: 0, count: 288 * 512)
            for i in v.indices { v[i] = rnd() * 0.06 }
            for _ in 0..<(trial * 3) {
                let cx = Int(rnd() * 512), cy = Int(rnd() * 288), peak = rnd()
                for y in max(0, cy - 6)...min(287, cy + 6) { for x in max(0, cx - 6)...min(511, cx + 6) {
                    let d = Float((x - cx) * (x - cx) + (y - cy) * (y - cy))
                    v[y * 512 + x] = max(v[y * 512 + x], (peak * exp(-d / 8) * 64).rounded() / 64)
                } }
            }
            v[0] = 0.9; v[511] = 0.9; v[287 * 512] = 0.5; v[287 * 512 + 511] = 0.5
            let hm = Heatmap(v)
            let a = hm.weakPeaks(), b = Ref.weakPeaks(hm)
            XCTAssertEqual(a.count, b.count, "trial \(trial)")
            for (p, q) in zip(a, b) { XCTAssert(p == q, "trial \(trial): \(p) vs \(q)") }
            let c = hm.weakPeaks(thr: 0.01, k: 50), d = Ref.weakPeaks(hm, thr: 0.01, k: 50)
            XCTAssertEqual(c.count, d.count)
            for (p, q) in zip(c, d) { XCTAssert(p == q, "trial \(trial) low thr: \(p) vs \(q)") }
        }
    }

    func testResizeLinear() {
        for (w, h, roi, ow, oh) in [(1920, 1080, (0, 0, 1920, 1080), 640, 360), (3840, 2160, (300, 200, 3500, 2000), 640, 357),
                                    (640, 480, (10, 20, 600, 400), 640, 432), (200, 100, (0, 0, 200, 100), 640, 320)] {
            let img = image(w, h, seed: w + ow)
            let (bytes, bpr) = bgra(img)
            bytes.withUnsafeBufferPointer { p in
                let px = PixelImage(width: w, height: h, bytesPerRow: bpr, order: .bgra, data: p)
                XCTAssertEqual(ImageOps.resizeLinear(px, roi: roi, width: ow, height: oh),
                               Ref.resizeLinear(px, roi: roi, width: ow, height: oh), "\(w)x\(h) \(roi) -> \(ow)x\(oh)")
            }
        }
    }

    func testThumbnail() {
        for (w, h) in [(3840, 2160), (1920, 1080), (1280, 720), (1000, 700)] {
            let img = image(w, h, seed: h)
            let (bytes, bpr) = bgra(img)
            bytes.withUnsafeBufferPointer { p in
                let px = PixelImage(width: w, height: h, bytesPerRow: bpr, order: .bgra, data: p)
                XCTAssertEqual(Appearance.thumbnail(px), Ref.thumbnail(px), "\(w)x\(h)")
            }
        }
    }

    func testWarpBGR() {
        let img = image(1920, 1080, seed: 3)
        let (bytes, bpr) = bgra(img)
        bytes.withUnsafeBufferPointer { p in
            let px = PixelImage(width: 1920, height: 1080, bytesPerRow: bpr, order: .bgra, data: p)
            for box in [Box(100, 200, 300, 600), Box(-50, -20, 150, 400), Box(1800, 900, 2000, 1200)] {
                let (c, s) = PoseModel.centerScale(box)
                let m = PoseModel.warpMatrix(center: c, scale: s)
                var viaClosure = [UInt8](repeating: 0, count: PoseModel.inputWidth * PoseModel.inputHeight * 3)
                ImageOps.warpAffineLinear(px, m, width: PoseModel.inputWidth, height: PoseModel.inputHeight) { x, y, b, g, r in
                    let o = (y * PoseModel.inputWidth + x) * 3
                    viaClosure[o] = b; viaClosure[o + 1] = g; viaClosure[o + 2] = r
                }
                XCTAssertEqual(ImageOps.warpAffineLinear(px, m, width: PoseModel.inputWidth, height: PoseModel.inputHeight), viaClosure)
            }
        }
    }
}

extension FastPathTests {
    /// Old vs new time per call (`ANALYSISKIT_BENCH=1 swift test -c release --filter testSpeed`).
    func testSpeed() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANALYSISKIT_BENCH"] != nil)
        func ms(_ n: Int = 5, _ f: () -> Void) -> Double {
            let t = Date(); for _ in 0..<n { f() }; return Date().timeIntervalSince(t) * 1000 / Double(n)
        }
        for (w, h) in [(3840, 2160), (1920, 1080)] {
            let img = image(w, h, seed: 1)
            let (bytes, bpr) = bgra(img)
            bytes.withUnsafeBufferPointer { p in
                let px = PixelImage(width: w, height: h, bytesPerRow: bpr, order: .bgra, data: p)
                print(String(format: "BENCH %dx%d modelInput old %.1f ms new %.1f ms", w, h,
                             ms { _ = Ref.modelInput(RGBImage(px)) }, ms { _ = RGBImage.modelInput(px) }))
                print(String(format: "BENCH %dx%d thumbnail old %.1f ms new %.1f ms", w, h,
                             ms { _ = Ref.thumbnail(px) }, ms { _ = Appearance.thumbnail(px) }))
                let roi = (w / 10, h / 5, w * 9 / 10, h * 9 / 10)
                print(String(format: "BENCH %dx%d letterbox old %.1f ms new %.1f ms", w, h,
                             ms { _ = Ref.resizeLinear(px, roi: roi, width: 640, height: 320) },
                             ms { _ = ImageOps.resizeLinear(px, roi: roi, width: 640, height: 320) }))
            }
        }
        let maps = (0..<8).map { j in (0..<(288 * 512)).map { Float(($0 * 7 + j) % 1000) / 20000 } }
        let a = WindowEnsemble(8), b = Ref.Ensemble(8)
        for _ in 0..<8 { _ = a.push(maps); _ = b.push(maps) }
        print(String(format: "BENCH ensemble old %.1f ms new %.1f ms", ms(20) { _ = b.push(maps) }, ms(20) { _ = a.push(maps) }))
        let hm = Heatmap(maps[0])
        print(String(format: "BENCH weakPeaks old %.1f ms new %.1f ms", ms(20) { _ = Ref.weakPeaks(hm) }, ms(20) { _ = hm.weakPeaks() }))
    }
}

/// The versions the fast code replaced, unchanged (2026-12-09).
enum Ref {
    static func shrinkArea(_ img: RGBImage, _ k: Int) -> RGBImage {
        let width = img.width, height = img.height, data = img.data
        let w = width / k, h = height / k
        if width % k != 0 || height % k != 0 { return img.resizeArea(w, h) }
        var out = [UInt8](repeating: 0, count: w * h * 3)
        let scale = Float(1) / Float(k * k)
        if k == 2 {
            for y in 0..<h { for x in 0..<w { for c in 0..<3 {
                let a = (2 * y * width + 2 * x) * 3 + c
                let s = Int(data[a]) + Int(data[a + 3]) + Int(data[a + width * 3]) + Int(data[a + width * 3 + 3])
                out[(y * w + x) * 3 + c] = UInt8((s + 2) >> 2)
            } } }
            return RGBImage(width: w, height: h, data: out)
        }
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    var s = 0
                    for dy in 0..<k {
                        let row = ((y * k + dy) * width + x * k) * 3 + c
                        for dx in 0..<k { s += Int(data[row + dx * 3]) }
                    }
                    let v = (Float(s) * scale).rounded(.toNearestOrEven)
                    out[(y * w + x) * 3 + c] = UInt8(max(0, min(255, v)))
                }
            }
        }
        return RGBImage(width: w, height: h, data: out)
    }

    static func resizeBicubic(_ img: RGBImage, _ outW: Int, _ outH: Int) -> RGBImage {
        if outW == img.width && outH == img.height { return img }
        let dh = img.height - outH, dw = img.width - outW
        if dh > 0 && dh > dw * 2 { return passHorizontal(passVertical(img, outH), outW) }
        return passVertical(passHorizontal(img, outW), outH)
    }

    static func passHorizontal(_ img: RGBImage, _ outW: Int) -> RGBImage {
        let width = img.width, height = img.height, data = img.data
        if outW == width { return img }
        let horiz = RGBImage.pillowCoeffs(width, outW)
        var out = [UInt8](repeating: 0, count: outW * height * 3)
        for y in 0..<height {
            let row = y * width * 3
            for x in 0..<outW {
                let (xmin, k) = horiz[x]
                for c in 0..<3 {
                    var ss = Int32(1) << (RGBImage.precisionBits - 1)
                    for i in 0..<k.count { ss &+= Int32(data[row + (xmin + i) * 3 + c]) &* k[i] }
                    out[(y * outW + x) * 3 + c] = RGBImage.clip8(ss)
                }
            }
        }
        return RGBImage(width: outW, height: height, data: out)
    }

    static func passVertical(_ img: RGBImage, _ outH: Int) -> RGBImage {
        let width = img.width, height = img.height, data = img.data
        if outH == height { return img }
        let vert = RGBImage.pillowCoeffs(height, outH)
        var out = [UInt8](repeating: 0, count: width * outH * 3)
        for y in 0..<outH {
            let (ymin, k) = vert[y]
            for x in 0..<width {
                for c in 0..<3 {
                    var ss = Int32(1) << (RGBImage.precisionBits - 1)
                    for i in 0..<k.count { ss &+= Int32(data[((ymin + i) * width + x) * 3 + c]) &* k[i] }
                    out[(y * width + x) * 3 + c] = RGBImage.clip8(ss)
                }
            }
        }
        return RGBImage(width: width, height: outH, data: out)
    }

    static func modelInput(_ img: RGBImage) -> RGBImage {
        var img = img
        let k = min(img.width / (2 * ShuttleNet.width), img.height / (2 * ShuttleNet.height))
        if k >= 2 { img = shrinkArea(img, k) }
        return resizeBicubic(img, ShuttleNet.width, ShuttleNet.height)
    }

    final class Ensemble {
        let n: Int
        let w: [Double]
        var buf: [[[Float]]] = []
        var count = 0
        init(_ n: Int) { self.n = n; self.w = ShuttleNet.ensembleWeight(n) }

        func push(_ out: [[Float]]) -> [Float] {
            buf.append(out)
            if buf.count > n { buf.removeFirst() }
            count += 1
            let k = buf.count, len = out[0].count
            var acc = [Double](repeating: 0, count: len)
            if count < n {
                for j in 0..<k { let p = buf[k - 1 - j][j]; for i in 0..<len { acc[i] += Double(p[i]) } }
                return acc.map { Float(Float($0) / Float(count)) }
            }
            for j in 0..<k {
                let p = buf[k - 1 - j][j], wt = w[n - 1 - j]
                for i in 0..<len { acc[i] += Double(p[i]) * wt }
            }
            return acc.map { Float($0) }
        }

        func flush() -> [[Float]] {
            var res: [[Float]] = []
            let k = buf.count
            guard k > 0 else { return res }
            let len = buf[0][0].count
            for f in 1..<n {
                var acc = [Double](repeating: 0, count: len)
                for j in 0..<k where f + j < n { let p = buf[k - 1 - j][f + j]; for i in 0..<len { acc[i] += Double(p[i]) } }
                res.append(acc.map { Float(Float($0) / Float(n - f)) })
            }
            return res
        }
    }

    static func weakPeaks(_ hm: Heatmap, thr: Float = ShuttleNet.weakMin, k: Int = ShuttleNet.weakPeaks, radius: Int = 3) -> [(Double, Double, Double)] {
        let v = hm.v, w = Heatmap.w, h = Heatmap.h
        var rowMax = [Float](repeating: 0, count: v.count)
        for y in 0..<h {
            let base = y * w
            for x in 0..<w {
                var m = -Float.infinity
                for xx in max(0, x - radius)...min(w - 1, x + radius) { m = max(m, v[base + xx]) }
                rowMax[base + x] = m
            }
        }
        var cand: [(Float, Int)] = []
        for y in 0..<h {
            for x in 0..<w {
                let val = v[y * w + x]
                if val < thr { continue }
                var m = -Float.infinity
                for yy in max(0, y - radius)...min(h - 1, y + radius) { m = max(m, rowMax[yy * w + x]) }
                if val >= m { cand.append((val, y * w + x)) }
            }
        }
        cand.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
        var out: [(Double, Double, Double)] = []
        let r2 = Double(radius * radius)
        for (val, i) in cand {
            let x = Double(i % w), y = Double(i / w)
            if out.allSatisfy({ (x - $0.0) * (x - $0.0) + (y - $0.1) * (y - $0.1) > r2 }) {
                out.append((x, y, Double(val)))
                if out.count == k { break }
            }
        }
        return out
    }

    static func resizeLinear(_ src: PixelImage, roi: (Int, Int, Int, Int)? = nil, width dw: Int, height dh: Int) -> [UInt8] {
        let (x0, y0, x1, y1) = roi ?? (0, 0, src.width, src.height)
        let sw = x1 - x0, sh = y1 - y0
        var out = [UInt8](repeating: 0, count: dw * dh * 3)
        if sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0 { return out }
        let step = src.step, rgba = src.order == .rgba
        func px(_ x: Int, _ y: Int, _ c: Int) -> Int {
            let o = (y0 + y) * src.bytesPerRow + (x0 + x) * step
            return Int(src.data[o + (rgba ? 2 - c : c)])
        }
        let one = 2048
        func table(_ n: Int, _ size: Int, _ inv: Double, clampEdges: Bool) -> ([Int], [Int32], [Int32]) {
            let scale = 1.0 / inv
            var ofs = [Int](repeating: 0, count: n), a0 = [Int32](repeating: 0, count: n), a1 = a0
            for d in 0..<n {
                var f = Float((Double(d) + 0.5) * scale - 0.5)
                var s = Int(f.rounded(.down))
                f -= Float(s)
                if clampEdges {
                    if s < 0 { f = 0; s = 0 }
                    if s >= size - 1 { f = 0; s = size - 1 }
                }
                ofs[d] = s
                a0[d] = Int32(((1 - f) * Float(one)).rounded(.toNearestOrEven))
                a1[d] = Int32((f * Float(one)).rounded(.toNearestOrEven))
            }
            return (ofs, a0, a1)
        }
        let (xo, xa0, xa1) = table(dw, sw, Double(dw) / Double(sw), clampEdges: true)
        let (yo, ya0, ya1) = table(dh, sh, Double(dh) / Double(sh), clampEdges: false)
        var cache: [Int: [Int32]] = [:]
        func hrow(_ y: Int) -> [Int32] {
            if let r = cache[y] { return r }
            var r = [Int32](repeating: 0, count: dw * 3)
            for x in 0..<dw {
                let s = xo[x], s1 = s + 1 < sw ? s + 1 : s
                for c in 0..<3 {
                    r[x * 3 + c] = s + 1 >= sw ? Int32(px(s, y, c) * one)
                        : Int32(px(s, y, c)) * xa0[x] + Int32(px(s1, y, c)) * xa1[x]
                }
            }
            if cache.count > 8 { cache.removeAll(keepingCapacity: true) }
            cache[y] = r
            return r
        }
        out.withUnsafeMutableBufferPointer { o in
            for y in 0..<dh {
                let r0 = hrow(min(max(yo[y], 0), sh - 1)), r1 = hrow(min(max(yo[y] + 1, 0), sh - 1))
                let b0 = Int64(ya0[y]), b1 = Int64(ya1[y])
                for i in 0..<(dw * 3) {
                    let v = (Int64(r0[i]) * b0 + Int64(r1[i]) * b1 + (1 << 21)) >> 22
                    o[y * dw * 3 + i] = UInt8(clamping: v)
                }
            }
        }
        return out
    }

    static func thumbnail(_ img: PixelImage, width tw: Int = 64, height th: Int = 36) -> [Float] {
        let W = img.width, H = img.height
        var g = [Int](repeating: 0, count: W * H)
        for y in 0..<H { for x in 0..<W { let (b, gg, r) = img.bgr(x, y); g[y * W + x] = Appearance.gray(b: b, g: gg, r: r) } }
        var out = [Float](repeating: 0, count: tw * th)
        if W % tw == 0 && H % th == 0 {
            let sx = W / tw, sy = H / th, area = sx * sy
            for ty in 0..<th { for tx in 0..<tw {
                var s = 0
                for y in ty * sy..<(ty + 1) * sy { for x in tx * sx..<(tx + 1) * sx { s += g[y * W + x] } }
                out[ty * tw + tx] = Float((Double(s) / Double(area)).rounded(.toNearestOrEven))
            } }
            return out
        }
        let fx = Double(W) / Double(tw), fy = Double(H) / Double(th)
        func spans(_ n: Int, _ f: Double, _ limit: Int) -> [[(Int, Double)]] {
            (0..<n).map { o in
                let a = Double(o) * f, b = a + f
                var w: [(Int, Double)] = []
                var i = Int(a.rounded(.down))
                while Double(i) < b && i < limit {
                    let lo = max(a, Double(i)), hi = min(b, Double(i + 1))
                    if hi > lo { w.append((i, (hi - lo) / f)) }
                    i += 1
                }
                return w
            }
        }
        let xs = spans(tw, fx, W), ys = spans(th, fy, H)
        for ty in 0..<th { for tx in 0..<tw {
            var s = 0.0
            for (y, wy) in ys[ty] { for (x, wx) in xs[tx] { s += Double(g[y * W + x]) * wx * wy } }
            out[ty * tw + tx] = Float(min(255, max(0, s.rounded(.toNearestOrEven))))
        } }
        return out
    }
}
