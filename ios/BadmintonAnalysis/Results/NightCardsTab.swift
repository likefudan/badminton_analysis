import SwiftUI

/// 夜场风格的「跑位」标签：选一个人，看跑了多少、站在哪（直接画半场和热区，不再贴白底图片），
/// 双打再看和搭档的配合（两个人的热区、最大的空当、站位和轮转）。数据是 movement.json 和 positioning.json。
struct NightCardsTab: View {
    let video: Video
    @EnvironmentObject var model: ResultModel
    @State private var picked: String?
    @State private var positioning: JSONValue?
    @State private var showHow = false

    private var names: [String: String] { model.names(video) }
    private func name(_ id: String) -> String { names[id] ?? "球员 \(id)" }
    private var players: [JSONValue] { model.movement?["players"].array ?? [] }
    private var current: JSONValue? {
        players.first { $0["id"].string == picked } ?? players.first
    }

    var body: some View {
        Group {
            if let p = current, let id = p["id"].string {
                VStack(alignment: .leading, spacing: 12) {
                    NightChips(items: players.compactMap { q in q["id"].string.map { ($0, name($0)) } }, selection: id) { picked = $0 }
                    HStack(spacing: 12) {
                        NightStat(value: "\(Int((p["distance_m"].double ?? 0).rounded()))", unit: "米", label: "跑动").nightCard(padding: 14, radius: 20)
                        NightStat(value: Fmt.num(p["max_speed_mps"].double, 1), unit: "米/秒", label: "最快").nightCard(padding: 14, radius: 20)
                        NightStat(value: "\(p["sprints"].int ?? 0)", unit: "次", label: "冲刺").nightCard(padding: 14, radius: 20)
                    }
                    place(p)
                    if let pair = pairOf(id) { together(pair, me: id) }
                    how
                }
            } else {
                WaitingNote(video: video)
            }
        }
        .task(id: video.result("positioning.json")?.size) {
            guard video.has("positioning.json"), let u = DeviceJobs.shared.resultURL(video.id, "positioning.json"), let d = try? Data(contentsOf: u) else { return }
            positioning = JSONValue.parse(d)
        }
    }

    // MARK: 站在哪

