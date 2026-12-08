// Small numeric helpers that reproduce what numpy / Python do, so that the
// numbers in the result files come out the same as on the Mac.
import Foundation

public typealias Point = SIMD2<Double>
public typealias Box = SIMD4<Double>  // x0, y0, x1, y1

extension SIMD2 where Scalar == Double {
    @inlinable public var norm: Double { (x * x + y * y).squareRoot() }
    @inlinable public var isFinite: Bool { x.isFinite && y.isFinite }
    public static let nan = Point(.nan, .nan)
}

enum PyMath {
    /// Python's round(x, n) on a float: the exact binary value correctly rounded to n
    /// decimals (printf does the same), ties to even.
    static func round(_ x: Double, _ n: Int) -> Double {
        guard x.isFinite else { return x }
        let s = String(format: "%.\(n)f", x)
        let v = Double(s) ?? x
        return v == 0 ? 0 : v  // Python: round(-0.001, 2) == -0.0, which json prints as -0.0; keep 0 sign-free
    }

    /// numpy's np.round(x, n): multiply, round half to even, divide.
    static func npRound(_ x: Double, _ n: Int) -> Double {
        let f = pow(10.0, Double(n))
        return (x * f).rounded(.toNearestOrEven) / f
    }

    /// np.arange(start, stop, step) for floats.
    static func arange(_ start: Double, _ stop: Double, _ step: Double) -> [Double] {
        let n = max(0, Int(((stop - start) / step).rounded(.up)))
        return (0..<n).map { start + Double($0) * step }
    }

    /// np.linspace(start, stop, num).
    static func linspace(_ start: Double, _ stop: Double, _ num: Int) -> [Double] {
        guard num > 1 else { return num == 1 ? [start] : [] }
        let step = (stop - start) / Double(num - 1)
        var out = (0..<num).map { Double($0) * step + start }
        out[num - 1] = stop
        return out
    }

    /// np.percentile(values, q) with linear interpolation (numpy's default).
    static func percentile(_ values: [Double], _ q: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let v = values.sorted()
        let pos = q / 100 * Double(v.count - 1)
        let lo = Int(pos.rounded(.down)), hi = min(lo + 1, v.count - 1)
        let frac = pos - Double(lo)
        // numpy's _lerp: a + (b - a) * t, switching to b - (b - a) * (1 - t) for t >= 0.5
        let a = v[lo], b = v[hi], d = b - a
        return frac >= 0.5 ? b - d * (1 - frac) : a + d * frac
    }

    /// np.nanpercentile: NaN values are ignored.
    static func nanPercentile(_ values: ArraySlice<Double>, _ q: Double) -> Double {
        percentile(values.filter { !$0.isNaN }, q)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        let v = values.sorted()
        let n = v.count
        return n % 2 == 1 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2
    }

    static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? .nan : pairwiseSum(values[...]) / Double(values.count)
    }

    /// numpy sums float arrays pairwise (blocks of 8, unrolled); for the lengths used
    /// here a plain sum agrees to ~1e-15 relative, which the 2-decimal rounding hides.
    static func pairwiseSum(_ v: ArraySlice<Double>) -> Double { v.reduce(0, +) }

    /// np.median(np.diff(t)).
    static func medianStep(_ t: [Double]) -> Double {
        guard t.count > 1 else { return 1.0 }
        return median(zip(t.dropFirst(), t).map { $0 - $1 })
    }

    /// [start, stop) of every run of true values (movement._runs).
    static func runs(_ mask: [Bool]) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        var start: Int? = nil
        for (i, m) in mask.enumerated() {
            if m, start == nil { start = i }
            if !m, let s = start { out.append((s, i)); start = nil }
        }
        if let s = start { out.append((s, mask.count)) }
        return out
    }

    /// np.searchsorted(sorted, x, side) on a sorted array.
    static func searchSorted(_ a: [Double], _ x: Double, right: Bool) -> Int {
        var lo = 0, hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if right ? (a[mid] <= x) : (a[mid] < x) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// np.histogram2d(x, y, bins=[xe, ye]) -> counts[ix][iy]. Values on the last edge go into
    /// the last bin; values outside (or NaN) are dropped, as numpy does.
    static func histogram2d(_ pts: [Point], _ xe: [Double], _ ye: [Double]) -> [[Int]] {
        var h = Array(repeating: Array(repeating: 0, count: max(0, ye.count - 1)), count: max(0, xe.count - 1))
        func bin(_ v: Double, _ e: [Double]) -> Int? {
            guard v.isFinite, let first = e.first, let last = e.last, v >= first, v <= last else { return nil }
            if v == last { return e.count - 2 }
            return searchSorted(e, v, right: true) - 1
        }
        for p in pts {
            if let i = bin(p.x, xe), let j = bin(p.y, ye) { h[i][j] += 1 }
        }
        return h
    }
}

/// Dense row-major matrix for the few small linear-algebra steps (homography, Kalman).
public struct Matrix: Equatable {
    public var rows: Int, cols: Int
    public var a: [Double]

