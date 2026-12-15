import SwiftUI

/// 跑位页的半场图：一张图，几个可以各自开关的图层。
/// 画的是自己这半场的俯视图，球网在上面；右边是前场、中场、后场各占多少，下面是左、中、右各占多少。
/// 这些占比算的是什么跟着图层走（`Basis`），角上写明：开着活动范围或九宫格时是回合内的时间；只开击球点时是
/// 多少拍在那里打的；只开回位点时是对手多少次击球时站在那里；击球点和回位点一起开（没有时间图层）或者全关时不写。
///
/// * 活动范围：深色是一半时间所在的那一块，浅色是九成时间的范围（movement.json 的热区，画成边缘清楚的形状）；
/// * 击球点：自己每一拍击球时站的位置，点一下视频跳到那一拍；
/// * 回位点：对手击球时自己站的位置，大圆环是平均；
/// * 九宫格：前中后 × 左中右，每格占多少时间。
///
/// 击球点、回位点和九宫格的数来自 spots.json（AnalysisKit 的 Spots）；旧结果没有这个文件时九宫格按热区估。
struct CourtMap: View {
    enum Layer: String, CaseIterable, Identifiable {
        case range, hits, ready, grid
        var id: String { rawValue }
        var title: String {
            switch self {
            case .range: return String(localized: "活动范围")
            case .hits: return String(localized: "court.layer.hits", defaultValue: "击球点")  // short key: English "Hits", not "Contact point"
            case .ready: return String(localized: "court.layer.ready", defaultValue: "回位点")
            case .grid: return String(localized: "九宫格")
            }
        }
    }

    let side: String
    let color: Color
    let heat: JSONValue
    /// spots.json 里这个人的那一份；没有就是 .null
    let spots: JSONValue
    let layers: Set<Layer>
    /// 点了一个击球点：那一拍的时间（秒）
    var onHit: ((Double) -> Void)? = nil

    // 尺寸都按「米」算：半场 6.1 × 6.7，四周留边，右边和下面再留出写数字的地方
    static let gutterRightM = 1.78, gutterBottomM = 0.78
    static var widthM: Double { HalfCourt.width + 2 * HalfCourt.marginX + gutterRightM }
    static var heightM: Double { HalfCourt.depth + HalfCourt.marginTop + HalfCourt.marginBottom + gutterBottomM }
    static var aspect: CGFloat { CGFloat(widthM / heightM) }

    /// 热区的每个小格子：球员视角的位置（米，sx 从左到右，d 离球网多远）和次数。
    struct Cell { let sx0, d0, sx1, d1: Double; let n: Double }

    static func cells(_ h: JSONValue, side: String) -> [Cell] {
        let xs = h["x_edges"].array.compactMap(\.double), ys = h["y_edges"].array.compactMap(\.double)
        var out = [Cell]()
        for (i, r) in h["counts"].array.enumerated() where i + 1 < ys.count {
            for (j, c) in r.array.enumerated() where j + 1 < xs.count {
                guard let n = c.double, n > 0 else { continue }
                let a = local(xs[j], ys[i], side), b = local(xs[j + 1], ys[i + 1], side)
                out.append(Cell(sx0: min(a.0, b.0), d0: min(a.1, b.1), sx1: max(a.0, b.0), d1: max(a.1, b.1), n: n))
            }
        }
        return out
    }

    /// 球场坐标（米，全场 6.1 × 13.4，近端是 y 小的一半）→ 球员视角：从左到右、离球网多远。
    static func local(_ x: Double, _ y: Double, _ side: String) -> (Double, Double) {
        side == "far" ? (HalfCourt.width - x, y - HalfCourt.depth) : (x, HalfCourt.depth - y)
    }

    /// 九宫格（行：前中后，列：左中右）各占多少时间。有 spots.json 用里面按每一帧算的；没有就按热区小格子的中心估。
    static func grid(_ spots: JSONValue, heat: JSONValue, side: String) -> [[Double]] {
        let g = spots["grid"].array.map { $0.array.compactMap(\.double) }
        if g.count == 3, g.allSatisfy({ $0.count == 3 }) { return g }
        var z = Array(repeating: [0.0, 0.0, 0.0], count: 3)
        var total = 0.0
        for c in cells(heat, side: side) {
            let k = min(max(Int((c.d0 + c.d1) / 2 / (HalfCourt.depth / 3)), 0), 2)
            let j = min(max(Int((c.sx0 + c.sx1) / 2 / (HalfCourt.width / 3)), 0), 2)
            z[k][j] += c.n
            total += c.n
        }
        return z.map { $0.map { total > 0 ? 100 * $0 / total : 0 } }
    }

