// Port of src/badminton/court.py and lens.py: the court model and the image <-> court mapping.
//
// Court coordinates are metres seen from above: x across (0 = left doubles sideline as seen
// from the camera, 6.10 = right), y along (0 = near baseline, 13.40 = far baseline).
import Foundation

public enum Court {
    public static let length = 13.40
    public static let width = 6.10
    public static let netY = length / 2
    public static let singlesInset = 0.46
    public static let shortService = 1.98
    public static let longServiceDoubles = 0.76

    static let nearShort = netY - shortService
    static let farShort = netY + shortService
    static let nearLong = longServiceDoubles
    static let farLong = length - longServiceDoubles
    static let cx = width / 2

    /// Named floor points (line intersections), in the order the calibration tool asks for them.
    public static let markers: [(String, Point)] = [
        ("near_left_corner", Point(0, 0)),
        ("near_right_corner", Point(width, 0)),
        ("far_right_corner", Point(width, length)),
        ("far_left_corner", Point(0, length)),
        ("near_short_service_left", Point(0, nearShort)),
        ("near_short_service_right", Point(width, nearShort)),
        ("far_short_service_right", Point(width, farShort)),
        ("far_short_service_left", Point(0, farShort)),
        ("near_short_service_center", Point(cx, nearShort)),
        ("far_short_service_center", Point(cx, farShort)),
        ("near_long_service_left", Point(0, nearLong)),
        ("near_long_service_right", Point(width, nearLong)),
        ("far_long_service_right", Point(width, farLong)),
        ("far_long_service_left", Point(0, farLong)),
        ("net_left", Point(0, netY)),
        ("net_right", Point(width, netY)),
    ]
    public static let marker: [String: Point] = Dictionary(uniqueKeysWithValues: markers)

    /// All painted lines as segments in court coordinates.
    public static func lines() -> [(Point, Point)] {
        let L = length, W = width, s = singlesInset
        return [
            (Point(0, 0), Point(W, 0)), (Point(0, L), Point(W, L)),
            (Point(0, 0), Point(0, L)), (Point(W, 0), Point(W, L)),
            (Point(s, 0), Point(s, L)), (Point(W - s, 0), Point(W - s, L)),
            (Point(0, nearShort), Point(W, nearShort)), (Point(0, farShort), Point(W, farShort)),
            (Point(0, nearLong), Point(W, nearLong)), (Point(0, farLong), Point(W, farLong)),
            (Point(cx, 0), Point(cx, nearShort)), (Point(cx, farShort), Point(cx, L)),
            (Point(0, netY), Point(W, netY)),
        ]
    }

    /// True for points on the court or close enough that a player could stand there.
    @inlinable public static func inPlayArea(_ p: Point, sideMargin: Double = 1.0, endMargin: Double = 2.0) -> Bool {
        p.x >= -sideMargin && p.x <= width + sideMargin && p.y >= -endMargin && p.y <= length + endMargin
    }
}

// MARK: - Homography

public struct Homography: Equatable {
    public var m: Matrix  // 3 x 3

    public init(_ m: Matrix) { self.m = m }

    public var inverse: Homography? { m.inverse.map(Homography.init) }

    /// cv2.perspectiveTransform for one point.
    @inlinable public func apply(_ p: Point) -> Point {
        let a = m.a
        let w = a[6] * p.x + a[7] * p.y + a[8]
        guard abs(w) > Double(Float.ulpOfOne) else { return Point(0, 0) }
        return Point((a[0] * p.x + a[1] * p.y + a[2]) / w, (a[3] * p.x + a[4] * p.y + a[5]) / w)
    }

