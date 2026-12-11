import AVKit
import SwiftUI

/// 「击球」标签：先选人，再看打了什么球（条形图）、和职业选手比（你的数字落在职业范围的哪里）、
/// 值得回看的几拍（截图 + 慢放）。数据还是 points.json 和 technique.json，算法没变，只是换了画法。
struct NightStrokesTab: View {
    let video: Video
    @EnvironmentObject var model: ResultModel
    @State private var picked: String?
    @State private var group: String?
    @State private var showAll = false
    @State private var showHow = false

    static let metrics: [(key: String, label: String, unit: String, digits: Int)] = [
        ("contact_height", String(localized: "击球点"), "", 2), ("stance", String(localized: "步幅"), "", 2), ("knee_deg", String(localized: "膝角"), "°", 0),
        ("trunk_lean", String(localized: "前倾"), "°", 0), ("disguise", String(localized: "像杀球"), "", 2),
    ]

    private var names: [String: String] { model.names(video) }
    private func name(_ id: String) -> String { names[id] ?? L10n.player(id) }

    private var technique: [JSONValue] { (model.technique?["strokes"].array ?? []).filter { $0["ok"].truthy } }
    private var pointPlayers: [JSONValue] { model.points?["players"].array ?? [] }

    /// 能选的人：得失分里的球员在前，逐拍分析里多出来的补在后面。
    private var ids: [String] {
        var out = pointPlayers.compactMap { $0["id"].string }
        for s in technique { if let id = s["player_id"].string, !out.contains(id) { out.append(id) } }
        return out
    }

    private var current: String? {
        if let p = picked, ids.contains(p) { return p }
        return ids.first { id in technique.contains { $0["player_id"].string == id } } ?? ids.first
    }

    var body: some View {
        if ids.isEmpty {
            if video.has("movement.json") {
                Text("这段录像没有认出击球，所以没有这一页。").font(.system(size: 15)).foregroundStyle(Night.secondary).nightCard()
            } else { WaitingNote(video: video) }
        } else if let id = current {
            VStack(alignment: .leading, spacing: 12) {
                NightChips(items: ids.map { ($0, name($0)) }, selection: id) { picked = $0; group = nil; showAll = false }
                if let p = pointPlayers.first(where: { $0["id"].string == id }) { types(p) }
                let mine = technique.filter { $0["player_id"].string == id }
                if mine.isEmpty {
                    Text(technique.isEmpty ? "这段录像没有动作分析。" : "动作只分析近端的球员，\(name(id))在远端，离镜头太远看不清关节。")
                        .font(.system(size: 14)).foregroundStyle(Night.secondary).nightCard(radius: 20)
                } else {
                    compare(mine)
                    noted(mine)
                }
                how
            }
        }
    }

    // MARK: 打了什么球