    /// 次数最多的那些格子，加起来刚好占到 share 的时间。
    static func top(_ cells: [Cell], share: Double) -> [Cell] {
        let sorted = cells.sorted { $0.n > $1.n }
        let total = sorted.reduce(0) { $0 + $1.n }
        var acc = 0.0, out = [Cell]()
        for c in sorted { if acc >= share * total { break }; out.append(c); acc += c.n }
        return out
    }

    /// 旁边的占比算的是什么。
    enum Basis {
        case time, hits, ready
        var label: String {
            switch self {
            case .time: return String(localized: "时间占比")
            case .hits: return String(localized: "击球占比")
            case .ready: return String(localized: "回位占比")
            }
        }
    }

    /// 开着这些图层时旁边的占比算什么；nil：不写占比（两种点一起开，或者什么都没开）。
    static func basis(_ layers: Set<Layer>) -> Basis? {
        if layers.contains(.range) || layers.contains(.grid) { return .time }
        if layers == [.hits] { return .hits }
        if layers == [.ready] { return .ready }
        return nil
    }

    /// 一批点（球场坐标）落在九宫格每一格的百分比；没有点时全是 0。
    static func grid(points: [CGPoint], side: String) -> [[Double]] {
        var z = Array(repeating: [0.0, 0.0, 0.0], count: 3)
        for p in points {
            let l = local(Double(p.x), Double(p.y), side)
            let k = min(max(Int((l.1 / (HalfCourt.depth / 3)).rounded(.down)), 0), 2)
            let j = min(max(Int((l.0 / (HalfCourt.width / 3)).rounded(.down)), 0), 2)
            z[k][j] += 1
        }
        return z.map { $0.map { points.isEmpty ? 0 : 100 * $0 / Double(points.count) } }
    }

    struct Hit { let p: CGPoint; let t: Double }

    /// 这个人的每一拍：击球时站的位置（球场坐标）和那一拍的时间。
    static func hits(_ spots: JSONValue) -> [Hit] {
        spots["hits"].array.compactMap { h in
            guard let x = h["xy"][0].double, let y = h["xy"][1].double, let t = h["t"].double else { return nil }
            return Hit(p: CGPoint(x: x, y: y), t: t)
        }
    }

    static func readyPoints(_ spots: JSONValue) -> [CGPoint] {
        spots["ready"].array.compactMap { q in
            guard let x = q[0].double, let y = q[1].double else { return nil }
            return CGPoint(x: x, y: y)
        }
    }

    /// 九宫格的占比，按 basis 算：时间、击球点或回位点。
    static func shares(_ spots: JSONValue, heat: JSONValue, side: String, basis: Basis) -> [[Double]] {
        switch basis {
        case .time: return grid(spots, heat: heat, side: side)
        case .hits: return grid(points: hits(spots).map(\.p), side: side)
        case .ready: return grid(points: readyPoints(spots), side: side)
        }
    }

    /// 一句话的结论：最常在的那一格。算的东西跟着图层走；不写占比的时候（basis 是 nil）说时间。
    static func headline(_ spots: JSONValue, heat: JSONValue, side: String, layers: Set<Layer>) -> String {
        let basis = Self.basis(layers) ?? .time
        let grid = shares(spots, heat: heat, side: side, basis: basis)
        var best = (0, 0)
        for k in 0..<3 { for j in 0..<3 where grid[k][j] > grid[best.0][best.1] { best = (k, j) } }
        guard grid[best.0][best.1] > 0 else {
            switch basis {
            case .time: return String(localized: "回合内没有拍到站位")
            case .hits: return String(localized: "没有找到这个人的击球")
            case .ready: return String(localized: "没有找到对手的击球")
            }
        }
        let name = L10n.zone(["front", "mid", "back"][best.0], ["left", "center", "right"][best.1])
        let pct = Int(grid[best.0][best.1].rounded())
        switch basis {
        case .time: return String(localized: "最常在\(name)，占 \(pct)% 的时间")
        case .hits: return String(localized: "最常在\(name)击球，占 \(pct)% 的球")
        case .ready: return String(localized: "对手击球时最常在\(name)，占 \(pct)%")
        }
    }

    /// 什么图层都没开时图上的那句话。
    static var emptyHint: String { String(localized: "点上面选要看的内容") }

