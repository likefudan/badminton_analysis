// Port of src/badminton/region.py: parts of the frame to look at only ("keep") or to ignore
// ("drop"), drawn on the web page; polygons in normalised coordinates (0..1).
import Foundation

public struct Region {
    public static let maxPolygons = 12
    public static let maxPoints = 64
    public var keep: [[Point]]
    public var drop: [[Point]]

    static func clean(_ raw: JSON) -> [Point]? {
        guard let a = raw.array else { return nil }
        var pts: [Point] = []
        for p in a {
            guard let xy = p.array, xy.count == 2, let x = xy[0].double, let y = xy[1].double else { return nil }
            pts.append(Point(x, y))
        }
        if pts.count < 3 || pts.count > maxPoints || !pts.allSatisfy(\.isFinite) { return nil }
        return pts.map { Point(min(max($0.x, 0), 1), min(max($0.y, 0), 1)) }
    }

    /// {"keep": [[[x, y], ...], ...], "drop": [...]}; nil when nothing usable is in it.
    public static func from(_ raw: JSON) -> Region? {
        guard case .object = raw else { return nil }
        let keep = (raw["keep"]?.array ?? []).prefix(maxPolygons).compactMap(clean)
        let drop = (raw["drop"]?.array ?? []).prefix(maxPolygons).compactMap(clean)
        return keep.isEmpty && drop.isEmpty ? nil : Region(keep: Array(keep), drop: Array(drop))
    }

    /// Even-odd ray casting.
    static func inside(_ poly: [Point], _ x: Double, _ y: Double) -> Bool {
        var out = false
        let n = poly.count
        for i in 0..<n {
            let a = poly[i], b = poly[(i + 1) % n]
            if a.y == b.y { continue }
            let crosses = (a.y > y) != (b.y > y)
            let xs = a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y)
            if crosses && x < xs { out.toggle() }
        }
        return out
    }

    public func contains(_ u: Double, _ v: Double) -> Bool {
        if !keep.isEmpty && !keep.contains(where: { Region.inside($0, u, v) }) { return false }
        return !drop.contains { Region.inside($0, u, v) }
    }

    public func containsPx(_ x: Double, _ y: Double, size: (Int, Int)) -> Bool {
        contains(x / Double(size.0), y / Double(size.1))
    }

    /// Keep a person box whose bottom centre (the feet) is in the region.
    public func boxFilter(size: (Int, Int)) -> BoxFilter {
        { boxes in boxes.map { containsPx(($0[0] + $0[2]) / 2, $0[3], size: size) } }
    }
}

/// boxes -> keep mask (PoseEstimator's box_filter).
public typealias BoxFilter = ([Box]) -> [Bool]

/// A filter that keeps a box only when every given filter keeps it (region.combine_filters).
public func combineFilters(_ filters: BoxFilter?...) -> BoxFilter? {
    let fs = filters.compactMap { $0 }
    if fs.isEmpty { return nil }
    if fs.count == 1 { return fs[0] }
    return { boxes in
        var out = Array(repeating: true, count: boxes.count)
        for f in fs { for (i, k) in f(boxes).enumerated() where !k { out[i] = false } }
        return out
    }
}