    private func types(_ p: JSONValue) -> some View {
        let sure = p["strokes"].object.mapValues { $0.int ?? 0 }
        let guess = p["strokes_guess"].object.mapValues { $0.int ?? 0 }
        let groups = Set(sure.keys).union(guess.keys).sorted { (sure[$0] ?? 0) + (guess[$0] ?? 0) > (sure[$1] ?? 0) + (guess[$1] ?? 0) }
        let most = CGFloat(max(1, groups.map { (sure[$0] ?? 0) + (guess[$0] ?? 0) }.max() ?? 1))
        let color = Night.side(p["side"].string)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("打了什么球").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
                Spacer()
                Text("\(p["hits"].int ?? 0) 拍").font(.system(size: 13)).foregroundStyle(Night.secondary)
            }
            VStack(spacing: 0) {
                ForEach(groups, id: \.self) { g in
                    let s = sure[g] ?? 0, q = guess[g] ?? 0
                    HStack(spacing: 10) {
                        Text(L10n.termLabel(g)).font(.system(size: 14)).foregroundStyle(Night.text).frame(width: L10n.lang == "en" ? 96 : 84, alignment: .leading).lineLimit(1).minimumScaleFactor(0.8)
                        GeometryReader { geo in
                            HStack(spacing: 0) {
                                Rectangle().fill(color).frame(width: geo.size.width * CGFloat(s) / most)
                                Rectangle().fill(color.opacity(0.35)).frame(width: geo.size.width * CGFloat(q) / most)
                            }
                            .clipShape(Capsule())
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 10)
                        Text("\(s + q)").font(Night.num(16)).foregroundStyle(Night.text).frame(width: 30, alignment: .trailing)
                    }
                    .frame(height: 30)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(localized: "\(L10n.term(g)) \(s + q) 拍") + (q > 0 ? String(localized: "，其中 \(q) 拍没把握") : ""))
                }
            }
            if !guess.isEmpty {
                HStack(spacing: 6) {
                    Capsule().fill(color.opacity(0.35)).frame(width: 14, height: 8)
                    Text("浅色是模型没把握、按最像的类型算的").font(.system(size: 12)).foregroundStyle(Night.secondary)
                }
            }
        }
        .nightCard(padding: 16)
    }

    // MARK: 和职业选手比

    private func groups(_ mine: [JSONValue]) -> [(String, [JSONValue])] {
        var order: [String] = []
        var by: [String: [JSONValue]] = [:]
        for s in mine {
            let g = s["group"].string ?? "?"
            if by[g] == nil { order.append(g) }
            by[g, default: []].append(s)
        }
        return order.map { ($0, by[$0] ?? []) }.sorted { $0.1.count > $1.1.count }
    }

    private func compare(_ mine: [JSONValue]) -> some View {
        let gs = groups(mine)
        let g = gs.first { $0.0 == group } ?? gs[0]
        let ref = model.technique?["reference_summary"][g.0] ?? .null
        let rows = Self.metrics.compactMap { m -> RangeRow.Data? in
            let vals = g.1.compactMap { $0["metrics"][m.key].double }.filter(\.isFinite)
            guard let mid = Self.median(vals), let lo = ref[m.key]["p10"].double, let p50 = ref[m.key]["p50"].double, let hi = ref[m.key]["p90"].double else { return nil }
            let low = g.1.filter { ($0["percentiles"][m.key].double ?? 50) <= 10 }.count
            let high = g.1.filter { ($0["percentiles"][m.key].double ?? 50) >= 90 }.count
            return .init(label: m.label, unit: m.unit, digits: m.digits, mine: mid, lo: lo, mid: p50, hi: hi, low: low, high: high, n: vals.count)
        }
        let worst = rows.max { max($0.low, $0.high) < max($1.low, $1.high) }
        return VStack(alignment: .leading, spacing: 14) {
            Text("和职业选手比").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(gs, id: \.0) { item in
                        let on = item.0 == g.0
                        Button { group = item.0 } label: {
                            Text(verbatim: "\(L10n.termLabel(item.0)) \(item.1.count)").font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(on ? Night.bg : Night.soft)
                                .padding(.horizontal, 12).frame(height: 36)
                                .background(on ? Night.text : Night.surface2, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let w = worst, max(w.low, w.high) >= 3, max(w.low, w.high) * 2 >= w.n {
                let up = w.high >= w.low
                Text(up ? "\(L10n.term(g.0))时\(w.label)偏高：\(w.n) 拍里有 \(max(w.low, w.high)) 拍超出了职业选手的常见范围。"
                        : "\(L10n.term(g.0))时\(w.label)偏低：\(w.n) 拍里有 \(max(w.low, w.high)) 拍超出了职业选手的常见范围。")
                    .font(.system(size: 14)).foregroundStyle(Night.text)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Night.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            if rows.isEmpty {
                Text("这一类没有可比的职业数据。").font(.system(size: 14)).foregroundStyle(Night.secondary)
            } else {
                ForEach(rows, id: \.label) { RangeRow(data: $0) }
                HStack(spacing: 14) {
                    HStack(spacing: 5) { Capsule().fill(Night.band).frame(width: 18, height: 8); Text("职业选手的常见范围") }
                    HStack(spacing: 5) { Circle().fill(Night.near).frame(width: 10, height: 10); Text("你的中位数") }
                }
                .font(.system(size: 12)).foregroundStyle(Night.secondary)
            }
        }
        .nightCard(padding: 16)
    }

    static func median(_ xs: [Double]) -> Double? {
        let a = xs.sorted()
        guard !a.isEmpty else { return nil }
        let m = a.count / 2
        return a.count % 2 == 1 ? a[m] : (a[m - 1] + a[m]) / 2
    }

    // MARK: 值得回看的几拍

    private func noted(_ mine: [JSONValue]) -> some View {
        let list = mine.filter { !$0["notes"].array.isEmpty }
        let shown = showAll ? list : Array(list.prefix(3))
        return Group {
            if !list.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("值得回看的几拍").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
                        Spacer()
                        Text("\(list.count) 拍").font(.system(size: 13)).foregroundStyle(Night.secondary)
                    }
                    ForEach(shown.indices, id: \.self) { i in NightShot(video: video, stroke: shown[i]) }
                    if list.count > 3 {
                        Button(showAll ? "收起" : "看全部 \(list.count) 拍") { showAll.toggle() }
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.tint)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                .nightCard(padding: 16)
            }
        }
    }

    // MARK: 怎么算的

    private var how: some View {
        let total = model.technique?["strokes"].array.count ?? 0
        let skipped = total - technique.count
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.2)) { showHow.toggle() } } label: {
                HStack {
                    Text("这些数字是怎么算的").font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                    Spacer()
                    Image(systemName: showHow ? "chevron.up" : "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.faint)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showHow {
                Text(String(localized: "击球类型是模型认的，可能有错；每回合第一拍按规则算发球。动作只看近端球员，比的是中位数。击球点 = 手腕高出肩多少，步幅 = 两脚间距，都以躯干长（肩到髋）为单位；像杀球 = 吊球的引拍和自己杀球的差别，1 左右说明看不出来。常见范围是职业选手第 10 到第 90 百分位，来自 14 场职业单打转播里的近端球员。")
                     + (skipped > 0 ? String(localized: "另有 \(skipped) 拍关节看不清或类型可能判错，没有算。") : "")
                     + String(localized: "手腕速度、转体、起跳、发力顺序受机位影响大，算了但没列出。"))
                    .font(.system(size: 13)).foregroundStyle(Night.secondary)
                    .padding(.bottom, 10)
            }
        }
        .nightCard(padding: 16, radius: 20)
    }
}