    /// cv2.findHomography(src, dst, 0): normalised DLT over all points, then
    /// Levenberg-Marquardt on the distance in `dst`. nil when the points are degenerate.
    public static func fit(_ srcIn: [Point], _ dstIn: [Point]) -> Homography? {
        // OpenCV converts both point sets to float32 first
        let f32 = { (p: Point) in Point(Double(Float(p.x)), Double(Float(p.y))) }
        let src = srcIn.map(f32), dst = dstIn.map(f32)
        let n = src.count
        guard n >= 4, dst.count == n else { return nil }
        func normaliser(_ p: [Point]) -> (c: Point, s: Point)? {
            let c = p.reduce(Point(0, 0), +) / Double(p.count)
            var s = Point(0, 0)
            for q in p { s += Point(abs(q.x - c.x), abs(q.y - c.y)) }
            if abs(s.x) < Double.ulpOfOne || abs(s.y) < Double.ulpOfOne { return nil }
            return (c, Point(Double(p.count) / s.x, Double(p.count) / s.y))
        }
        guard let ns = normaliser(src), let nd = normaliser(dst) else { return nil }
        var LtL = Matrix(9, 9)
        for i in 0..<n {
            let X = (src[i].x - ns.c.x) * ns.s.x, Y = (src[i].y - ns.c.y) * ns.s.y
            let x = (dst[i].x - nd.c.x) * nd.s.x, y = (dst[i].y - nd.c.y) * nd.s.y
            let Lx: [Double] = [X, Y, 1, 0, 0, 0, -x * X, -x * Y, -x]
            let Ly: [Double] = [0, 0, 0, X, Y, 1, -y * X, -y * Y, -y]
            for j in 0..<9 { for k in j..<9 { LtL[j, k] += Lx[j] * Lx[k] + Ly[j] * Ly[k] } }
        }
        for j in 0..<9 { for k in 0..<j { LtL[j, k] = LtL[k, j] } }
        let (_, vecs) = LtL.symmetricEigen()
        var H0 = Matrix(3, 3)
        for i in 0..<9 { H0.a[i] = vecs[i, 0] }
        let invHnorm = Matrix([[1 / nd.s.x, 0, nd.c.x], [0, 1 / nd.s.y, nd.c.y], [0, 0, 1]])
        let Hnorm2 = Matrix([[ns.s.x, 0, -ns.c.x * ns.s.x], [0, ns.s.y, -ns.c.y * ns.s.y], [0, 0, 1]])
        var H = invHnorm * H0 * Hnorm2
        guard abs(H[2, 2]) > 0 else { return nil }
        H = (1 / H[2, 2]) * H
        if n > 4 { H = refine(H, src, dst) }
        guard H.a.allSatisfy({ $0.isFinite }) else { return nil }
        return Homography(H)
    }

    /// Levenberg-Marquardt over h0..h7 (h8 = 1), minimising the squared distances in dst.
    static func refine(_ H: Matrix, _ src: [Point], _ dst: [Point]) -> Matrix {
        var h = Array(H.a[0..<8])
        func residuals(_ h: [Double]) -> (r: [Double], J: Matrix) {
            var r = [Double](), J = Matrix(2 * src.count, 8)
            for (i, (s, d)) in zip(src, dst).enumerated() {
                let w = h[6] * s.x + h[7] * s.y + 1
                let iw = abs(w) > Double.ulpOfOne ? 1 / w : 0
                let u = (h[0] * s.x + h[1] * s.y + h[2]) * iw, v = (h[3] * s.x + h[4] * s.y + h[5]) * iw
                r.append(u - d.x); r.append(v - d.y)
                let ru = 2 * i, rv = 2 * i + 1
                J[ru, 0] = s.x * iw; J[ru, 1] = s.y * iw; J[ru, 2] = iw
                J[ru, 6] = -u * s.x * iw; J[ru, 7] = -u * s.y * iw
                J[rv, 3] = s.x * iw; J[rv, 4] = s.y * iw; J[rv, 5] = iw
                J[rv, 6] = -v * s.x * iw; J[rv, 7] = -v * s.y * iw
            }
            return (r, J)
        }
        var lambda = 1e-3
        var (r, J) = residuals(h)
        var cost = r.reduce(0) { $0 + $1 * $1 }
        for _ in 0..<100 {
            let Jt = J.transposed
            let JtJ = Jt * J
            let g = Jt * r
            var A = JtJ
            for k in 0..<8 { A[k, k] += lambda * max(JtJ[k, k], 1e-12) }
            guard let step = A.solve(g.map { -$0 }) else { break }
            let trial = zip(h, step).map { $0 + $1 }
            let (r2, J2) = residuals(trial)
            let c2 = r2.reduce(0) { $0 + $1 * $1 }
            if c2 < cost {
                let done = (cost - c2) <= 1e-16 * max(cost, 1e-300) || step.map(abs).max()! < 1e-15
                h = trial; r = r2; J = J2; cost = c2; lambda = max(lambda / 10, 1e-12)
                if done { break }
            } else {
                lambda *= 10
                if lambda > 1e12 { break }
            }
        }
        return Matrix([[h[0], h[1], h[2]], [h[3], h[4], h[5]], [h[6], h[7], 1]])
    }
}

