import AnalysisKit
import UIKit

/// The movement card of each player (card.render_card) and the doubles positioning card of each
/// pair (positioning.render_pair_card), drawn with Core Graphics in the same layout and with the
/// same numbers (taken from the same movement.json / positioning.json values) as the Mac's PNGs.
enum Cards {
    static let size = CGSize(width: 1200, height: 900)  // 8 x 6 inches at 150 dpi, as matplotlib saves them

    static func render(_ r: PeopleAnalysis.Result, stem: String) -> [String: Data] {
        var out: [String: Data] = [:]
        if case let .array(players)? = r.movement["players"] {
            for (k, p) in players.enumerated() {
                let pos = k < r.smoothed.count ? r.smoothed[k].0 : []
                if let png = movementCard(p, xy: pos, inPlay: r.inPlay), let id = p["id"]?.int {
                    out["\(stem).movement.\(id).png"] = png
                }
            }
        }
        for rep in r.positioning {
            if let side = rep.json["side"]?.string, let png = pairCard(rep.json) {
                out["\(stem).positioning.\(side).png"] = png
            }
        }
        return out
    }

    // MARK: layout shared with matplotlib's figure coordinates

    /// Court panel: axes [0.02, 0.03, 0.45, 0.9] of the figure, x -1...7.1, y -1...14.4, equal aspect.
    struct CourtPanel {
        let rect: CGRect
        let scale: CGFloat
        let origin: CGPoint
        init() {
            let ax = CGRect(x: 0.02 * size.width, y: (1 - 0.03 - 0.9) * size.height, width: 0.45 * size.width, height: 0.9 * size.height)
            let wM = Court.width + 2, hM = Court.length + 2
            let s = min(ax.width / wM, ax.height / hM)
            let w = wM * s, h = hM * s
            rect = CGRect(x: ax.midX - w / 2, y: ax.midY - h / 2, width: w, height: h)
            scale = s
            origin = CGPoint(x: rect.minX, y: rect.maxY)  // court (-1, -1) at the bottom left
        }
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: origin.x + (x + 1) * scale, y: origin.y - (y + 1) * scale)
        }
    }

    static func drawCourt(_ c: CGContext, _ panel: CourtPanel) {
        c.clip(to: panel.rect)  // matplotlib clips everything drawn on the court axes to them
        c.setFillColor(UIColor(hex: "#2e7d5b").cgColor)
        c.fill(panel.rect)
        c.setStrokeColor(UIColor.white.cgColor)
        c.setLineWidth(1.0 * 150 / 72)
        for (a, b) in Court.lines().dropLast() {
            c.move(to: panel.pt(a.x, a.y)); c.addLine(to: panel.pt(b.x, b.y))
        }
        c.strokePath()
        c.setStrokeColor(UIColor(hex: "#dddddd").cgColor)
        c.setLineWidth(2.5 * 150 / 72)
        c.move(to: panel.pt(0, Court.netY)); c.addLine(to: panel.pt(Court.width, Court.netY))
        c.strokePath()
    }

    /// pcolormesh of a heatmap blurred as cv2.GaussianBlur(counts, (0, 0), 2.0), normalised to its
    /// maximum, cells below `cut` left out.
    static func drawHeatmap(_ c: CGContext, _ panel: CourtPanel, _ hm: JSON, cut: Double, color: (Double) -> UIColor) {
        guard case let .array(rows)? = hm["counts"], !rows.isEmpty,
              let xe = hm["x_edges"]?.array?.compactMap(\.double), let ye = hm["y_edges"]?.array?.compactMap(\.double) else { return }
        let counts = rows.map { ($0.array ?? []).map { $0.double ?? 0 } }
        guard counts.flatMap({ $0 }).max() ?? 0 > 0 else { return }
        let dens = gaussianBlur(counts, sigma: 2.0)
        let mx = dens.flatMap { $0 }.max() ?? 1
        for (i, row) in dens.enumerated() where i + 1 < ye.count {
            for (j, v0) in row.enumerated() where j + 1 < xe.count {
                let v = v0 / mx
                if v < cut { continue }
                let a = panel.pt(xe[j], ye[i]), b = panel.pt(xe[j + 1], ye[i + 1])
                c.setFillColor(color(v).cgColor)
                c.fill(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x) + 0.5, height: abs(b.y - a.y) + 0.5))
            }
        }
    }

    /// cv2.GaussianBlur with ksize from sigma (float input: 2 * round(4 sigma) + 1) and BORDER_REFLECT_101.
    static func gaussianBlur(_ a: [[Double]], sigma: Double) -> [[Double]] {
        let n = Int((sigma * 4 * 2 + 1).rounded()) | 1, h = n / 2
        var k = (0..<n).map { exp(-Double(($0 - h) * ($0 - h)) / (2 * sigma * sigma)) }
        let s = k.reduce(0, +); k = k.map { $0 / s }
        let R = a.count, C = a[0].count
        func refl(_ i: Int, _ n: Int) -> Int {
            if n == 1 { return 0 }
            var i = i
            while i < 0 || i >= n { i = i < 0 ? -i : 2 * n - 2 - i }
            return i
        }
        var tmp = a
        for r in 0..<R { for col in 0..<C { tmp[r][col] = (0..<n).reduce(0) { $0 + k[$1] * a[r][refl(col + $1 - h, C)] } } }
        var out = tmp
        for r in 0..<R { for col in 0..<C { out[r][col] = (0..<n).reduce(0) { $0 + k[$1] * tmp[refl(r + $1 - h, R)][col] } } }
        return out
    }

    static let ylOrRd: [UIColor] = ["#ffffcc", "#ffeda0", "#fed976", "#feb24c", "#fd8d3c", "#fc4e2a", "#e31a1c", "#bd0026", "#800026"]
        .map { UIColor(hex: $0) }

    static func colormap(_ stops: [UIColor], _ v: Double, alpha: CGFloat) -> UIColor {
        let x = max(0, min(1, v)) * Double(stops.count - 1)
        let i = min(Int(x), stops.count - 2), t = CGFloat(x - Double(i))
        var r0: CGFloat = 0, g0: CGFloat = 0, b0: CGFloat = 0, a0: CGFloat = 0
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        stops[i].getRed(&r0, green: &g0, blue: &b0, alpha: &a0)
        stops[i + 1].getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        return UIColor(red: r0 + (r1 - r0) * t, green: g0 + (g1 - g0) * t, blue: b0 + (b1 - b0) * t, alpha: alpha)
    }

    /// Text at figure coordinates (x, y from the bottom left, as fig.text), baseline at y.
    static func text(_ s: String, _ x: Double, _ y: Double, size pt: CGFloat, color: String = "#000000",
                     bold: Bool = false, right: Bool = false) {
        let font = UIFont.systemFont(ofSize: pt * 150 / 72, weight: bold ? .semibold : .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(hex: color)]
        let str = NSAttributedString(string: s, attributes: attrs)
        let w = str.size().width
        let px = x * size.width - (right ? w : 0)
        let py = (1 - y) * size.height - font.ascender
        str.draw(at: CGPoint(x: px, y: py))
    }

    static func image(_ draw: (CGContext) -> Void) -> Data? {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).pngData { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.cgContext.saveGState()
            draw(ctx.cgContext)
            ctx.cgContext.restoreGState()
        }
    }

    static func f(_ v: Double?, _ digits: Int) -> String { String(format: "%.\(digits)f", v ?? .nan) }

    // MARK: movement card (card.render_card)

    static func movementCard(_ p: JSON, xy: [Point], inPlay: [Bool]) -> Data? {
        image { c in
            let panel = CourtPanel()
            c.saveGState()
            drawCourt(c, panel)
            if let hm = p["heatmap"] {
                drawHeatmap(c, panel, hm, cut: 0.06) { colormap(ylOrRd, $0, alpha: 0.8) }
            }
            c.setStrokeColor(UIColor(hex: "#1f3b73").withAlphaComponent(0.6).cgColor)
            c.setLineWidth(0.5 * 150 / 72)
            var drawing = false
            for (i, q) in xy.enumerated() {
                let ok = i < inPlay.count && inPlay[i] && q.x.isFinite && q.y.isFinite
                if !ok { drawing = false; continue }
                if drawing { c.addLine(to: panel.pt(q.x, q.y)) } else { c.move(to: panel.pt(q.x, q.y)); drawing = true }
            }
            c.strokePath()
            c.restoreGState()
            let side = L10n.side(p["side"]?.string == "near" ? "near" : "far")
            text(L10n.name(p["name"]?.string ?? ""), 0.52, 0.9, size: 20, bold: true)
            text(String(localized: "跑动卡片 · \(side)"), 0.52, 0.85, size: 10, color: "#555555")
            var rows: [(String, String)] = [
                (String(localized: "跑动距离"), String(localized: "\(f(p["distance_m"]?.double, 0)) 米")),
                (String(localized: "最高速度"), String(localized: "\(f(p["max_speed_mps"]?.double, 1)) 米/秒")),
                (String(localized: "平均速度"), String(localized: "\(f(p["mean_speed_mps"]?.double, 1)) 米/秒")),
                (String(localized: "冲刺次数"), String(localized: "\(p["sprints"]?.int ?? 0) 次")),
                (String(localized: "回合内时间"), String(localized: "\(f(p["in_play_s"]?.double, 0)) 秒")),
            ]
            var y = 0.75
            for (k, v) in rows {
                text(k, 0.52, y, size: 11, color: "#555555")
                text(v, 0.95, y, size: 15, bold: true, right: true)
                y -= 0.075
            }
            rows = []
            let z = p["zones_pct"]
            let names = ["front": String(localized: "前场"), "mid": String(localized: "中场"), "back": String(localized: "后场"),
                         "left": String(localized: "左侧"), "right": String(localized: "右侧")]
            text(String(localized: "站位"), 0.52, y - 0.01, size: 11, color: "#555555")
            y -= 0.07
            for keys in [["front", "mid", "back"], ["left", "right"]] {
                text(keys.map { "\(names[$0]!) \(f(z?[$0]?.double, 0))%" }.joined(separator: "   "), 0.52, y, size: 12)
                y -= 0.055
            }
            text(String(localized: "只统计回合内时间；左右按球员面向球网的方向"), 0.52, 0.04, size: 8, color: "#888888")
        }
    }

    // MARK: positioning card (positioning.render_pair_card)

    static let pairColors = ["#ff9f1c", "#c77dff"]


    static func zoneRect(_ zone: String, side: Int) -> (Double, Double, Double, Double) {
        let parts = zone.split(separator: "_").map(String.init)
        let k = ["front", "mid", "back"].firstIndex(of: parts[0]) ?? 0
        let third = Court.netY / 3
        let y = side == 0 ? Court.netY - Double(k + 1) * third : Court.netY + Double(k) * third
        let x = (parts[1] == "left") == (side == 0) ? 0.0 : Court.width / 2
        return (x, y, Court.width / 2, third)
    }

    static func pairCard(_ rep: JSON) -> Data? {
        image { c in
            let panel = CourtPanel()
            c.saveGState()
            drawCourt(c, panel)
            let side = rep["side"]?.string == "near" ? 0 : 1
            var zone: String? = nil
            if case let .object(gaps)? = rep["open_court"]?["biggest_gap_zone_pct"] {
                // max(dict, key=dict.get): the first key with the largest value
                var best: (String, Double)? = nil
                for (k, v) in gaps { if let d = v.double, best == nil || d > best!.1 { best = (k, d) } }
                zone = best?.0
            }
            if let zone {
                let (x, y, w, h) = zoneRect(zone, side: side)
                let a = panel.pt(x, y), b = panel.pt(x + w, y + h)
                let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                c.setFillColor(UIColor(hex: "#9bd1ff").withAlphaComponent(0.22).cgColor)
                c.fill(r)
                c.setStrokeColor(UIColor(hex: "#d6ecff").cgColor)
                c.setLineWidth(1.4 * 150 / 72)
                c.setLineDash(phase: 0, lengths: [4 * 1.4 * 150 / 72, 3 * 1.4 * 150 / 72])
                c.stroke(r)
                c.setLineDash(phase: 0, lengths: [])
                let label = NSAttributedString(string: String(localized: "空当"), attributes: [.font: UIFont.systemFont(ofSize: 9 * 150 / 72),
                                                                          .foregroundColor: UIColor(hex: "#eaf5ff")])
                let s = label.size()
                label.draw(at: CGPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
            }
            if let pos = rep["position"], case let .array(hms)? = pos["heatmap"], case let .array(means)? = pos["mean_xy"],
               case let .array(ids)? = rep["ids"] {
                for (k, hm) in hms.enumerated() where k < 2 && k < means.count {
                    let col = UIColor(hex: pairColors[k])
                    drawHeatmap(c, panel, hm, cut: 0.08) { col.withAlphaComponent(0.9 * CGFloat($0)) }
                    let m = means[k].array?.compactMap(\.double) ?? []
                    guard m.count == 2 else { continue }
                    let p = panel.pt(m[0], m[1]), r = 13.0 * 150 / 72 / 2
                    c.setFillColor(col.cgColor)
                    c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                    c.setStrokeColor(UIColor.white.cgColor)
                    c.setLineWidth(1.2 * 150 / 72)
                    c.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                    let id = NSAttributedString(string: ids.count > k ? ids[k].serialized(indent: nil) : "",
                                                attributes: [.font: UIFont.systemFont(ofSize: 8 * 150 / 72, weight: .bold)])
                    let s = id.size()
                    id.draw(at: CGPoint(x: p.x - s.width / 2, y: p.y - s.height / 2))
                }
            }
            c.restoreGState()
            let names = (rep["names"]?.array?.compactMap(\.string) ?? []).map(L10n.name)
            text(names.joined(separator: " / "), 0.52, 0.9, size: 18, bold: true)
            text(String(localized: "双打站位报告 · \(L10n.side(side == 0 ? "near" : "far"))"), 0.52, 0.85, size: 10, color: "#555555")
            if let fm = rep["formation_pct"], let r = rep["rotations"], let sp = rep["spacing_m"], let o = rep["open_court"],
               let zone {
                let parts = zone.split(separator: "_").map(String.init)
                var cov: [Double] = []
                if case let .object(cv)? = rep["coverage_pct"] { cov = cv.compactMap { $0.1.double } }
                let swaps = (r["front_back_swaps"]?.int ?? 0) + (r["left_right_swaps"]?.int ?? 0)
                let rows: [(String, String)] = [
                    (String(localized: "前后站位"), "\(f(fm["front_back"]?.double, 0))%"),
                    (String(localized: "左右站位"), "\(f(fm["side_by_side"]?.double, 0))%"),
                    (String(localized: "轮转"), String(localized: "\(swaps) 次（\(f(r["per_minute"]?.double, 1))/分钟）")),
                    (String(localized: "搭档间距"), String(localized: "\(f(sp["mean"]?.double, 1)) 米")),
                    (String(localized: "太近 / 太远"), "\(f(sp["too_close_pct"]?.double, 0))% / \(f(sp["too_far_pct"]?.double, 0))%"),
                    (String(localized: "最大空当"), String(localized: "\(f(o["mean_gap_m"]?.double, 1)) 米")),
                    (String(localized: "空当常在"), parts.count == 2 ? L10n.zone(parts[0], parts[1]) : zone),
                    (String(localized: "各自覆盖"), "\(f(cov.first, 0))% / \(f(cov.count > 1 ? cov[1] : nil, 0))%"),
                ]
                var y = 0.76
                for (k, v) in rows {
                    text(k, 0.52, y, size: 11, color: "#555555")
                    text(v, 0.95, y, size: 14, bold: true, right: true)
                    y -= 0.07
                }
                for (n, name) in names.prefix(2).enumerated() {
                    text("●", 0.52 + 0.2 * Double(n), y - 0.01, size: 12, color: pairColors[n])
                    text(name, 0.545 + 0.2 * Double(n), y - 0.01, size: 10, color: "#333333")
                }
            }
            text(String(localized: "色块：两人回合内站的位置，圆点是平均位置"), 0.52, 0.055, size: 8, color: "#888888")
            text(String(localized: "虚线框：最大空当最常出现的区域（左右按球员面向球网）"), 0.52, 0.03, size: 8, color: "#888888")
        }
    }
}

extension UIColor {
    convenience init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        self.init(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}