/// 一排可选的胶囊（选人用）。
struct NightChips: View {
    let items: [(String, String)]
    let selection: String
    let pick: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.0) { id, label in
                    let on = id == selection
                    Button { pick(id) } label: {
                        Text(label).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(on ? Night.bg : Night.text)
                            .padding(.horizontal, 14).frame(height: 36)
                            .background(on ? Night.text : Color.clear, in: Capsule())
                            .overlay(Capsule().stroke(on ? Color.clear : Night.outline, lineWidth: 1))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}

/// 一项指标：你的中位数落在职业选手常见范围（第 10 到 90 百分位）的哪里。
struct RangeRow: View {
    struct Data {
        var label: String, unit: String, digits: Int
        var mine: Double, lo: Double, mid: Double, hi: Double
        var low: Int, high: Int, n: Int
    }
    let data: Data

    var body: some View {
        let d = data
        let off = d.mine < d.lo || d.mine > d.hi
        let pad = max((d.hi - d.lo) * 0.35, 0.0001)
        let a = min(d.lo, d.mine) - pad, b = max(d.hi, d.mine) + pad
        let pos = { (v: Double) in CGFloat((v - a) / (b - a)) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(d.label).font(.system(size: 14)).foregroundStyle(Night.text)
                if off { Text(d.mine > d.hi ? "偏高" : "偏低").font(.system(size: 12, weight: .semibold)).foregroundStyle(Night.red) }
                Spacer()
                Text(Fmt.num(d.mine, d.digits) + d.unit).font(Night.num(16)).foregroundStyle(off ? Night.red : Night.near)
                Text("职业 \(Fmt.num(d.mid, d.digits) + d.unit)").font(.system(size: 12)).foregroundStyle(Night.secondary)
            }
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Night.track).frame(height: 4)
                    Capsule().fill(Night.band).frame(width: max(4, w * (pos(d.hi) - pos(d.lo))), height: 8).offset(x: w * pos(d.lo))
                    Rectangle().fill(Night.soft).frame(width: 2, height: 12).offset(x: w * pos(d.mid) - 1)
                    Circle().fill(off ? Night.red : Night.near).frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Night.surface, lineWidth: 2))
                        .offset(x: w * pos(d.mine) - 7)
                }
                .frame(height: 14)
            }
            .frame(height: 14)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(d.label) \(Fmt.num(d.mine, d.digits))\(d.unit)，职业选手 \(Fmt.num(d.lo, d.digits)) 到 \(Fmt.num(d.hi, d.digits))")
    }
}