// MARK: - Lens

/// Radial lens distortion (lens.py): u = c + (p - c)(1 + k1 r^2 + k2 r^4), r = |p - c| / R,
/// with c the picture centre and R half the picture diagonal.
public struct Lens: Equatable {
    public static let rMax = 1.2
    static let minSlope = 0.2
    public let k1: Double, k2: Double
    let rLim: Double

    public init?(k1: Double, k2: Double = 0) {
        guard k1.isFinite, k2.isFinite else { return nil }
        self.k1 = k1; self.k2 = k2
        var lim = Lens.rMax
        for r in PyMath.linspace(0, Lens.rMax, 241) where Lens.slope(r, k1, k2) < Lens.minSlope {
            lim = r; break
        }
        if lim < 1.0 { return nil }
        rLim = lim
    }

    public var isIdentity: Bool { k1 == 0 && k2 == 0 }

    static func slope(_ r: Double, _ k1: Double, _ k2: Double) -> Double {
        let r2 = r * r; return 1 + 3 * k1 * r2 + 5 * k2 * r2 * r2
    }
    func poly(_ r: Double) -> Double { let r2 = r * r; return r * (1 + k1 * r2 + k2 * r2 * r2) }

    /// Straightened radius of picture radius r.
    func g(_ r: Double) -> Double {
        r <= rLim ? poly(r) : poly(rLim) + Lens.slope(rLim, k1, k2) * (r - rLim)
    }
    func gInv(_ rho: Double) -> Double {
        let gLim = poly(rLim), sLim = Lens.slope(rLim, k1, k2)
        if rho > gLim { return rLim + (rho - gLim) / sLim }
        var r = min(max(rho, 0), rLim)
        for _ in 0..<25 { r = min(max(r - (poly(r) - rho) / Lens.slope(r, k1, k2), 0), rLim) }
        return r
    }
    func radial(_ p: Point, _ size: (Int, Int), _ fn: (Double) -> Double) -> Point {
        if isIdentity { return p }
        let w = Double(size.0), h = Double(size.1)
        let c = Point(w / 2, h / 2), R = (w * w + h * h).squareRoot() / 2
        let d = p - c
        let r = d.norm / R
        let gain = r > 1e-12 ? fn(r) / r : 1.0
        return c + d * gain
    }
    public func undistort(_ p: Point, _ size: (Int, Int)) -> Point { radial(p, size, g) }
    public func distort(_ p: Point, _ size: (Int, Int)) -> Point { radial(p, size, gInv) }
}

// MARK: - Calibration

public struct CalibrationError: Error, CustomStringConvertible {
    public let description: String
}

public struct CourtCalibration {
    public let imagePoints: [(String, Point)]  // pixels of the recorded picture, in file order
    public let frameSize: (Int, Int)
    public let lens: Lens?
    public let H: Homography  // straightened image -> court
    public let Hinv: Homography  // court -> straightened image
    public private(set) var reprojectionErrorPx: Double = 0

    public init(imagePoints: [(String, Point)], frameSize: (Int, Int), lens: Lens? = nil) throws {
        let unknown = imagePoints.map(\.0).filter { Court.marker[$0] == nil }
        if !unknown.isEmpty { throw CalibrationError(description: "未知的球场标记点: \(unknown.sorted())") }
        if imagePoints.count < 4 { throw CalibrationError(description: "至少需要 4 个标记点（建议 6 个以上）") }
        self.imagePoints = imagePoints
        self.frameSize = frameSize
        let lensUsed = (lens?.isIdentity ?? true) ? nil : lens
        self.lens = lensUsed
        let flat = imagePoints.map { lensUsed?.undistort($0.1, frameSize) ?? $0.1 }
        let court = imagePoints.map { Court.marker[$0.0]! }
        guard let H = Homography.fit(flat, court), let Hinv = H.inverse else {
            throw CalibrationError(description: "标记点共线或重复，无法计算单应矩阵")
        }
        self.H = H; self.Hinv = Hinv
        let l = lensUsed
        let errs = zip(imagePoints, court).map { (ip, c) -> Double in
            let p = Hinv.apply(c)
            return ((l?.distort(p, frameSize) ?? p) - ip.1).norm
        }
        reprojectionErrorPx = errs.reduce(0, +) / Double(errs.count)
    }

