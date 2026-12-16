import AnalysisKit
import AVKit
import PhotosUI
import SwiftUI

/// 结果页：回放视频顶到状态栏下面，下面一条时间条（一格一个回合，竖线可以拖），再下面是当前标签的内容。
/// 没有顶栏：返回、四个标签（概览、击球、跑位、AI 教练）和「…」（改标题、重新分析、删除）都在底部一条悬浮的栏里，
/// 往下滚时收起，往回滚展开。视频滚出去以后缩成右下角的小窗，标题从顶上滑进来。
struct NightResultView: View {
    let videoId: String
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var jobs: DeviceJobs
    @StateObject private var model: ResultModel
    @State private var chosen = false
    @State private var manage: NightManageSheet.Start?
    @State private var labelling = false
    @State private var editing: RallyEditStart?
    @State private var originalPick: PhotosPickerItem?
    @State private var scroll = ScrollPosition()
    @State private var collapsed = false     // 往下滚时底栏收起来
    @State private var titleGone = false     // 页面里的标题滚出去了，顶上滑进来一条小标题
    @State private var heroGone = false      // 顶部的视频滚出去了，右下角放小窗
    @State private var miniClosed = false    // 这次滚下来把小窗关掉了；回到顶部或者点了某一拍再打开
    @State private var askOriginal = false
    @State private var pickOriginal = false
    @State private var forward = true        // 新标签在右边还是左边，内容从那一边滑进来
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var still

    static let icons: [ResultModel.Tab: String] = [.overview: "square.grid.2x2", .strokes: "figure.badminton", .cards: "sportscourt", .review: "sparkles"]
    static var tabs: [(ResultModel.Tab, String)] { [(.overview, String(localized: "概览")), (.strokes, String(localized: "击球")),
                                                    (.cards, String(localized: "tab.cards", defaultValue: "跑位")), (.review, String(localized: "AI 教练"))] }

    init(videoId: String) {
        self.videoId = videoId
        _model = StateObject(wrappedValue: ResultModel(videoId: videoId))
    }

    private var video: Video? { store.video(videoId) }