    private var hitList: [Hit] { Self.hits(spots) }

    var body: some View {
        GeometryReader { g in
            let s = g.size.width / CGFloat(Self.widthM)
            Canvas { ctx, size in draw(&ctx, size: size, s: s) }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { v in
                    guard layers.contains(.hits), let onHit else { return }
                    // 离手指最近的那个击球点（22 点以内）
                    let near = hitList.map { h -> (Double, CGFloat) in
                        let p = point(h.p, s: s)
                        return (h.t, hypot(p.x - v.location.x, p.y - v.location.y))
                    }.min { $0.1 < $1.1 }
                    if let near, near.1 < 22 { onHit(near.0) }
                })
        }
        .aspectRatio(Self.aspect, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(side == "far" ? "远端半场的站位图" : "近端半场的站位图")
        .accessibilityValue(layers.isEmpty ? Self.emptyHint : Self.headline(spots, heat: heat, side: side, layers: layers))
    }

    private func pt(_ sx: Double, _ d: Double, _ s: CGFloat) -> CGPoint {
        CGPoint(x: CGFloat(sx + HalfCourt.marginX) * s, y: CGFloat(d + HalfCourt.marginTop) * s)
    }

    private func point(_ p: CGPoint, s: CGFloat) -> CGPoint {
        let l = Self.local(Double(p.x), Double(p.y), side)
        return pt(l.0, l.1, s)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, s: CGFloat) {
        let court = CGSize(width: CGFloat(HalfCourt.width + 2 * HalfCourt.marginX) * s,
                           height: CGFloat(HalfCourt.depth + HalfCourt.marginTop + HalfCourt.marginBottom) * s)
        let frame = Path(roundedRect: CGRect(origin: .zero, size: court), cornerRadius: 12)
        let cells = Self.cells(heat, side: side)
        let grid = Self.grid(spots, heat: heat, side: side)
        let third = HalfCourt.depth / 3, col = HalfCourt.width / 3
        let dots = layers.contains(.hits) || layers.contains(.ready)
        func rect(_ c: Cell) -> CGRect { let a = pt(c.sx0, c.d0, s), b = pt(c.sx1, c.d1, s); return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y) }

        ctx.fill(frame, with: .color(Night.court))

        // 活动范围：把小格子糊开再按透明度一刀切，得到边缘清楚的一整块。上面还要画点的时候调暗一些
        if layers.contains(.range) {
            for (share, alpha) in [(0.9, dots ? 0.16 : 0.26), (0.5, dots ? 0.45 : 0.95)] {
                ctx.drawLayer { l in
                    l.clip(to: frame)
                    l.addFilter(.alphaThreshold(min: 0.45, color: color.opacity(alpha)))
                    l.addFilter(.blur(radius: s * 0.22))
                    l.drawLayer { inner in
                        for c in Self.top(cells, share: share) { inner.fill(Path(rect(c).insetBy(dx: -1, dy: -1)), with: .color(.white)) }
                    }
                }
            }
        }

