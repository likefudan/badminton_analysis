import SwiftUI

/// 「跑位」标签：选一个人，看跑了多少、站在哪（一张半场图，图层可以各自开关：活动范围、击球点、回位点、九宫格），
/// 双打再看和搭档的配合（左右站、前后站时两个人各自站在哪，最大的空当，轮转）。
/// 数据是 movement.json、positioning.json 和 spots.json（击球点、回位点、九宫格、两种站位下的平均位置）。
struct NightCardsTab: View {
    let video: Video
    @EnvironmentObject var model: ResultModel
    @EnvironmentObject var jobs: DeviceJobs
    @State private var picked: String?
    @State private var positioning: JSONValue?
    @State private var showHow = false
    @State private var spots: JSONValue?
    /// 半场图上开着哪些图层，逗号隔开，记住上次的选择
    @AppStorage("courtLayers") private var layerNames = "range,hits"

    private var layers: Set<CourtMap.Layer> { Set(layerNames.split(separator: ",").compactMap { CourtMap.Layer(rawValue: String($0)) }) }
    private func toggle(_ l: CourtMap.Layer) {
        var set = layers
        if set.contains(l) { set.remove(l) } else { set.insert(l) }  // 可以全部关掉：只剩球场和一句提示
        layerNames = CourtMap.Layer.allCases.filter(set.contains).map(\.rawValue).joined(separator: ",")
    }