    var body: some View {
        Group {
            if let v = video {
                content(v)
            } else {
                ContentUnavailableView {
                    Label("找不到这段录像", systemImage: "video.slash")
                } description: {
                    Text("可能已经删除")
                } actions: {
                    Button("返回") { dismiss() }.buttonStyle(NightOutlineButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        // 顶栏藏起来以后状态栏归这一页管，内嵌的播放器会把它也藏掉，这里说明要留着
        .statusBarHidden(false)
        .background(SwipeBackEnabler())
    }

    private func content(_ v: Video) -> some View {
        let edit = true   // 都是自己手机上的录像
        let table = model.table
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero(v).id("top")
                        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 130 } action: { heroGone = $0 }
                    if let table, !table.rows.isEmpty, let name = model.mainVideo(v) {
                        if name == DeviceJobs.fullName {
                            FullTimeline(spans: model.fullSpans(table), player: model.player(v, name),
                                         fallbackDuration: model.mainDuration(name),
                                         adjust: { editing = RallyEditStart(row: table.rows[$0]) },
                                         missed: { at, lo, hi in editing = RallyEditStart(missedAt: at, after: lo, before: hi) })
                                .padding(.horizontal, 16).padding(.top, 10)
                        } else {
                            RallyTimeline(spans: model.timelineSpans(table, video: name), player: model.player(v, name),
                                          fallbackDuration: model.mainDuration(name))
                                .padding(.horizontal, 16).padding(.top, 4)
                        }
                    }
                    RefinishBar(id: v.id).padding(.horizontal, 16).padding(.top, 14)
                    titleBlock(v).id("title")
                    if !v.has(DeviceJobs.fullName) && jobs.job(v.id)?.state == .done { attachOriginal(v) }
                    tab(v, edit: edit, table: table)
                        .environmentObject(model)
                        .id(model.tab)
                        .transition(still ? .opacity : .asymmetric(insertion: .offset(x: forward ? 40 : -40).combined(with: .opacity), removal: .opacity))
                        .padding(.horizontal, 16).padding(.top, 14)
                }
                .padding(.bottom, 24)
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
            .collapsesOnScroll($collapsed)
            .nightTopTitle(shown: titleGone) { smallTitle(v, table) { withAnimation { proxy.scrollTo("top", anchor: .top) } } }
            .nightGlassBar {
                NightTabBar(items: Self.tabs.map { .init(id: $0.0, label: $0.1, icon: Self.icons[$0.0] ?? "circle") },
                            selection: model.tab, collapsed: $collapsed, select: { pick($0, proxy) }, back: { dismiss() }, more: { manage = .menu })
            }
            .overlay(alignment: .bottomTrailing) {
                if heroGone, !miniClosed, let name = model.mainVideo(v) {
                    MiniPlayer(player: model.player(v, name),
                               expand: { withAnimation { proxy.scrollTo("top", anchor: .top) } },
                               close: { withAnimation(.smooth(duration: 0.3)) { miniClosed = true } })
                        .padding(.trailing, 12)
                        .padding(.bottom, collapsed ? 4 : 68)   // 底栏收起时右下角空着，小窗落下来
                        .transition(still ? .opacity : .scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.3), value: heroGone)
            // 点了某一拍：看得见大视频就在上面放；滚下来了就在小窗里放，页面不动
            .onChange(of: model.seekTick) { _, _ in if heroGone { withAnimation(.smooth(duration: 0.3)) { miniClosed = false } } }
            .onChange(of: heroGone) { _, gone in if !gone { miniClosed = false } }
        }
        .sheet(item: $manage) { start in
            NightManageSheet(video: v, start: start)
                .environmentObject(model).environmentObject(store).environmentObject(jobs)
        }
        .navigationDestination(isPresented: $labelling) {
            NightRallyLabelView(video: v).environmentObject(model)
        }
        .navigationDestination(item: $editing) { start in
            RallyEditView(video: v, start: start).environmentObject(model)
        }
        .task(id: v.results.map { "\($0.name):\($0.size ?? 0)" }.joined()) {
            if !chosen {
                chosen = true
                model.tab = .overview
                if let t = DemoData.arg("-demoTab").flatMap(ResultModel.Tab.init(rawValue:)), Self.tabs.contains(where: { $0.0 == t }) { model.tab = t }
                await model.load(v, canEdit: edit)
                if DemoData.arg("-demoSheet") == "manage" { manage = .menu }
                if DemoData.arg("-demoSheet") == "names" { manage = .names }
                if DemoData.arg("-demoSheet") == "label" { labelling = true }
                if DemoData.arg("-demoSheet") == "edit", let t = model.table, let r = t.rows.first(where: { !$0.deadBall }) {
                    editing = RallyEditStart(row: r)
                }
                return
            }
            await model.load(v, canEdit: edit)
        }
        .onDisappear {
            if !labelling && editing == nil { model.pauseAll() }   // 改过的不自动重算，等人点「更新统计」
        }
    }

    // MARK: pieces

    /// Analysed before the app kept full.mp4: pick the original again to see the whole recording and fix rallies.
    /// One line; what it is for is told when it is tapped.
    private func attachOriginal(_ v: Video) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let f = jobs.attaching[v.id] {
                ProgressView(value: f) { Text("正在存全程视频 \(Int(f * 100))%").font(.ui(size: 13)).foregroundStyle(Night.secondary) }
                    .tint(Night.accent)
            } else {
                Button { askOriginal = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "film").font(.ui(size: 14)).foregroundStyle(Night.secondary)
                        Text("没留原录像，看不了全程").font(.ui(size: 13)).foregroundStyle(Night.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 8)
                        Text("补上").font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.tint)
                        NightChevron()
                    }
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .background(Night.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if let e = jobs.attachError[v.id] { Text(e).font(.footnote).foregroundStyle(Night.red) }
        }
        .padding(.horizontal, 16).padding(.top, 12)
        .alert("这段是旧版本分析的，App 里没留原录像", isPresented: $askOriginal) {
            Button("从相册选原录像") { pickOriginal = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("从相册再选一次同一段录像，就能在上面看全程、调回合的开始和结束。App 会另存一份 720p 的（每 10 分钟约 150 MB）。")
        }
        .photosPicker(isPresented: $pickOriginal, selection: $originalPick, matching: .videos, preferredItemEncoding: .current)
        .onChange(of: originalPick) { _, item in
            guard let item else { return }
            originalPick = nil
            Task {
                guard let movie = try? await item.loadTransferable(type: OriginalMovie.self) else { return }
                await jobs.attachOriginal(v.id, clip: PickedClip(url: movie.url, filename: movie.filename, title: ""))
                model.resetPlayers()
                await store.refresh()
            }
        }
    }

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
                    } else { Night.surface2.overlay(Image(systemName: "video").font(.ui(size: 30)).foregroundStyle(Night.dim)) }
                }
                .clipped()
        }
    }

    private func titleBlock(_ v: Video) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(v.displayTitle).font(.ui(size: 24, weight: .bold)).foregroundStyle(Night.text).lineLimit(2)
            Text(metaLine(v)).font(.ui(size: 13)).foregroundStyle(Night.secondary)
        }
        .padding(.horizontal, 16).padding(.top, 18)
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 96 } action: { titleGone = $0 }
    }

    /// 顶上滑进来的小标题：名字和比分，点一下回到视频。
    private func smallTitle(_ v: Video, _ t: RallyTable?, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 10) {
                Text(v.displayTitle).font(.ui(size: 15, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1)
                if let t, t.judged > 0 {
                    HStack(spacing: 0) {
                        Text("\(t.sides["near"] ?? 0)").foregroundStyle(Night.near)
                        Text(" : ").foregroundStyle(Night.secondary)
                        Text("\(t.sides["far"] ?? 0)").foregroundStyle(Night.far)
                    }
                    .font(Night.num(15)).fixedSize()
                    if t.judged < t.total {
                        Text("已判 \(t.judged)/\(t.total)").font(.ui(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Night.secondary).fixedSize()
                    }
                }
            }
            .padding(.horizontal, 18).frame(minHeight: 44)
            .contentShape(Capsule())
            .nightGlass(in: Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 40)
        .accessibilityHint("回到视频")
    }

    /// 换标签。已经滚到视频下面时，新标签从它的开头看起，不停在上一个标签滚到的地方。
    private func pick(_ t: ResultModel.Tab, _ proxy: ScrollViewProxy) {
        guard t != model.tab else { return }
        let order = Self.tabs.map(\.0)
        forward = (order.firstIndex(of: t) ?? 0) > (order.firstIndex(of: model.tab) ?? 0)
        if titleGone { proxy.scrollTo("title", anchor: .top) }
        withAnimation(.smooth(duration: 0.3)) { model.tab = t }
    }

    private func metaLine(_ v: Video) -> String {
        var parts = [Fmt.short(v.shotAt), L10n.singles(!v.isDoubles)]
        if let d = v.meta?["duration"].double { parts.append(Fmt.dur(d)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func tab(_ v: Video, edit: Bool, table: RallyTable?) -> some View {
        switch model.tab {
        case .strokes: NightStrokesTab(video: v)
        case .cards: NightCardsTab(video: v)
        case .review: ReviewTab(video: v, edit: edit)
        default: NightOverview(video: v, edit: edit, table: table, label: { labelling = true }, names: { manage = .names })
        }
    }

}

/// 回合起止、谁赢或名字改过、还没算进统计时出现：都改完了点「更新统计」，一次算完。算的时候显示算到哪一步，别的照常能用。
struct RefinishBar: View {
    let id: String
    @EnvironmentObject var jobs: DeviceJobs

    var body: some View {
        if jobs.refinishing == id {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small).tint(Night.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在更新统计，可以接着用别的").font(.ui(size: 14, weight: .semibold)).foregroundStyle(Night.text)
                    Text(jobs.refinishStatus[id] ?? "").font(.ui(size: 13).monospacedDigit()).foregroundStyle(Night.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .modifier(Card())
        } else if jobs.job(id)?.needsRefinish == true, jobs.canRefinish(id) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("改动还没算进统计").font(.ui(size: 14, weight: .semibold)).foregroundStyle(Night.text)
                    Text("都改完了再点，一次算完").font(.ui(size: 13)).foregroundStyle(Night.secondary)
                }
                Spacer(minLength: 4)
                Button("更新统计") { Task { await jobs.refinish(id) } }
                    .font(.ui(size: 14, weight: .bold)).foregroundStyle(Night.onAccent)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .background(Night.accent, in: Capsule())
                    .opacity(jobs.refinishing == nil ? 1 : 0.4).disabled(jobs.refinishing != nil)   // 另一段正在算
            }
            .modifier(Card())
        }
    }

    private struct Card: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Night.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

extension ResultModel {
    /// 顶部播放器放哪个视频。手机上分析的只有剪出来的回合视频；Mac 分析的结果有带轨迹和骨架的全程视频。
    func mainVideo(_ v: Video) -> String? {
        [DeviceJobs.fullName, "combined.mp4", "skeleton.mp4", "rallies.mp4", "longest.mp4"].first(where: v.has)
    }

    /// 录像里的第 t 秒在这个视频里是第几秒。回合视频只留了回合（RallyCut.plan 剪的），所以要按同样的剪法换算；
    /// 落在两段之间的时间算到下一段的开头。全程视频不用换。
    func videoTime(_ name: String, _ t: Double) -> Double {
        guard let clips = cutClips(name) else { return max(0, t) }
        var at = 0.0
        for c in clips {
            if t < c.startS { return at }
            if t <= c.endS { return at + (t - c.startS) }
            at += c.durationS
        }
        return max(0, at - 0.05)
    }

    /// 回合视频是由录像里的哪几段接起来的；全程视频返回 nil。
    /// 剪的时候记在 cut.json 里（回合就是得失分表的回合）；更早的结果没有这个文件，是按跑动分的回合剪的。
    func cutClips(_ name: String) -> [RallyCut.Clip]? {
        guard name == "rallies.mp4" || name == "longest.mp4" else { return nil }
        func spans(_ rows: [JSONValue], _ pair: (JSONValue) -> (Double?, Double?)) -> [(Double, Double)] {
            rows.compactMap { r in
                let (a, b) = pair(r)
                guard let a, let b else { return nil }
                return (a, b)
            }
        }
        var all = spans(movement?["rallies"].array ?? []) { ($0["start_s"].double, $0["end_s"].double) }
        var post = RallyCut.postS
        var duration = movement?["duration_s"].double
        if let c = cut, c["schema"].string == "badminton.cut/1" {
            all = spans(c["rallies"].array) { r in
                let p = r.array
                return p.count == 2 ? (p[0].double, p[1].double) : (nil, nil)
            }
            post = c["post_s"].double ?? RallyCut.postS
            duration = c["duration_s"].double
        }
        if name == "longest.mp4" {
            let idx = RallyCut.longest(all, top: RallyCut.top)
            return RallyCut.plan(idx.map { all[$0] }, durationS: duration, postS: post, numbers: idx.map { $0 + 1 })
        }
        return RallyCut.plan(all, durationS: duration, postS: post)
    }

    /// 这个回合在顶部的视频里放不放得出来（旧结果的回合视频是按跑动剪的，有的回合整个被剪掉了）。
    func inMainVideo(_ name: String, _ t: Double) -> Bool {
        guard let clips = cutClips(name) else { return true }
        return clips.contains { $0.startS <= t && t <= $0.endS }
    }

    /// 从录像里的第 t 秒开始放顶部的视频，页面滚回顶部。
    func playMain(_ v: Video, at t: Double) {
        guard let name = mainVideo(v) else { return }
        let p = player(v, name)
        p.seek(to: CMTime(seconds: videoTime(name, t), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        p.play()
        seekTick += 1
    }
}

/// 回合条（补标回合页用）：一格一个回合，宽度按拍数，颜色是谁赢了（淡金 = 近端，雾蓝 = 远端，灰 = 没判）。
/// 结果页顶部用的是按时间排、带竖线的 RallyTimeline。
struct RallyStrip: View {
    let table: RallyTable
    var height: CGFloat = 28
    var legend = true
    var current: Int? = nil
    let tap: (RallyTable.Row) -> Void

    private var rows: [RallyTable.Row] { table.rows.filter { !$0.deadBall } }

    static func color(_ r: RallyTable.Row) -> Color {
        if r.isLet { return Night.dim }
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
                    dot(Night.near, "近端赢")
                    dot(Night.far, "远端赢")
                    if table.lets > 0 { dot(Night.dim, "无效") }
                }
                .font(.ui(size: 13)).foregroundStyle(Night.secondary)
            }
        }
    }

    private func dot(_ c: Color, _ t: LocalizedStringKey) -> some View {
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
    private func name(_ id: String) -> String { who[id] ?? L10n.player(id) }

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
        let clashN = edit ? model.serveClashes(t).count : 0
        return VStack(spacing: 14) {
            HStack(alignment: .center) {
                sideBlock("近端", sideNames(t, "near"), Night.near, .leading)
                VStack(spacing: 2) {
                    HStack(spacing: 0) {
                        Text("\(t.sides["near"] ?? 0)").foregroundStyle(Night.near)
                        Text(" : ").foregroundStyle(Night.dim)
                        Text("\(t.sides["far"] ?? 0)").foregroundStyle(Night.far)
                    }
                    .font(Night.num(44)).fixedSize()
                    // 没判完的时候说清楚，免得把它当成最终比分
                    if t.judged < t.total {
                        Text("已判 \(t.judged)/\(t.total)").font(.ui(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(Night.soft)
                            .padding(.horizontal, 10).padding(.vertical, 3).background(Night.chip, in: Capsule()).fixedSize()
                    }
                }
                sideBlock("远端", sideNames(t, "far"), Night.far, .trailing)
            }
            Rectangle().fill(Night.line).frame(height: 1)
            HStack {
                Text(t.judged < t.total ? "不是最终比分" : "\(t.total) 个回合都判出来了")
                    .font(.ui(size: 13)).foregroundStyle(Night.secondary)
                Spacer()
                if edit && t.judged < t.total {
                    Button("补标剩下的 \(t.total - t.judged) 个", action: label)
                        .font(.ui(size: 14, weight: .semibold)).foregroundStyle(Night.tint)
                        .frame(minHeight: 44)
                } else if edit && clashN > 0 {
                    Button("\(clashN) 个和发球对不上", action: label).font(.ui(size: 14, weight: .semibold)).foregroundStyle(Night.red).frame(minHeight: 44)
                } else if edit {
                    Button("改判", action: label).font(.ui(size: 14, weight: .semibold)).foregroundStyle(Night.tint).frame(minHeight: 44)
                }
            }
        }
        .nightCard(padding: 16)
    }

    private func sideBlock(_ title: LocalizedStringKey, _ names: [String], _ color: Color, _ align: HorizontalAlignment) -> some View {
        VStack(alignment: align, spacing: 3) {
            Text(title).font(.ui(size: 13, weight: .semibold)).foregroundStyle(color)
            ForEach(names, id: \.self) { Text($0).font(.ui(size: 15, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1) }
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
            Text("跑动").font(.ui(size: 18, weight: .bold)).foregroundStyle(Night.text)
            ForEach(players.indices, id: \.self) { i in
                let p = players[i]
                let id = p["id"].string ?? "?"
                let d = p["distance_m"].double ?? 0
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(name(id)).font(.ui(size: 15, weight: .semibold)).foregroundStyle(Night.text)
                        Spacer()
                        Text("\(Int(d.rounded()))").font(Night.num(20)).foregroundStyle(Night.text)
                        Text("米").font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.secondary)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Night.track)
                            Capsule().fill(Night.side(p["side"].string)).frame(width: max(8, g.size.width * d / most))
                        }
                    }
                    .frame(height: 8)
                    Text("平均 \(Fmt.num(p["mean_speed_mps"].double, 1)) 米/秒 · 最快 \(Fmt.num(p["max_speed_mps"].double, 1)) 米/秒")
                        .font(.ui(size: 13)).foregroundStyle(Night.secondary)
                }
            }
        }
        .nightCard(padding: 16)
    }

    private func points(_ t: RallyTable) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("得失分").font(.ui(size: 18, weight: .bold)).foregroundStyle(Night.text).padding(.bottom, 8)
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 0) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach([String(localized: "制胜球"), String(localized: "主动失误"), String(localized: "受迫失误")], id: \.self) {
                        Text($0).font(.ui(size: 13)).foregroundStyle(Night.secondary)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .trailing)
                    }
                }
                ForEach(t.players.indices, id: \.self) { i in
                    let p = t.players[i]
                    Rectangle().fill(Night.line).frame(height: 1)
                    GridRow {
                        HStack(spacing: 8) {
                            Circle().fill(Night.side(p.side)).frame(width: 8, height: 8)
                            Text(name(p.id)).font(.ui(size: 15, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        cell(p.winners, Night.text)
                        cell(p.unforced, p.unforced >= 3 ? Night.red : Night.text)
                        cell(p.forced, Night.text)
                    }
                }
            }
            Text("只算判出谁赢的 \(t.judged) 个回合。").font(.ui(size: 13)).foregroundStyle(Night.secondary).padding(.top, 8)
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
                Text("球员名字").font(.ui(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                Text(L10n.list(list)).font(.ui(size: 13)).foregroundStyle(Night.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if edit { Button("改名字", action: names).buttonStyle(NightOutlineButtonStyle()) }
        }
        .nightCard(padding: 16, radius: 20)
    }
}
