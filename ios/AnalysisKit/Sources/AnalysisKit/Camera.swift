// Full camera (intrinsics + pose) from the court homography (camera.py).
import Foundation

public typealias Vec3 = SIMD3<Double>

extension SIMD3 where Scalar == Double {
    @inlinable public var norm: Double { (x * x + y * y + z * z).squareRoot() }
    @inlinable func dot(_ o: Vec3) -> Double { x * o.x + y * o.y + z * o.z }
    @inlinable func cross(_ o: Vec3) -> Vec3 { Vec3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x) }
}

/// 3x3 matrix as three rows.
public struct Mat3: Equatable {
    public var r0: Vec3, r1: Vec3, r2: Vec3
    public init(_ r0: Vec3, _ r1: Vec3, _ r2: Vec3) { self.r0 = r0; self.r1 = r1; self.r2 = r2 }
    public init(columns c0: Vec3, _ c1: Vec3, _ c2: Vec3) {
        r0 = Vec3(c0.x, c1.x, c2.x); r1 = Vec3(c0.y, c1.y, c2.y); r2 = Vec3(c0.z, c1.z, c2.z)
    }
    init(_ m: Matrix) { r0 = Vec3(m[0, 0], m[0, 1], m[0, 2]); r1 = Vec3(m[1, 0], m[1, 1], m[1, 2]); r2 = Vec3(m[2, 0], m[2, 1], m[2, 2]) }
    var matrix: Matrix { Matrix([[r0.x, r0.y, r0.z], [r1.x, r1.y, r1.z], [r2.x, r2.y, r2.z]]) }
    @inlinable public static func * (m: Mat3, v: Vec3) -> Vec3 { Vec3(m.r0.dot(v), m.r1.dot(v), m.r2.dot(v)) }
    public var transposed: Mat3 { Mat3(columns: r0, r1, r2) }
    public func col(_ j: Int) -> Vec3 { Vec3(r0[j], r1[j], r2[j]) }
    public static func * (a: Mat3, b: Mat3) -> Mat3 { Mat3(columns: a * b.col(0), a * b.col(1), a * b.col(2)) }
}

public struct Camera {
    public let f: Double, cx: Double, cy: Double  // K = [[f, 0, cx], [0, f, cy], [0, 0, 1]]
    public let R: Mat3  // world -> camera
    public let t: Vec3
    public let size: (Int, Int)
    public let lens: Lens?

    /// Camera position in court coordinates (metres; z up).
    public var center: Vec3 { -(R.transposed * t) }
    public var focalPx: Double { f }

    public func cameraCoords(_ p: Vec3) -> Vec3 { R * p + t }

    /// Image point of a 3D point, without the lens (straightened picture).
    @inlinable public func projectFlat(_ p: Vec3) -> Point {
        let c = R * p + t
        return Point((f * c.x + cx * c.z) / c.z, (f * c.y + cy * c.z) / c.z)
    }

    public func project(_ p: Vec3) -> Point {
        let uv = projectFlat(p)
        return lens.map { $0.distort(uv, size) } ?? uv
    }

    public func depth(_ p: Vec3) -> Double { R.r2.dot(p) + t.z }

    /// K^-1 (u, v, 1)
    public func kInv(_ uv: Point) -> Vec3 { Vec3((uv.x - cx) / f, (uv.y - cy) / f, 1) }