    public init(_ rows: Int, _ cols: Int, _ fill: Double = 0) {
        self.rows = rows; self.cols = cols; a = Array(repeating: fill, count: rows * cols)
    }
    public init(_ values: [[Double]]) {
        rows = values.count; cols = values.first?.count ?? 0; a = values.flatMap { $0 }
    }
    public static func identity(_ n: Int) -> Matrix {
        var m = Matrix(n, n); for i in 0..<n { m[i, i] = 1 }; return m
    }
    public static func diagonal(_ d: [Double]) -> Matrix {
        var m = Matrix(d.count, d.count); for (i, v) in d.enumerated() { m[i, i] = v }; return m
    }
    @inlinable public subscript(_ r: Int, _ c: Int) -> Double {
        get { a[r * cols + c] }
        set { a[r * cols + c] = newValue }
    }
    public var transposed: Matrix {
        var m = Matrix(cols, rows)
        for r in 0..<rows { for c in 0..<cols { m[c, r] = self[r, c] } }
        return m
    }
    public static func * (l: Matrix, r: Matrix) -> Matrix {
        precondition(l.cols == r.rows)
        var m = Matrix(l.rows, r.cols)
        for i in 0..<l.rows { for k in 0..<l.cols {
            let v = l[i, k]; if v == 0 { continue }
            for j in 0..<r.cols { m[i, j] += v * r[k, j] }
        } }
        return m
    }
    public static func * (l: Matrix, v: [Double]) -> [Double] {
        precondition(l.cols == v.count)
        return (0..<l.rows).map { i in (0..<l.cols).reduce(0.0) { $0 + l[i, $1] * v[$1] } }
    }
    public static func + (l: Matrix, r: Matrix) -> Matrix { var m = l; for i in m.a.indices { m.a[i] += r.a[i] }; return m }
    public static func - (l: Matrix, r: Matrix) -> Matrix { var m = l; for i in m.a.indices { m.a[i] -= r.a[i] }; return m }
    public static func * (s: Double, r: Matrix) -> Matrix { var m = r; for i in m.a.indices { m.a[i] *= s }; return m }

    public func block(_ r0: Int, _ c0: Int, _ nr: Int, _ nc: Int) -> Matrix {
        var m = Matrix(nr, nc)
        for r in 0..<nr { for c in 0..<nc { m[r, c] = self[r0 + r, c0 + c] } }
        return m
    }

    /// Inverse by Gauss-Jordan elimination with partial pivoting; nil when singular.
    public var inverse: Matrix? {
        precondition(rows == cols)
        let n = rows
        var m = self, inv = Matrix.identity(n)
        for c in 0..<n {
            var p = c
            for r in c + 1..<n where abs(m[r, c]) > abs(m[p, c]) { p = r }
            if m[p, c] == 0 || !m[p, c].isFinite { return nil }
            if p != c {
                for k in 0..<n { m.a.swapAt(c * n + k, p * n + k); inv.a.swapAt(c * n + k, p * n + k) }
            }
            let d = m[c, c]
            for k in 0..<n { m[c, k] /= d; inv[c, k] /= d }
            for r in 0..<n where r != c {
                let f = m[r, c]; if f == 0 { continue }
                for k in 0..<n { m[r, k] -= f * m[c, k]; inv[r, k] -= f * inv[c, k] }
            }
        }
        return inv
    }

    /// Solve A x = b (square A); nil when singular.
    public func solve(_ b: [Double]) -> [Double]? {
        guard let inv = inverse else { return nil }
        return inv * b
    }

    /// Eigen decomposition of a symmetric matrix (cyclic Jacobi). Eigenvalues ascending,
    /// eigenvectors as the columns of the returned matrix in the same order.
    public func symmetricEigen() -> (values: [Double], vectors: Matrix) {
        precondition(rows == cols)
        let n = rows
        var A = self, V = Matrix.identity(n)
        for _ in 0..<100 {
            var off = 0.0
            for p in 0..<n { for q in p + 1..<n { off += A[p, q] * A[p, q] } }
            if off < 1e-30 { break }
            for p in 0..<n { for q in p + 1..<n {
                let apq = A[p, q]
                if abs(apq) < 1e-300 { continue }
                let theta = (A[q, q] - A[p, p]) / (2 * apq)
                let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                let c = 1 / (t * t + 1).squareRoot(), s = t * c
                for k in 0..<n {
                    let akp = A[k, p], akq = A[k, q]
                    A[k, p] = c * akp - s * akq; A[k, q] = s * akp + c * akq
                }
                for k in 0..<n {
                    let apk = A[p, k], aqk = A[q, k]
                    A[p, k] = c * apk - s * aqk; A[q, k] = s * apk + c * aqk
                }
                for k in 0..<n {
                    let vkp = V[k, p], vkq = V[k, q]
                    V[k, p] = c * vkp - s * vkq; V[k, q] = s * vkp + c * vkq
                }
            } }
        }
        let order = (0..<n).sorted { A[$0, $0] < A[$1, $1] }
        var vecs = Matrix(n, n)
        for (j, k) in order.enumerated() { for i in 0..<n { vecs[i, j] = V[i, k] } }
        return (order.map { A[$0, $0] }, vecs)
    }
}
