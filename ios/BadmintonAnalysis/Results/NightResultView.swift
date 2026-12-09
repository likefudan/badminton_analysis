import AVKit
import SwiftUI

/// 夜场风格的结果页：回放视频放最上面，下面一条回合条（一格一个回合，点了就跳过去），
/// 再下面四个标签：概览、击球、跑位、AI 教练。改标题、重新分析、删除收在右上角「…」里。
struct NightResultView: View {
    let videoId: String
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ResultModel
    @State private var chosen = false
    @State private var showManage = false
    @State private var labelling = false
    @State private var scroll = ScrollPosition()

    static let tabs: [(ResultModel.Tab, String)] = [(.overview, "概览"), (.strokes, "击球"), (.cards, "跑位"), (.review, "AI 教练")]

    init(videoId: String) {
        self.videoId = videoId
        _model = StateObject(wrappedValue: ResultModel(videoId: videoId))
    }

    private var video: Video? { store.video(videoId) }

    private func canEdit(_ v: Video) -> Bool {
        guard let me = app.me else { return false }
        return me.isOwner || me.owns(v)
    }

    var body: some View {
        Group {
            if let v = video {
                content(v)
            } else if store.loaded {
                ContentUnavailableView("找不到这段录像", systemImage: "video.slash", description: Text("可能已经删除"))
            } else {
                ProgressView().tint(Night.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Night.bg, for: .navigationBar)
        .onChange(of: store.loaded && video == nil) { _, gone in if gone { dismiss() } }
    }

    private func content(_ v: Video) -> some View {
        let edit = canEdit(v)
        let table = model.points.map { RallyTable(doc: $0, labels: model.rallyLabels) }
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero(v).id("top")
                    if let table, !table.rows.isEmpty, model.mainVideo(v) != nil {
                        RallyStrip(table: table) { row in play(v, at: row.startS) }
                            .padding(.horizontal, 16).padding(.top, 12)
                    }
                    titleBlock(v)
                    if v.isDone || v.jobStatus == "archived" || !v.results.isEmpty && !v.isBusy && !v.isFailed {
                        tabBar
                        tab(v, edit: edit, table: table)
                            .environmentObject(model)
                            .padding(.horizontal, 16).padding(.top, 14)
                    } else {
                        notReady(v, edit: edit)
                            .environmentObject(model)
                            .padding(.horizontal, 16).padding(.top, 16)
                    }
                }
                .padding(.bottom, 40)
                Color.clear.frame(height: 1).id("bottom")
            }
            .task {
                // 截图用：-demoScroll bottom 等内容出来后滚到底，-demoScroll 600 滚到 600 点
                if let to = DemoData.arg("-demoScroll") {
                    try? await Task.sleep(for: .seconds(5))
                    if to == "bottom" { proxy.scrollTo("bottom", anchor: .bottom) } else if let y = Double(to) { scroll.scrollTo(y: y) }
                }
            }
            .scrollPosition($scroll)
            .onChange(of: model.seekTick) { _, _ in withAnimation { proxy.scrollTo("top", anchor: .top) } }
        }
        .refreshable { await store.refresh(); await model.load(v, canEdit: edit) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showManage = true } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("更多：改标题、球员名字、重新分析、删除")
            }
        }
        .sheet(isPresented: $showManage) {
            NightManageSheet(video: v, edit: edit)
                .environmentObject(model).environmentObject(store).environmentObject(app)
        }
        .navigationDestination(isPresented: $labelling) {
            NightRallyLabelView(video: v).environmentObject(model)
        }
        .task(id: v.results.map { "\($0.name):\($0.size ?? 0)" }.joined()) {
            if !chosen {
                chosen = true
                model.tab = .overview
                if let t = DemoData.arg("-demoTab").flatMap(ResultModel.Tab.init(rawValue:)), Self.tabs.contains(where: { $0.0 == t }) { model.tab = t }
                await model.load(v, canEdit: edit)
                if DemoData.arg("-demoSheet") == "manage" { showManage = true }
                if DemoData.arg("-demoSheet") == "label" { labelling = true }
                return
            }
            await model.load(v, canEdit: edit)
        }
        .onDisappear { if !labelling { model.pauseAll() } }
    }

    // MARK: pieces

    @ViewBuilder
    private func hero(_ v: Video) -> some View {
        if let name = model.mainVideo(v) {
            VideoPlayer(player: model.player(v, name))
                .aspectRatio(16 / 9, contentMode: .fit)
                .background(Color.black)
        } else {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let cover = v.coverName {
                        RemoteImage(videoId: v.id, name: cover, size: v.result(cover)?.size, contentMode: .fill)
                    } else { Night.surface2.overlay(Image(systemName: "video").font(.system(size: 30)).foregroundStyle(Night.dim)) }
                }
                .clipped()
        }
    }

    private func titleBlock(_ v: Video) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(v.displayTitle).font(.system(size: 24, weight: .bold)).foregroundStyle(Night.text).lineLimit(2)
            Text(metaLine(v)).font(.system(size: 13)).foregroundStyle(Night.secondary)
        }
        .padding(.horizontal, 16).padding(.top, 18)
    }

    private func metaLine(_ v: Video) -> String {
        var parts = [Fmt.short(v.shotAt), v.isDoubles ? "双打" : "单打"]
        if let d = v.meta?["duration"].double { parts.append(Fmt.dur(d)) }
        return parts.joined(separator: " · ")
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(Self.tabs, id: \.0) { t, label in
                let on = model.tab == t
                Button { withAnimation(.snappy(duration: 0.2)) { model.tab = t } } label: {
                    Text(label)
                        .font(.system(size: 15, weight: on ? .bold : .semibold))
                        .foregroundStyle(on ? Night.onYellow : Night.hex(0xC9D3CE))
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(on ? Night.yellow : Color.clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Night.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16).padding(.top, 16)
    }

    @ViewBuilder
    private func tab(_ v: Video, edit: Bool, table: RallyTable?) -> some View {
        switch model.tab {
        case .strokes: NightStrokesTab(video: v)
        case .cards: NightCardsTab(video: v)
        case .review: ReviewTab(video: v, edit: edit)
        default: NightOverview(video: v, edit: edit, table: table, label: { labelling = true }, names: { showManage = true })
        }
    }

    /// 还没分析完，或者没分析成。
    private func notReady(_ v: Video, edit: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(v.isFailed ? "没分析成" : "还没分析完")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(v.isFailed ? Night.red : Night.yellow)
                Text(v.isFailed ? (v.job?.error?.isEmpty == false ? v.job!.error! : "处理失败") : store.statusText(v))
                    .font(.system(size: 20, weight: .bold)).foregroundStyle(Night.text)
            }
            if edit { ProcessTab(video: v) } else { StepsView(video: v).nightCard() }
        }
    }

    private func play(_ v: Video, at t: Double) {
        guard let name = model.mainVideo(v) else { return }
        let p = model.player(v, name)
        p.seek(to: CMTime(seconds: max(0, t - 1), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        p.play()
    }
}

extension ResultModel {
    /// 顶部播放器放哪个视频：轨迹 + 骨架优先。
    func mainVideo(_ v: Video) -> String? {
        ["combined.mp4", "skeleton.mp4"].first(where: v.has)
            ?? v.results.first(where: { $0.name.hasSuffix(".mp4") && !$0.name.hasPrefix("shot.") })?.name
    }
}

/// 回合条：一格一个回合，宽度按拍数，颜色是谁赢了（黄 = 近端，蓝 = 远端，灰 = 没判）。
struct RallyStrip: View {
    let table: RallyTable
    var height: CGFloat = 28
    var legend = true
    var current: Int? = nil
    let tap: (RallyTable.Row) -> Void

    private var rows: [RallyTable.Row] { table.rows.filter { !$0.deadBall } }

    static func color(_ r: RallyTable.Row) -> Color {
        guard let w = r.winnerSide, RallyTable.counted.contains(r.confidence ?? "") else { return Night.muted }
        return Night.side(w)
    }

    var body: some View {
        let rows = self.rows
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                let gap: CGFloat = rows.count > 60 ? 1 : 2
                let total = CGFloat(max(1, rows.reduce(0) { $0 + max(1, $1.hits) }))
                let free = max(0, g.size.width - gap * CGFloat(max(0, rows.count - 1)))
                HStack(spacing: gap) {
                    ForEach(rows.indices, id: \.self) { i in
                        let r = rows[i]
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Self.color(r))
                            .frame(width: max(2, free * CGFloat(max(1, r.hits)) / total), height: current == r.lastFrame ? height : height - (current == nil ? 0 : 8))
                            .overlay { if current == r.lastFrame { RoundedRectangle(cornerRadius: 3).stroke(Night.text, lineWidth: 1.5) } }
                            .contentShape(Rectangle().inset(by: -2))
                            .onTapGesture { tap(r) }
                            .accessibilityLabel("回合 \(r.n)，\(r.hits) 拍")
                    }
                }
                .frame(height: height, alignment: .center)
            }
            .frame(height: height)
            if legend {
                HStack(spacing: 12) {
                    Text("一格一个回合，点一下跳过去").lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    dot(Night.yellow, "近端赢")
                    dot(Night.blue, "远端赢")
                }
                .font(.system(size: 12)).foregroundStyle(Night.secondary)
            }
        }
    }

    private func dot(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { Circle().fill(c).frame(width: 8, height: 8); Text(t).fixedSize() }
    }
}