    /// camera_from_calibration: square pixels, no skew, principal point at the centre.
    public static func from(_ calib: CourtCalibration) throws -> Camera {
        let (wi, hi) = calib.frameSize
        let w = Double(wi), h = Double(hi)
        let cx = w / 2, cy = h / 2
        let Hc = calib.Hinv.m  // court (x, y, 1) -> straightened image
        let T = Matrix([[1, 0, -cx], [0, 1, -cy], [0, 0, 1]])
        var G = T * Hc
        var n2 = 0.0
        for r in 0..<3 { for c in 0..<2 { n2 += G[r, c] * G[r, c] } }
        G = (1 / n2.squareRoot()) * G
        let h1 = Vec3(G[0, 0], G[1, 0], G[2, 0]), h2 = Vec3(G[0, 1], G[1, 1], G[2, 1])
        let a0 = h1.x * h2.x + h1.y * h2.y, b0 = h1.z * h2.z
        let a1 = h1.x * h1.x + h1.y * h1.y - h2.x * h2.x - h2.y * h2.y, b1 = h1.z * h1.z - h2.z * h2.z
        let w_ = -(a0 * b0 + a1 * b1) / (a0 * a0 + a1 * a1)
        guard w_.isFinite, w_ > 0 else { throw CalibrationError(description: "无法从球场标定推出焦距（画面可能几乎正对地面）") }
        let f = 1 / w_.squareRoot()
        let Kinv = Matrix([[1 / f, 0, -cx / f], [0, 1 / f, -cy / f], [0, 0, 1]])
        let M = Kinv * Hc
        let m0 = Vec3(M[0, 0], M[1, 0], M[2, 0]), m1 = Vec3(M[0, 1], M[1, 1], M[2, 1]), m2 = Vec3(M[0, 2], M[1, 2], M[2, 2])
        let lam = (m0.norm + m1.norm) / 2
        var r1 = m0 / lam, r2 = m1 / lam, t = m2 / lam
        if t.z < 0 { r1 = -r1; r2 = -r2; t = -t }
        let r3 = r1.cross(r2)
        // nearest rotation (U V^T of the SVD) = A (A^T A)^-1/2
        let A = Mat3(columns: r1, r2, r3)
        let (vals, V) = (A.transposed * A).matrix.symmetricEigen()
        var S = Matrix(3, 3)
        for i in 0..<3 { for j in 0..<3 {
            var s = 0.0
            for k in 0..<3 { s += V[i, k] * V[j, k] / vals[k].squareRoot() }
            S[i, j] = s
        } }
        var R = A * Mat3(S)
        var cam = Camera(f: f, cx: cx, cy: cy, R: R, t: t, size: calib.frameSize, lens: calib.lens)
        if cam.center.z < 0 {
            R = Mat3(Vec3(R.r0.x, R.r0.y, -R.r0.z), Vec3(R.r1.x, R.r1.y, -R.r1.z), Vec3(R.r2.x, R.r2.y, -R.r2.z))
            cam = Camera(f: f, cx: cx, cy: cy, R: R, t: t, size: calib.frameSize, lens: calib.lens)
        }
        return cam
    }
}

/// Least-squares polynomial fit, highest power first (np.polyfit), and its value (np.polyval).
enum Poly {
    static func fit(_ x: [Double], _ y: [Double], _ deg: Int) -> [Double] {
        let n = deg + 1
        // columns scaled to unit norm like numpy, then normal equations (n <= 3)
        var cols = [[Double]](repeating: [], count: n)
        for j in 0..<n { cols[j] = x.map { pow($0, Double(deg - j)) } }
        let scale = cols.map { c -> Double in let s = c.reduce(0) { $0 + $1 * $1 }.squareRoot(); return s > 0 ? s : 1 }
        for j in 0..<n { cols[j] = cols[j].map { $0 / scale[j] } }
        // QR by modified Gram-Schmidt for a well-conditioned solve
        var Q = cols, Rm = Matrix(n, n)
        for j in 0..<n {
            for k in 0..<j {
                var d = 0.0
                for i in x.indices { d += Q[k][i] * Q[j][i] }
                Rm[k, j] = d
                for i in x.indices { Q[j][i] -= d * Q[k][i] }
            }
            let nn = Q[j].reduce(0) { $0 + $1 * $1 }.squareRoot()
            Rm[j, j] = nn
            if nn > 0 { for i in x.indices { Q[j][i] /= nn } }
        }
        var qty = [Double](repeating: 0, count: n)
        for j in 0..<n { for i in x.indices { qty[j] += Q[j][i] * y[i] } }
        var c = [Double](repeating: 0, count: n)
        for j in stride(from: n - 1, through: 0, by: -1) {
            var s = qty[j]
            for k in j + 1..<n { s -= Rm[j, k] * c[k] }
            c[j] = Rm[j, j] != 0 ? s / Rm[j, j] : 0
        }
        return zip(c, scale).map { $0 / $1 }
    }

    static func val(_ c: [Double], _ x: Double) -> Double { c.reduce(0) { $0 * x + $1 } }
}