        // 九宫格：只开这一层时整格上色；和别的图层叠在一起时只画格线和数字
        let gridOnly = layers == [.grid]
        if gridOnly {
            let most = max(1, grid.flatMap { $0 }.max() ?? 1)
            for k in 0..<3 {
                for j in 0..<3 {
                    let a = pt(Double(j) * col, Double(k) * third, s), b = pt(Double(j + 1) * col, Double(k + 1) * third, s)
                    let r = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).insetBy(dx: 2, dy: 2)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 7), with: .color(color.opacity(0.07 + 0.83 * grid[k][j] / most)))
                }
            }
        }

        // 球场线：九宫格整格上色时线退到后面
        var lines = Path()
        lines.addRect(CGRect(origin: pt(0, 0, s), size: CGSize(width: CGFloat(HalfCourt.width) * s, height: CGFloat(HalfCourt.depth) * s)))
        if !gridOnly {
            for x in [0.46, HalfCourt.width - 0.46] { lines.move(to: pt(x, 0, s)); lines.addLine(to: pt(x, HalfCourt.depth, s)) }
            lines.move(to: pt(0, 1.98, s)); lines.addLine(to: pt(HalfCourt.width, 1.98, s))
            lines.move(to: pt(HalfCourt.width / 2, 1.98, s)); lines.addLine(to: pt(HalfCourt.width / 2, HalfCourt.depth, s))
            lines.move(to: pt(0, HalfCourt.depth - 0.76, s)); lines.addLine(to: pt(HalfCourt.width, HalfCourt.depth - 0.76, s))
        }
        ctx.stroke(lines, with: .color(Night.text.opacity(gridOnly ? 0.22 : layers.contains(.grid) ? 0.2 : 0.38)), lineWidth: 1)
        var net = Path(); net.move(to: pt(-0.25, 0, s)); net.addLine(to: pt(HalfCourt.width + 0.25, 0, s))
        ctx.stroke(net, with: .color(Night.text), lineWidth: 3)

        if layers.contains(.grid), !gridOnly {
            var g = Path()
            for i in 1..<3 {
                g.move(to: pt(Double(i) * col, 0, s)); g.addLine(to: pt(Double(i) * col, HalfCourt.depth, s))
                g.move(to: pt(0, Double(i) * third, s)); g.addLine(to: pt(HalfCourt.width, Double(i) * third, s))
            }
            ctx.stroke(g, with: .color(Night.text.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }

        if layers.contains(.ready) {
            for q in Self.readyPoints(spots) {
                let p = point(q, s: s)
                ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)), with: .color(Night.text.opacity(0.75)), lineWidth: 1.2)
            }
        }
        if layers.contains(.hits) {
            for h in hitList {
                let p = point(h.p, s: s)
                let r = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
                ctx.fill(Path(ellipseIn: r), with: .color(color))
                ctx.stroke(Path(ellipseIn: r), with: .color(Night.court), lineWidth: 1.2)
            }
        }
        if layers.contains(.ready), let x = spots["ready_mean"][0].double, let y = spots["ready_mean"][1].double {
            let p = point(CGPoint(x: x, y: y), s: s)
            let r = CGRect(x: p.x - 11, y: p.y - 11, width: 22, height: 22)
            ctx.fill(Path(ellipseIn: r), with: .color(Night.bg.opacity(0.6)))
            ctx.stroke(Path(ellipseIn: r), with: .color(Night.text), lineWidth: 2.5)
            var cross = Path()
            cross.move(to: CGPoint(x: p.x - 4, y: p.y)); cross.addLine(to: CGPoint(x: p.x + 4, y: p.y))
            cross.move(to: CGPoint(x: p.x, y: p.y - 4)); cross.addLine(to: CGPoint(x: p.x, y: p.y + 4))
            ctx.stroke(cross, with: .color(Night.text), lineWidth: 2)
        }

        // 九宫格的数字画在最上面
        if layers.contains(.grid) {
            let most = max(1, grid.flatMap { $0 }.max() ?? 1)
            for k in 0..<3 {
                for j in 0..<3 {
                    let c = pt((Double(j) + 0.5) * col, (Double(k) + 0.5) * third, s)
                    let share = grid[k][j] / most
                    if gridOnly {
                        let label = Text("\(Int(grid[k][j].rounded()))").font(Night.canvasNum(share > 0.3 ? 26 : 20)) + Text("%").font(.system(size: 11, weight: .semibold))
                        ctx.draw(label.foregroundStyle(share > 0.55 ? Night.onSide : Night.text.opacity(share > 0.12 ? 1 : 0.6)), at: c)
                    } else {
                        let label = Text("\(Int(grid[k][j].rounded()))%").font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(Night.text)
                        let box = ctx.resolve(label).measure(in: CGSize(width: 80, height: 30))
                        let back = CGRect(x: c.x - box.width / 2 - 6, y: c.y - box.height / 2 - 3, width: box.width + 12, height: box.height + 6)
                        ctx.fill(Path(roundedRect: back, cornerRadius: back.height / 2), with: .color(Night.bg.opacity(0.72)))
                        ctx.draw(label, at: c)
                    }
                }
            }
        }

        if layers.isEmpty {
            let c = pt(HalfCourt.width / 2, HalfCourt.depth / 2, s)
            ctx.draw(Text(Self.emptyHint).font(.system(size: 14)).foregroundStyle(Night.secondary), at: c)
        }

        // 右边：前场、中场、后场各占多少；下面：左、中、右各占多少；右下角写明算的是时间、击球还是回位。
        // 两种点一起开（没有时间图层）或者全关时没有一个说得清的数，不写。
        guard let basis = Self.basis(layers) else { return }
        let edge = Self.shares(spots, heat: heat, side: side, basis: basis)
        // The column right of the court is narrow; English words are longer, so shrink a label until it fits.
        let room = max(size.width - court.width - 16, 20)
        func fitted(_ str: String, _ pt: CGFloat, _ weight: Font.Weight) -> Text {
            var f = pt
            while f > 8, ctx.resolve(Text(verbatim: str).font(.system(size: f, weight: weight))).measure(in: CGSize(width: 1000, height: 50)).width > room { f -= 0.5 }
            return Text(verbatim: str).font(.system(size: f, weight: weight))
        }
        ctx.draw(fitted(basis.label, 12, .semibold).foregroundStyle(Night.secondary),
                 at: CGPoint(x: court.width + 14, y: court.height + 15), anchor: .leading)
        // Own keys for this narrow column: English "Front", not "Front court".
        let edgeNames = [String(localized: "court.edge.front", defaultValue: "前场"), String(localized: "court.edge.mid", defaultValue: "中场"),
                         String(localized: "court.edge.back", defaultValue: "后场")]
        for (k, name) in edgeNames.enumerated() {
            let y = pt(0, (Double(k) + 0.5) * third, s).y
            let v = Text("\(Int(edge[k].reduce(0, +).rounded()))").font(Night.canvasNum(20)).foregroundStyle(Night.text)
                + Text("%").font(.system(size: 12)).foregroundStyle(Night.secondary)
            ctx.draw(v, at: CGPoint(x: court.width + 14, y: y - 9), anchor: .leading)
            ctx.draw(fitted(name, 12, .regular).foregroundStyle(Night.secondary), at: CGPoint(x: court.width + 14, y: y + 11), anchor: .leading)
        }
        for (j, name) in [String(localized: "左"), String(localized: "中"), String(localized: "右")].enumerated() {
            let x = pt((Double(j) + 0.5) * col, 0, s).x
            let v = Text(verbatim: name + " ").font(.system(size: 12)).foregroundStyle(Night.secondary)
                + Text("\(Int((0..<3).reduce(0) { $0 + edge[$1][j] }.rounded()))").font(Night.canvasNum(16)).foregroundStyle(Night.text)
                + Text("%").font(.system(size: 12)).foregroundStyle(Night.secondary)
            ctx.draw(v, at: CGPoint(x: x, y: court.height + 15))
        }
    }
}