    private func place(_ p: JSONValue) -> some View {
        let z = p["zones_pct"]
        let side = p["side"].string ?? "near"
        let left = z["left"].double ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("站在哪").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
                Spacer()
                Text("回合内 " + Fmt.dur(p["in_play_s"].double ?? 0)).font(.system(size: 13)).foregroundStyle(Night.secondary)
            }
            HStack(alignment: .top, spacing: 18) {
                HalfCourt(side: side, heat: [(p["heatmap"], Night.side(side))])
                    .frame(width: 168, height: 168 * HalfCourt.aspect)
                VStack(alignment: .leading, spacing: 0) {
                    Text("球网在上面").font(.system(size: 12)).foregroundStyle(Night.secondary).frame(height: 24, alignment: .top)
                    zone("前场", z["front"].double)
                    zone("中场", z["mid"].double)
                    zone("后场", z["back"].double)
                }
            }
            VStack(spacing: 6) {
                GeometryReader { g in
                    HStack(spacing: 2) {
                        Rectangle().fill(Night.side(side)).frame(width: max(0, (g.size.width - 2) * left / 100))
                        Rectangle().fill(Night.hex(0x3D4A44))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)
                HStack {
                    Text("左边 \(Int(left.rounded()))%")
                    Spacer()
                    Text("右边 \(Int((z["right"].double ?? 0).rounded()))%")
                }
                .font(.system(size: 13)).foregroundStyle(Night.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .nightCard(padding: 16)
    }

    private func zone(_ title: String, _ pct: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(Int((pct ?? 0).rounded()))").font(Night.num(24)).foregroundStyle(Night.text)
                Text("%").font(.system(size: 13)).foregroundStyle(Night.secondary)
            }
            Text(title).font(.system(size: 13)).foregroundStyle(Night.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Night.line).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    // MARK: 和搭档的配合

    /// positioning.json 里包含这个人的那一对。
    private func pairOf(_ id: String) -> JSONValue? {
        positioning?.array.first { $0["ids"].array.contains { $0.string == id } }
    }

    static let zoneZH = ["front": "前场", "mid": "中场", "back": "后场", "left": "左侧", "right": "右侧"]

    private func together(_ pair: JSONValue, me: String) -> some View {
        let side = pair["side"].string ?? "near"
        let ids = pair["ids"].array.compactMap(\.string)
        let mate = ids.first { $0 != me } ?? ""
        let heats = pair["position"]["heatmap"].array
        let mine = Night.side(side), other = Night.text
        let layers: [(JSONValue, Color)] = ids.indices.compactMap { i in i < heats.count ? (heats[i], ids[i] == me ? mine : other) : nil }
        let gaps = pair["open_court"]["biggest_gap_zone_pct"].object
        let gap = gaps.max { ($0.value.double ?? 0) < ($1.value.double ?? 0) }?.key
        let swaps = (pair["rotations"]["front_back_swaps"].int ?? 0) + (pair["rotations"]["left_right_swaps"].int ?? 0)
        // coverage_pct 的键是分析时的名字（「球员 1」），按顺序取
        let cover = ids.indices.map { i -> Double? in
            let baked = pair["names"][i].string ?? ""
            return pair["coverage_pct"][baked].double
        }
        let coverText = ids.indices.compactMap { i in cover[i].map { "\(name(ids[i])) \(Int($0.rounded()))%" } }.joined(separator: " / ")
        return VStack(alignment: .leading, spacing: 14) {
            Text("和\(name(mate))的配合").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
            HStack(alignment: .top, spacing: 18) {
                HalfCourt(side: side, heat: layers, gapZone: gap)
                    .frame(width: 168, height: 168 * HalfCourt.aspect)
                VStack(alignment: .leading, spacing: 10) {
                    legend(mine, name(me))
                    legend(other, name(mate))
                    if let gap, let parts = Optional(gap.split(separator: "_").map(String.init)), parts.count == 2 {
                        HStack(alignment: .top, spacing: 6) {
                            Rectangle().stroke(Night.red, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])).frame(width: 10, height: 10).padding(.top, 4)
                            Text("最大的空当常在\(Self.zoneZH[parts[0]] ?? "")\(Self.zoneZH[parts[1]] ?? "")，离最近的人平均 \(Fmt.num(pair["open_court"]["mean_gap_m"].double, 1)) 米")
                                .font(.system(size: 13)).foregroundStyle(Night.red)
                        }
                    }
                }
                .padding(.top, 4)
            }
            VStack(spacing: 0) {
                stat("前后站位的时间", pct(pair["formation_pct"]["front_back"].double))
                stat("左右站位的时间", pct(pair["formation_pct"]["side_by_side"].double))
                stat("两人间距", Fmt.num(pair["spacing_m"]["mean"].double, 1) + " 米")
                stat("轮转", "\(swaps) 次")
                if !coverText.isEmpty { stat("各自覆盖", coverText, last: true) }
            }
        }
        .nightCard(padding: 16)
    }

    private func pct(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "—" }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 6) { Circle().fill(c).frame(width: 10, height: 10); Text(t).font(.system(size: 13)).foregroundStyle(Night.text).lineLimit(1) }
    }

    private func stat(_ label: String, _ value: String, last: Bool = false) -> some View {
        HStack {
            Text(label).font(.system(size: 15)).foregroundStyle(Night.text)
            Spacer(minLength: 8)
            Text(value).font(Night.num(16)).foregroundStyle(Night.text).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(minHeight: 44)
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(Night.line).frame(height: 1) } }
        .accessibilityElement(children: .combine)
    }

    private var how: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.2)) { showHow.toggle() } } label: {
                HStack {
                    Text("这些数字是怎么算的").font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                    Spacer()
                    Image(systemName: showHow ? "chevron.up" : "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.hex(0x5E6B65))
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showHow {
                Text("位置是把脚的位置按球场标定换算到地面上得到的，只算回合内的时间。前场、中场、后场是把自己这半场按深度分成三等份，左右按球员面向球网来分。冲刺是速度连续超过一定值的次数。空当是半场里离两个人都最远的那一点。远端的人离镜头远，位置误差比近端大。")
                    .font(.system(size: 13)).foregroundStyle(Night.secondary)
                    .padding(.bottom, 10)
            }
        }
        .nightCard(padding: 16, radius: 20)
    }
}

