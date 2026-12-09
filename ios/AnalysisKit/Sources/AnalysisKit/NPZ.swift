// numpy's .npz (np.savez without compression: a zip of .npy files), for data the Mac reads with
// np.load: the skeleton of a recording analysed on the phone (<stem>.skeleton.npz, as pipeline.py
// writes it), so the stroke labels made on the website can be trained on without the video.
import Foundation

public struct NPZ {
    public enum Kind { case f8, i8, b1 }
    struct Array { var name: String; var kind: Kind; var shape: [Int]; var bytes: Data }
    private var arrays: [Array] = []

    public init() {}

    public mutating func add(_ name: String, _ values: [Double], shape: [Int]) {
        var d = Data(capacity: values.count * 8)
        for v in values { var x = v.bitPattern.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        arrays.append(Array(name: name, kind: .f8, shape: shape, bytes: d))
    }
    public mutating func add(_ name: String, _ values: [Int], shape: [Int]) {
        var d = Data(capacity: values.count * 8)
        for v in values { var x = Int64(v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        arrays.append(Array(name: name, kind: .i8, shape: shape, bytes: d))
    }
    public mutating func add(_ name: String, _ values: [Bool], shape: [Int]) {
        arrays.append(Array(name: name, kind: .b1, shape: shape, bytes: Data(values.map { $0 ? 1 : 0 })))
    }

    /// One .npy file (format 1.0).
    static func npy(_ a: Array) -> Data {
        let descr = a.kind == .f8 ? "<f8" : a.kind == .i8 ? "<i8" : "|b1"
        let shape = a.shape.isEmpty ? "()" : a.shape.count == 1 ? "(\(a.shape[0]),)" : "(" + a.shape.map(String.init).joined(separator: ", ") + ")"
        var header = "{'descr': '\(descr)', 'fortran_order': False, 'shape': \(shape), }"
        let total = 10 + header.utf8.count + 1
        header += String(repeating: " ", count: (64 - total % 64) % 64) + "\n"
        var d = Data([0x93]) + Data("NUMPY".utf8) + Data([1, 0])
        let n = UInt16(header.utf8.count)
        d.append(contentsOf: [UInt8(n & 0xff), UInt8(n >> 8)])
        d.append(Data(header.utf8))
        d.append(a.bytes)
        return d
    }

    /// The zip (stored, no compression).
    public func data() -> Data {
        var out = Data(), central = Data()
        func u16(_ v: Int, _ d: inout Data) { d.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)]) }
        func u32(_ v: UInt32, _ d: inout Data) { for k in 0..<4 { d.append(UInt8((v >> (8 * UInt32(k))) & 0xff)) } }
        for a in arrays {
            let body = Self.npy(a), name = Data("\(a.name).npy".utf8), crc = CRC32.of(body), offset = UInt32(out.count)
            var local = Data()
            u32(0x0403_4b50, &local); u16(20, &local); u16(0, &local); u16(0, &local); u16(0, &local); u16(0x21, &local)
            u32(crc, &local); u32(UInt32(body.count), &local); u32(UInt32(body.count), &local)
            u16(name.count, &local); u16(0, &local)
            out.append(local); out.append(name); out.append(body)
            u32(0x0201_4b50, &central); u16(20, &central); u16(20, &central); u16(0, &central); u16(0, &central)
            u16(0, &central); u16(0x21, &central)
            u32(crc, &central); u32(UInt32(body.count), &central); u32(UInt32(body.count), &central)
            u16(name.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
            u32(0, &central); u32(offset, &central)
            central.append(name)
        }
        let start = UInt32(out.count)
        out.append(central)
        u32(0x0605_4b50, &out); u16(0, &out); u16(0, &out); u16(arrays.count, &out); u16(arrays.count, &out)
        u32(UInt32(central.count), &out); u32(start, &out); u16(0, &out)
        return out
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
    static func of(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d { c = table[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

extension SkeletonData {
    /// <stem>.skeleton.npz as pipeline.run_skeleton writes it (fps, frame_size, frame, valid, bbox,
    /// keypoints, scores, court_xy, side, time_s).
    public func npz() -> Data {
        let F = count, P = slots
        var z = NPZ()
        z.add("fps", [fps], shape: [])
        z.add("frame_size", [frameSize.0, frameSize.1], shape: [2])
        z.add("frame", frame, shape: [F])
        z.add("valid", valid.flatMap { $0 }, shape: [F, P])
        z.add("bbox", bbox.flatMap { $0.flatMap { [$0[0], $0[1], $0[2], $0[3]] } }, shape: [F, P, 4])
        z.add("keypoints", keypoints.flatMap { $0.flatMap { $0.flatMap { [$0.x, $0.y] } } }, shape: [F, P, 17, 2])
        z.add("scores", scores.flatMap { $0.flatMap { $0 } }, shape: [F, P, 17])
        z.add("court_xy", courtXY.flatMap { $0.flatMap { [$0.x, $0.y] } }, shape: [F, P, 2])
        z.add("side", side.flatMap { $0 }, shape: [F, P])
        z.add("time_s", timeS, shape: [F])
        return z.data()
    }
}