    public func undistort(_ p: Point) -> Point { lens?.undistort(p, frameSize) ?? p }
    public func distort(_ p: Point) -> Point { lens?.distort(p, frameSize) ?? p }
    public func toImage(_ courtXY: Point) -> Point { distort(Hinv.apply(courtXY)) }
    public func toCourt(_ imageXY: Point) -> Point { H.apply(undistort(imageXY)) }

    // court.json, as CourtCalibration.save / load write and read it
    public static func load(json data: Data) throws -> CourtCalibration {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let size = obj["frame_size"] as? [Any], size.count == 2,
              let raw = obj["image_points"] as? [String: Any] else {
            throw CalibrationError(description: "court.json 格式不对")
        }
        // JSONSerialization does not keep key order; the fit does not depend on it except
        // through rounding, so use the canonical marker order.
        var pts: [(String, Point)] = []
        for (name, _) in Court.markers {
            if let v = raw[name] as? [Any], v.count == 2, let x = num(v[0]), let y = num(v[1]) { pts.append((name, Point(x, y))) }
        }
        for k in raw.keys where Court.marker[k] == nil { pts.append((k, Point(0, 0))) }  // reported as unknown
        var lens: Lens? = nil
        if let l = obj["lens"] as? [String: Any] {
            if let model = l["model"] as? String, model != "radial" {
                throw CalibrationError(description: "不认识的镜头模型: \(model)")
            }
            lens = Lens(k1: num(l["k1"] as Any) ?? 0, k2: num(l["k2"] as Any) ?? 0)
        }
        return try CourtCalibration(imagePoints: pts, frameSize: (Int(num(size[0]) ?? 0), Int(num(size[1]) ?? 0)), lens: lens)
    }

    public func jsonValue() -> JSON {
        var o: [(String, JSON)] = [
            ("frame_size", .array([.int(frameSize.0), .int(frameSize.1)])),
            ("image_points", .object(imagePoints.map { ($0.0, .array([.double($0.1.x), .double($0.1.y)])) })),
            ("homography_image_to_court", .array((0..<3).map { r in .array((0..<3).map { .double(H.m[r, $0]) }) })),
            ("reprojection_error_px", .double(reprojectionErrorPx)),
        ]
        if let lens { o.append(("lens", .object([("model", .string("radial")), ("k1", .double(lens.k1)), ("k2", .double(lens.k2))]))) }
        return .object(o)
    }
}

func num(_ v: Any) -> Double? {
    if let d = v as? Double { return d }
    if let i = v as? Int { return Double(i) }
    if let n = v as? NSNumber { return n.doubleValue }
    return nil
}

/// Image rectangle (x0, y0, x1, y1) that contains every player on this court (court.detection_roi).
public func detectionROI(_ calib: CourtCalibration, sideMargin: Double = 1.0, endMargin: Double = 2.0,
                         headRoomM: Double = 2.6) -> (Int, Int, Int, Int) {
    let (w, h) = calib.frameSize
    var corners = [Point(-sideMargin, -endMargin), Point(Court.width + sideMargin, -endMargin),
                   Point(Court.width + sideMargin, Court.length + endMargin), Point(-sideMargin, Court.length + endMargin)]
    if calib.lens != nil {  // the edges are curved in the picture: follow them
        var pts: [Point] = []
        for i in 0..<4 {
            let a = corners[i], b = corners[(i + 1) % 4]
            for t in PyMath.linspace(0, 1, 9) { pts.append(a + (b - a) * t) }
        }
        corners = pts
    }
    let img = corners.map(calib.toImage)
    let far0 = calib.toImage(Point(0, Court.length)), far1 = calib.toImage(Point(Court.width, Court.length))
    let pxPerMFar = (far1 - far0).norm / Court.width
    var x0 = img.map(\.x).min()!, y0 = img.map(\.y).min()!
    var x1 = img.map(\.x).max()!, y1 = img.map(\.y).max()!
    y0 -= headRoomM * pxPerMFar
    let pad = 0.03 * (x1 - x0)
    x0 -= pad; x1 += pad
    let ix0 = max(0, Int(x0.rounded(.down))), iy0 = max(0, Int(y0.rounded(.down)))
    let ix1 = min(w, Int(x1.rounded(.up))), iy1 = min(h, Int(y1.rounded(.up)))
    if ix1 - ix0 < 16 || iy1 - iy0 < 16 { return (0, 0, w, h) }
    return (ix0, iy0, ix1, iy1)
}