/// 半场俯视图，球网在上面，球员在下面面向球网。坐标用米：全场 6.1 × 13.4，网在 y = 6.7，近端是 y 小的那一半。
/// 热区是 movement.json / positioning.json 里的 { x_edges, y_edges, counts }。
struct HalfCourt: View {
    let side: String
    let heat: [(JSONValue, Color)]
    var gapZone: String? = nil

    static let width = 6.1, depth = 6.7
    static let marginX = 0.5, marginTop = 0.3, marginBottom = 0.7
    static var aspect: CGFloat { CGFloat((depth + marginTop + marginBottom) / (width + 2 * marginX)) }

    var body: some View {
        Canvas { ctx, size in
            let s = size.width / CGFloat(Self.width + 2 * Self.marginX)
            // 球场坐标（米）→ 画布：sx 从球员的左到右，d 是离球网多远
            func pt(_ sx: Double, _ d: Double) -> CGPoint { CGPoint(x: CGFloat(sx + Self.marginX) * s, y: CGFloat(d + Self.marginTop) * s) }
            func local(_ x: Double, _ y: Double) -> (Double, Double) {
                side == "far" ? (Self.width - x, y - Self.depth) : (x, Self.depth - y)
            }
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 10), with: .color(Night.hex(0x10342A)))

            for (h, color) in heat {
                let xs = h["x_edges"].array.compactMap(\.double), ys = h["y_edges"].array.compactMap(\.double)
                let rows = h["counts"].array
                guard xs.count > 1, ys.count > 1, !rows.isEmpty else { continue }
                // 按第 90 百分位定最亮，不然个别特别高的格子会把整张图压暗
                let seen = rows.flatMap { $0.array.compactMap(\.double) }.filter { $0 > 0 }.sorted()
                guard !seen.isEmpty else { continue }
                let most = max(1, seen[min(seen.count - 1, Int(Double(seen.count) * 0.9))])
                ctx.drawLayer { layer in
                    layer.addFilter(.blur(radius: s * 0.16))
                    for (i, r) in rows.enumerated() where i + 1 < ys.count {
                        for (j, c) in r.array.enumerated() where j + 1 < xs.count {
                            guard let n = c.double, n > 0 else { continue }
                            let a = local(xs[j], ys[i]), b = local(xs[j + 1], ys[i + 1])
                            let p0 = pt(min(a.0, b.0), min(a.1, b.1)), p1 = pt(max(a.0, b.0), max(a.1, b.1))
                            let rect = CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y)
                            layer.fill(Path(rect), with: .color(color.opacity(min(1, pow(n / most, 0.85)))))
                        }
                    }
                }
            }

            var lines = Path()
            lines.addRect(CGRect(origin: pt(0, 0), size: CGSize(width: CGFloat(Self.width) * s, height: CGFloat(Self.depth) * s)))
            for x in [0.46, Self.width - 0.46] { lines.move(to: pt(x, 0)); lines.addLine(to: pt(x, Self.depth)) }
            lines.move(to: pt(0, 1.98)); lines.addLine(to: pt(Self.width, 1.98))
            lines.move(to: pt(Self.width / 2, 1.98)); lines.addLine(to: pt(Self.width / 2, Self.depth))
            lines.move(to: pt(0, Self.depth - 0.76)); lines.addLine(to: pt(Self.width, Self.depth - 0.76))
            ctx.stroke(lines, with: .color(Night.text.opacity(0.55)), lineWidth: 1.2)
            var net = Path(); net.move(to: pt(-0.2, 0)); net.addLine(to: pt(Self.width + 0.2, 0))
            ctx.stroke(net, with: .color(Night.text), lineWidth: 3)

            if let z = gapZone?.split(separator: "_").map(String.init), z.count == 2,
               let k = ["front", "mid", "back"].firstIndex(of: z[0]) {
                let third = Self.depth / 3
                let x0 = z[1] == "left" ? 0.0 : Self.width / 2
                let a = pt(x0, Double(k) * third), b = pt(x0 + Self.width / 2, Double(k + 1) * third)
                let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).insetBy(dx: 2, dy: 2)
                ctx.stroke(Path(rect), with: .color(Night.red), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }
        }
        .accessibilityLabel(side == "far" ? "远端半场的站位热区" : "近端半场的站位热区")
    }
}