/// 概览：比分、三个数字、每个人的跑动、得失分、球员名字。
struct NightOverview: View {
    let video: Video
    let edit: Bool
    let table: RallyTable?
    let label: () -> Void
    let names: () -> Void
    @EnvironmentObject var model: ResultModel

    private var who: [String: String] { model.names(video) }
    private func name(_ id: String) -> String { who[id] ?? "球员 \(id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let t = table, t.total > 0 { score(t) }
            if let mv = model.movement {
                kpis(mv)
                movement(mv)
            } else if !video.has("movement.json") {
                WaitingNote(video: video)
            }
            if let t = table, !t.players.isEmpty, t.judged > 0 { points(t) }
            if !(model.movement?["players"].array.isEmpty ?? true) { namesRow }
        }
    }

    private func sideNames(_ t: RallyTable, _ side: String) -> [String] {
        let ids = t.players.filter { $0.side == side }.map(\.id)
        return ids.isEmpty ? [] : ids.map(name)
    }

    private func score(_ t: RallyTable) -> some View {
        VStack(spacing: 14) {
            HStack(alignment: .center) {
                sideBlock("近端", sideNames(t, "near"), Night.yellow, .leading)
                HStack(spacing: 0) {
                    Text("\(t.sides["near"] ?? 0)").foregroundStyle(Night.yellow)
                    Text(" : ").foregroundStyle(Night.dim)
                    Text("\(t.sides["far"] ?? 0)").foregroundStyle(Night.blue)
                }
                .font(Night.num(44)).fixedSize()
                sideBlock("远端", sideNames(t, "far"), Night.blue, .trailing)
            }
            Rectangle().fill(Night.line).frame(height: 1)
            HStack {
                Text(t.judged < t.total ? "\(t.total) 个回合里判出 \(t.judged) 个" : "\(t.total) 个回合都判出来了")
                    .font(.system(size: 13)).foregroundStyle(Night.secondary)
                Spacer()
                if edit && t.judged < t.total {
                    Button("补标剩下的 \(t.total - t.judged) 个", action: label)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Night.yellow)
                        .frame(minHeight: 44)
                } else if edit {
                    Button("改判", action: label).font(.system(size: 14, weight: .semibold)).foregroundStyle(Night.yellow).frame(minHeight: 44)
                }
            }
        }
        .nightCard(padding: 16)
    }

    private func sideBlock(_ title: String, _ names: [String], _ color: Color, _ align: HorizontalAlignment) -> some View {
        VStack(alignment: align, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
            ForEach(names, id: \.self) { Text($0).font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: align == .leading ? .leading : .trailing)
    }

    private func kpis(_ mv: JSONValue) -> some View {
        let longest = table?.rows.filter { !$0.deadBall }.map(\.hits).max() ?? 0
        return HStack(spacing: 12) {
            NightStat(value: "\(table?.total ?? mv["rallies"].array.count)", label: "回合").nightCard(padding: 14, radius: 20)
            if longest > 0 { NightStat(value: "\(longest)", unit: "拍", label: "最长回合").nightCard(padding: 14, radius: 20) }
            NightStat(value: Fmt.clock(mv["in_play_s"].double ?? 0), label: "真正在打").nightCard(padding: 14, radius: 20)
        }
    }

    private func movement(_ mv: JSONValue) -> some View {
        let players = mv["players"].array
        let most = max(1, players.compactMap { $0["distance_m"].double }.max() ?? 1)
        return VStack(alignment: .leading, spacing: 16) {
            Text("跑动").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
            ForEach(players.indices, id: \.self) { i in
                let p = players[i]
                let id = p["id"].string ?? "?"
                let d = p["distance_m"].double ?? 0
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(name(id)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.text)
                        Spacer()
                        Text("\(Int(d.rounded()))").font(Night.num(20)).foregroundStyle(Night.text)
                        Text("米").font(.system(size: 12, weight: .semibold)).foregroundStyle(Night.secondary)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Night.hex(0x232D29))
                            Capsule().fill(Night.side(p["side"].string)).frame(width: max(8, g.size.width * d / most))
                        }
                    }
                    .frame(height: 8)
                    Text("平均 \(Fmt.num(p["mean_speed_mps"].double, 1)) 米/秒 · 最快 \(Fmt.num(p["max_speed_mps"].double, 1)) 米/秒")
                        .font(.system(size: 12)).foregroundStyle(Night.secondary)
                }
            }
        }
        .nightCard(padding: 16)
    }

    private func points(_ t: RallyTable) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("得失分").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text).padding(.bottom, 8)
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 0) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach(["制胜球", "主动失误", "受迫失误"], id: \.self) {
                        Text($0).font(.system(size: 12)).foregroundStyle(Night.secondary)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .trailing)
                    }
                }
                ForEach(t.players.indices, id: \.self) { i in
                    let p = t.players[i]
                    Rectangle().fill(Night.line).frame(height: 1)
                    GridRow {
                        HStack(spacing: 8) {
                            Circle().fill(Night.side(p.side)).frame(width: 8, height: 8)
                            Text(name(p.id)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        cell(p.winners, Night.text)
                        cell(p.unforced, p.unforced >= 3 ? Night.red : Night.text)
                        cell(p.forced, Night.text)
                    }
                }
            }
            Text("只算判出谁赢的 \(t.judged) 个回合。").font(.system(size: 12)).foregroundStyle(Night.secondary).padding(.top, 8)
        }
        .nightCard(padding: 16)
    }

    private func cell(_ n: Int, _ color: Color) -> some View {
        Text(n == 0 ? "—" : "\(n)").font(Night.num(18)).foregroundStyle(n == 0 ? Night.dim : color)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var namesRow: some View {
        let list = (model.movement?["players"].array ?? []).map { name($0["id"].string ?? "?") }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("球员名字").font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                Text(list.joined(separator: "、")).font(.system(size: 13)).foregroundStyle(Night.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if edit { Button("改名字", action: names).buttonStyle(NightOutlineButtonStyle()) }
        }
        .nightCard(padding: 16, radius: 20)
    }
}

/// 右上角「…」：球员名字、存视频到相册、处理步骤和重跑、改标题、删除。先沿用原来的控件，后面再按设计稿细化。
struct NightManageSheet: View {
    let video: Video
    let edit: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PlayersBox(video: video, edit: edit)
                    let files = VideosTab.order.compactMap { name, title in video.result(name).map { ($0, title) } }
                    if !files.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionTitle("存视频到相册")
                            ForEach(files, id: \.0.name) { r, title in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(title).font(.subheadline)
                                    SaveVideoButton(video: video, file: r)
                                }
                            }
                        }
                        .card()
                    }
                    if edit { ProcessTab(video: video) }
                }
                .padding(16)
            }
            .background(Night.bg.ignoresSafeArea())
            .navigationTitle(video.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}
