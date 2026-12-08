// Helpers to read the golden files written by scripts/export_golden.py and compare results.
import Foundation
import XCTest
@testable import AnalysisKit

enum Golden {
    static func load(_ name: String) throws -> JSON {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
            throw CalibrationError(description: "fixture \(name) missing")
        }
        return try JSON.parse(String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }

    static func loadFile(_ url: URL) throws -> JSON {
        try JSON.parse(String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }
}

extension JSON {
    var d: Double { double ?? .nan }  // null -> NaN
    var ds: [Double] { (array ?? []).map(\.d) }
    var fs: [Float] { (array ?? []).map { Float($0.d) } }
    var ints: [Int] { (array ?? []).map { $0.int ?? Int($0.d) } }
    var bools: [Bool] { (array ?? []).map { $0.bool ?? false } }
    var point: Point { let a = ds; return Point(a[0], a[1]) }
    var points: [Point] { (array ?? []).map(\.point) }
    var box: Box { let a = ds; return Box(a[0], a[1], a[2], a[3]) }
    subscript(i: Int) -> JSON { array![i] }
}

/// Collects differences between two JSON trees; numbers within `tol` (absolute) are equal.
struct Diff {
    var problems: [String] = []
    let tol: Double

    mutating func compare(_ a: JSON, _ b: JSON, _ path: String = "$") {
        switch (a, b) {
        case (.object(let x), .object(let y)):
            let kx = x.map(\.0), ky = y.map(\.0)
            if Set(kx) != Set(ky) { problems.append("\(path): keys \(kx) vs \(ky)"); return }
            for (k, v) in x { compare(v, y.first { $0.0 == k }!.1, "\(path).\(k)") }
        case (.array(let x), .array(let y)):
            if x.count != y.count { problems.append("\(path): length \(x.count) vs \(y.count)"); return }
            for (i, (u, v)) in zip(x, y).enumerated() { compare(u, v, "\(path)[\(i)]") }
        default:
            if let u = a.double, let v = b.double, !(a.string != nil || b.string != nil) {
                if case .bool = a { if a != b { problems.append("\(path): \(a) vs \(b)") }; return }
                if u.isNaN && v.isNaN { return }
                if !(abs(u - v) <= tol) { problems.append("\(path): \(u) vs \(v)") }
            } else if a != b {
                problems.append("\(path): \(a.serialized(indent: nil)) vs \(b.serialized(indent: nil))")
            }
        }
    }

    func check(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssert(problems.isEmpty, "\(what): \(problems.count) differences, first: \(problems.prefix(8).joined(separator: "; "))",
                  file: file, line: line)
    }
}

func assertClose(_ a: [Double], _ b: [Double], _ tol: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, "\(what): length", file: file, line: line)
    var bad: [String] = []
    for (i, (x, y)) in zip(a, b).enumerated() where !(x.isNaN && y.isNaN) && !(abs(x - y) <= tol) { bad.append("[\(i)] \(x) vs \(y)") }
    XCTAssert(bad.isEmpty, "\(what): \(bad.count) off by more than \(tol): \(bad.prefix(6))", file: file, line: line)
}

func assertClose(_ a: [Point], _ b: [Point], _ tol: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    assertClose(a.flatMap { [$0.x, $0.y] }, b.flatMap { [$0.x, $0.y] }, tol, what, file: file, line: line)
}

/// The pseudo-random bytes export_golden.lcg_bytes makes.
func lcgBytes(_ n: Int, seed: Int) -> [UInt8] {
    var x = UInt64(seed), out = [UInt8](repeating: 0, count: n)
    for i in 0..<n {
        x = (1103515245 &* x &+ 12345) % (1 << 31)
        out[i] = UInt8((x >> 16) & 255)
    }
    return out
}

func calibration(from j: JSON) throws -> CourtCalibration {
    let pts = j["image_points"]!.array!.map { ($0[0].string!, $0[1].point) }
    let size = j["frame_size"]!.ints
    var lens: Lens? = nil
    if let l = j["lens"]?.ds, l.count == 2 { lens = Lens(k1: l[0], k2: l[1]) }
    return try CourtCalibration(imagePoints: pts, frameSize: (size[0], size[1]), lens: lens)
}

/// |a - b| <= tol * max(1, |b|)
func assertRelClose(_ a: [Point], _ b: [Point], _ tol: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    let x = a.flatMap { [$0.x, $0.y] }, y = b.flatMap { [$0.x, $0.y] }
    var bad: [String] = []
    for (i, (u, v)) in zip(x, y).enumerated() where !(u.isNaN && v.isNaN) && !(abs(u - v) <= tol * max(1, abs(v))) { bad.append("[\(i)] \(u) vs \(v)") }
    XCTAssert(bad.isEmpty && x.count == y.count, "\(what): \(bad.count) off: \(bad.prefix(6))", file: file, line: line)
}
