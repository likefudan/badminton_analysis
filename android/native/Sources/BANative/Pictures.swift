import AnalysisKit
import Foundation

/// Pictures the Swift side makes but cannot encode (no image codecs in the NDK at API 28): written raw as
/// `<target>.rawbgr` (magic "BGR1", width, height as little-endian UInt32, then BGR rows), turned into
/// <target> (.png / .jpg by its extension) by the app (Kotlin: Pictures.flush) right after the call.
enum RawPicture {
    static func write(_ img: ByteImage, to target: URL) throws {
        precondition(img.channels == 3)
        var d = Data("BGR1".utf8)
        for v in [UInt32(img.width), UInt32(img.height)] { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: img.data)
        try d.write(to: target.appendingPathExtension("rawbgr"), options: .atomic)
    }

    /// The raw BGR file Swift keeps for itself (court.manual.bgr): the same format without a target.
    static func read(_ url: URL) throws -> ByteImage {
        let d = try Data(contentsOf: url)
        guard d.count >= 12, d.prefix(4) == Data("BGR1".utf8) else { throw BridgeError("不是 BGR1 文件：\(url.lastPathComponent)") }
        let w = Int(d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
        let h = Int(d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)) })
        guard d.count == 12 + w * h * 3 else { throw BridgeError("BGR1 文件大小不对") }
        return ByteImage(width: w, height: h, channels: 3, data: [UInt8](d.dropFirst(12)))
    }

    static func save(_ img: ByteImage, to url: URL) throws {
        var d = Data("BGR1".utf8)
        for v in [UInt32(img.width), UInt32(img.height)] { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: img.data)
        try d.write(to: url, options: .atomic)
    }

    /// A line `width` pixels thick in colour (b, g, r), drawn into a BGR picture.
    static func line(_ img: inout ByteImage, _ p: Point, _ q: Point, width: Double, bgr: (UInt8, UInt8, UInt8)) {
        let n = Int(max(abs(q.x - p.x), abs(q.y - p.y)).rounded(.up)) + 1
        let r = max(0.5, width / 2), ri = Int(r.rounded(.up))
        for s in 0...n {
            let t = Double(s) / Double(n)
            let cx = p.x + (q.x - p.x) * t, cy = p.y + (q.y - p.y) * t
            for dy in -ri...ri {
                for dx in -ri...ri where Double(dx * dx + dy * dy) <= r * r {
                    let x = Int(cx.rounded()) + dx, y = Int(cy.rounded()) + dy
                    guard x >= 0, y >= 0, x < img.width, y < img.height else { continue }
                    let o = (y * img.width + x) * 3
                    img.data[o] = bgr.0; img.data[o + 1] = bgr.1; img.data[o + 2] = bgr.2
                }
            }
        }
    }
}