    private var names: [String: String] { model.names(video) }
    private func name(_ id: String) -> String { names[id] ?? L10n.player(id) }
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
                    place(p, id: id)
                    if let pair = pairOf(id) {
                        if let extra = spots?["pairs"].array.first(where: { $0["ids"].array.contains { $0.string == id } }) {
                            formations(pair, extra, me: id)
                        } else {
                            together(pair, me: id)
                        }
                    }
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
        // 之前分析的录像没有 spots.json：打开这一页时从逐帧结果里补算（几秒钟，不用视频）
        .task(id: video.id) { await jobs.ensureSpots(video.id) }
        // 重跑后处理会换掉这个文件，大小不一定变：结果的版本号变了也重读
        .task(id: "\(video.result("spots.json")?.size ?? -1)|\(jobs.job(video.id)?.resultsVersion ?? 0)") {
            guard let u = DeviceJobs.shared.resultURL(video.id, "spots.json"), let d = try? Data(contentsOf: u) else { spots = nil; return }
            spots = JSONValue.parse(d)
        }
    }

    // MARK: 站在哪

    private func place(_ p: JSONValue, id: String) -> some View {
        let side = p["side"].string ?? "near"
        let mine = spots?["players"][id] ?? .null
        let has = mine != .null
        let color = Night.side(side)
        // 没有 spots.json 的旧结果只有活动范围和九宫格
        let offered = CourtMap.Layer.allCases.filter { has || $0 == .range || $0 == .grid }
        let shown = layers.intersection(offered)
        let hits = mine["hits"].array.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("站在哪").font(.ui(size: 18, weight: .bold)).foregroundStyle(Night.text)
                Spacer()
                Text("回合内 \(Fmt.dur(p["in_play_s"].double ?? 0))").font(.ui(size: 13)).foregroundStyle(Night.secondary)
            }
            Text(CourtMap.headline(mine, heat: p["heatmap"], side: side, layers: shown))
                .font(.ui(size: 15, weight: .semibold)).foregroundStyle(color)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(offered) { l in
                        let on = shown.contains(l)
                        Button { toggle(l) } label: {
                            Text(l.title).font(.ui(size: 14, weight: .semibold)).lineLimit(1).fixedSize()
                            .foregroundStyle(on ? Night.bg : Night.text)
                            .padding(.horizontal, 12).frame(minHeight: 34)
                            .background(on ? Night.text : Color.clear, in: Capsule())
                            .overlay(Capsule().stroke(on ? Color.clear : Night.outline, lineWidth: 1))
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            CourtMap(side: side, color: color, heat: p["heatmap"], spots: mine, layers: shown) { t in model.seek(video, t) }
                .frame(maxWidth: 360)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 6) {
                if shown.contains(.range) {
                    key(RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 14, height: 10), "深色：一半的时间都在这一块；浅色：九成时间的范围")
                }
                if shown.contains(.hits) {
                    key(Circle().fill(color).frame(width: 9, height: 9), "你每一拍击球时站的位置（\(hits) 拍），点一下看那一拍")
                }
                if shown.contains(.ready) {
                    key(Circle().stroke(Night.text, lineWidth: 2).frame(width: 11, height: 11), "对手击球时你站的位置，大圆环是平均")
                }
                if shown.contains(.grid) {
                    key(Image(systemName: "square.grid.3x3").font(.ui(size: 12)).foregroundStyle(Night.secondary), "每一格占回合内时间的百分之几")
                }
                if !has {
                    Text(jobs.spotting.contains(video.id) ? "正在补算击球点和回位点，很快就好。" : "这段录像是之前分析的，没有击球点和回位点，重新分析一次就有。")
                        .font(.ui(size: 13)).foregroundStyle(Night.secondary).padding(.top, 2)
                }
            }
        }
        .nightCard(padding: 16)
    }

    private func key<Mark: View>(_ mark: Mark, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            mark.frame(width: 16)
            Text(text).font(.ui(size: 13)).foregroundStyle(Night.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 和搭档的配合

    private func xy(_ v: JSONValue) -> CGPoint? {
        guard let x = v[0].double, let y = v[1].double else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// 两种站位各一张小图：左右站、前后站时两个人各自的平均位置。
    private func formations(_ pair: JSONValue, _ extra: JSONValue, me: String) -> some View {
        let side = pair["side"].string ?? "near"
        let ids = pair["ids"].array.compactMap(\.string)
        let mate = ids.first { $0 != me } ?? ""
        let sb = extra["side_by_side"], fb = extra["front_back"]
        let meLeft = (sb["left_share"][me].double ?? 50) >= 50, meFront = (fb["front_share"][me].double ?? 50) >= 50
        // 改过名的用名字的第一个字；没改名的用号码（「球员 1」取第一个字会变成「球」）
        func mark(_ id: String) -> String {
            let n = name(id).trimmingCharacters(in: .whitespaces)
            let isDefault = n.isEmpty || n == L10n.player(id) || n.range(of: #"^球员\s?\d+$"#, options: .regularExpression) != nil
            return isDefault ? id : String(n.prefix(1))
        }
        let gaps = pair["open_court"]["biggest_gap_zone_pct"].object
        let gap = gaps.max { ($0.value.double ?? 0) < ($1.value.double ?? 0) }?.key
        let swaps = (pair["rotations"]["front_back_swaps"].int ?? 0) + (pair["rotations"]["left_right_swaps"].int ?? 0)
        let cover = ids.indices.compactMap { i -> String? in
            pair["coverage_pct"][pair["names"][i].string ?? ""].double.map { "\(name(ids[i])) \(Int($0.rounded()))%" }
        }.joined(separator: " / ")
        func block(_ title: LocalizedStringKey, _ f: JSONValue, _ a: String, _ b: String, _ meFirst: Bool, _ note: String) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(title).font(.ui(size: 14, weight: .semibold)).foregroundStyle(Night.text)
                    Spacer(minLength: 0)
                    Text("\(Int((f["pct"].double ?? 0).rounded()))").font(Night.num(20)).foregroundStyle(Night.text)
                    Text("%").font(.ui(size: 13)).foregroundStyle(Night.secondary)
                }
                if let pa = xy(f[a]), let pb = xy(f[b]) {
                    FormationCourt(side: side, spots: [(pa, mark(meFirst ? me : mate), meFirst), (pb, mark(meFirst ? mate : me), !meFirst)], color: Night.side(side))
                } else {
                    RoundedRectangle(cornerRadius: 10).fill(Night.court).aspectRatio(1 / HalfCourt.aspect, contentMode: .fit)
                        .overlay(Text("没有这样站过").font(.ui(size: 13)).foregroundStyle(Night.secondary))
                }
                Text(note).font(.ui(size: 13)).foregroundStyle(Night.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text("两人相距 \(Fmt.num(f["spacing_m"].double, 1)) 米").font(.ui(size: 13)).foregroundStyle(Night.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        let leftOne = meLeft ? me : mate, frontOne = meFront ? me : mate
        return VStack(alignment: .leading, spacing: 14) {
            Text("和\(name(mate))的配合").font(.ui(size: 18, weight: .bold)).foregroundStyle(Night.text)
            HStack(alignment: .top, spacing: 14) {
                block("左右站", sb, "left_xy", "right_xy", meLeft, String(localized: "\(name(leftOne))多在左边（\(Int((sb["left_share"][leftOne].double ?? 0).rounded()))%）"))
                block("前后站", fb, "front_xy", "back_xy", meFront, String(localized: "\(name(frontOne))多在前面（\(Int((fb["front_share"][frontOne].double ?? 0).rounded()))%）"))
            }
            Text("圆点是这种站位下两个人各自的平均位置；剩下 \(Int((pair["formation_pct"]["transition"].double ?? 0).rounded()))% 的时间在换位。")
                .font(.ui(size: 13)).foregroundStyle(Night.secondary)
            VStack(spacing: 0) {
                if let gap, let parts = Optional(gap.split(separator: "_").map(String.init)), parts.count == 2 {
                    stat("最大的空当", String(localized: "\(L10n.zone(parts[0], parts[1])) · 离人 \(Fmt.num(pair["open_court"]["mean_gap_m"].double, 1)) 米"))
                }
                stat("轮转", String(localized: "\(swaps) 次"), last: cover.isEmpty)
                if !cover.isEmpty { stat("各自覆盖", cover, last: true) }
            }
        }
        .nightCard(padding: 16)
    }

    /// positioning.json 里包含这个人的那一对。
    private func pairOf(_ id: String) -> JSONValue? {
        positioning?.array.first { $0["ids"].array.contains { $0.string == id } }
    }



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
            Text("和\(name(mate))的配合").font(.ui(size: 18, weight: .bold)).foregroundStyle(Night.text)
            HStack(alignment: .top, spacing: 18) {
                HalfCourt(side: side, heat: layers, gapZone: gap)
                    .frame(width: 168, height: 168 * HalfCourt.aspect)
                VStack(alignment: .leading, spacing: 10) {
                    legend(mine, name(me))
                    legend(other, name(mate))
                    if let gap, let parts = Optional(gap.split(separator: "_").map(String.init)), parts.count == 2 {
                        HStack(alignment: .top, spacing: 6) {
                            Rectangle().stroke(Night.red, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])).frame(width: 10, height: 10).padding(.top, 4)
                            Text("最大的空当常在\(L10n.zone(parts[0], parts[1]))，离最近的人平均 \(Fmt.num(pair["open_court"]["mean_gap_m"].double, 1)) 米")
                                .font(.ui(size: 13)).foregroundStyle(Night.red)
                        }
                    }
                }
                .padding(.top, 4)
            }
            VStack(spacing: 0) {
                stat("前后站位的时间", pct(pair["formation_pct"]["front_back"].double))
                stat("左右站位的时间", pct(pair["formation_pct"]["side_by_side"].double))
                stat("两人间距", String(localized: "\(Fmt.num(pair["spacing_m"]["mean"].double, 1)) 米"))
                stat("轮转", String(localized: "\(swaps) 次"))
                if !coverText.isEmpty { stat("各自覆盖", coverText, last: true) }
            }
        }
        .nightCard(padding: 16)
    }

    private func pct(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "—" }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 6) { Circle().fill(c).frame(width: 10, height: 10); Text(t).font(.ui(size: 13)).foregroundStyle(Night.text).lineLimit(1) }
    }

    private func stat(_ label: LocalizedStringKey, _ value: String, last: Bool = false) -> some View {
        HStack {
            Text(label).font(.ui(size: 15)).foregroundStyle(Night.text)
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
                    Text("这些数字是怎么算的").font(.ui(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                    Spacer()
                    Image(systemName: showHow ? "chevron.up" : "chevron.down").font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.faint)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showHow {
                Text("位置是把脚的位置按球场标定换算到地面上得到的，只算回合内的时间。前场、中场、后场是把自己这半场按深度分成三等份，左右按球员面向球网来分。冲刺是速度连续超过一定值的次数。空当是半场里离两个人都最远的那一点。远端的人离镜头远，位置误差比近端大。")
                    .font(.ui(size: 13)).foregroundStyle(Night.secondary)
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
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 10), with: .color(Night.court))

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