/// 一拍：引拍、击球、随挥三张截图，下面是时间、类型和一句提示；右边的按钮慢放这一拍。
private struct NightShot: View {
    let video: Video
    let stroke: JSONValue
    @EnvironmentObject var model: ResultModel
    @State private var playing = false

    private var hint: String {
        var parts: [String] = []
        for m in NightStrokesTab.metrics {
            guard let p = stroke["percentiles"][m.key].double else { continue }
            if p <= 10 { parts.append(String(localized: "\(m.label)偏低")) } else if p >= 90 { parts.append(String(localized: "\(m.label)偏高")) }
        }
        return parts.isEmpty ? L10n.techniqueNote(stroke["notes"].array.first?.string ?? "") : parts.joined(separator: L10n.lang == "en" ? ", " : "，")
    }

    var body: some View {
        let frame = stroke["frame"].int ?? -1
        let t = stroke["time_s"].double ?? 0
        let jpg = "shot.\(frame).jpg", mp4 = "shot.\(frame).mp4"
        VStack(alignment: .leading, spacing: 0) {
            if playing, video.has(mp4) {
                NightSlowClip(player: model.player(video, mp4)).aspectRatio(16 / 9, contentMode: .fit)
            } else if video.has(jpg) {
                RemoteImage(videoId: video.id, name: jpg, size: video.result(jpg)?.size)
                    .accessibilityLabel("引拍、击球、随挥三张截图")
            }
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Button { model.seek(video, t) } label: {
                        Text(verbatim: "\(Fmt.clock(t)) · \(L10n.termLabel(stroke["type"].string ?? ""))").font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.text)
                    }
                    .buttonStyle(.plain)
                    Text(hint).font(.system(size: 13)).foregroundStyle(Night.red).lineLimit(2)
                }
                Spacer(minLength: 4)
                if video.has(mp4) {
                    Button { playing.toggle() } label: {
                        Image(systemName: playing ? "photo" : "play.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(Night.text)
                            .frame(width: 44, height: 44).background(Night.chip, in: Circle())
                    }
                    .accessibilityLabel(playing ? "回到截图" : "慢放这一拍")
                }
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        }
        .background(Night.surface2)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// 静音、循环、0.4 倍速播一拍的短片。
private struct NightSlowClip: View {
    let player: AVPlayer
    @State private var observer: NSObjectProtocol?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear {
                player.isMuted = true
                player.seek(to: .zero)
                player.playImmediately(atRate: 0.4)
                observer = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { _ in
                    player.seek(to: .zero)
                    player.playImmediately(atRate: 0.4)
                }
            }
            .onDisappear {
                player.pause()
                if let observer { NotificationCenter.default.removeObserver(observer) }
            }
    }
}