/// 双打一种站位下两个人平均站在哪：小半场，两个带名字的圆点，中间一条虚线。
struct FormationCourt: View {
    let side: String
    /// （球场坐标、圆点里的字、是不是自己）
    let spots: [(CGPoint, String, Bool)]
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let s = size.width / CGFloat(HalfCourt.width + 2 * HalfCourt.marginX)
            func pt(_ sx: Double, _ d: Double) -> CGPoint { CGPoint(x: CGFloat(sx + HalfCourt.marginX) * s, y: CGFloat(d + HalfCourt.marginTop) * s) }
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 10), with: .color(Night.court))
            var lines = Path()
            lines.addRect(CGRect(origin: pt(0, 0), size: CGSize(width: CGFloat(HalfCourt.width) * s, height: CGFloat(HalfCourt.depth) * s)))
            lines.move(to: pt(0, 1.98)); lines.addLine(to: pt(HalfCourt.width, 1.98))
            lines.move(to: pt(HalfCourt.width / 2, 1.98)); lines.addLine(to: pt(HalfCourt.width / 2, HalfCourt.depth))
            ctx.stroke(lines, with: .color(Night.text.opacity(0.32)), lineWidth: 1)
            var net = Path(); net.move(to: pt(-0.2, 0)); net.addLine(to: pt(HalfCourt.width + 0.2, 0))
            ctx.stroke(net, with: .color(Night.text), lineWidth: 2.5)
            let ps = spots.map { sp -> CGPoint in let l = CourtMap.local(Double(sp.0.x), Double(sp.0.y), side); return pt(l.0, l.1) }
            if ps.count == 2 {
                var link = Path(); link.move(to: ps[0]); link.addLine(to: ps[1])
                ctx.stroke(link, with: .color(Night.text.opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            }
            for (i, p) in ps.enumerated() {
                let r = CGRect(x: p.x - 15, y: p.y - 15, width: 30, height: 30)
                ctx.fill(Path(ellipseIn: r), with: .color(spots[i].2 ? color : Night.text))
                ctx.stroke(Path(ellipseIn: r), with: .color(Night.court), lineWidth: 2)
                ctx.draw(Text(spots[i].1).font(.system(size: 13, weight: .bold)).foregroundStyle(Night.onSide), at: p)
            }
        }
        .aspectRatio(1 / HalfCourt.aspect, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
