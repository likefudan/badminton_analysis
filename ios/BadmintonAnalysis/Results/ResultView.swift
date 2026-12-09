import SwiftUI

/// One video's results: the website's six tabs (数据概览 · 逐拍分析 · 跑位分析 · AI 报告 · 视频 · 处理).
struct ResultView: View {
    let videoId: String
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @StateObject private var model: ResultModel
    @State private var chosen = false

    init(videoId: String) {
        self.videoId = videoId
        _model = StateObject(wrappedValue: ResultModel(videoId: videoId))
    }

    private var video: Video? { store.video(videoId) }

    /// Owner, or a 「能用 Mac 分析」 member on their own clip: may rename, rerun, delete, name players.
    private func canEdit(_ v: Video) -> Bool {
        guard let me = app.me else { return false }
        if me.isOwner { return true }
        return me.owns(v)
    }

    var body: some View {
        Group {
            if let v = video {
                content(v)
            } else if store.loaded {
                ContentUnavailableView("找不到这段录像", systemImage: "video.slash", description: Text("可能已经删除"))
            } else {
                ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.pauseAll() }
    }

    private func content(_ v: Video) -> some View {
        let edit = canEdit(v)
        let tabs = ResultModel.Tab.allCases.filter { $0 != .process || edit }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                header(v)
                Section {
                    Group {
                        switch model.tab {
                        case .overview: OverviewTab(video: v, edit: edit)
                        case .strokes: StrokesTab(video: v)
                        case .cards: CardsTab(video: v)
                        case .review: ReviewTab(video: v, edit: edit)
                        case .videos: VideosTab(video: v)
                        case .process: ProcessTab(video: v)
                        }
                    }
                    .environmentObject(model)
                    .padding(.horizontal)
                    .padding(.vertical, 14)
                } header: {
                    TabStrip(tabs: tabs, selection: $model.tab)
                }
            }
        }
        .background(Theme.page)
        .refreshable { await store.refresh(); await model.load(v, canEdit: edit) }
        .navigationTitle(v.displayTitle)
        .task(id: v.results.map { "\($0.name):\($0.size ?? 0)" }.joined()) {
            if !chosen {
                chosen = true
                // Still processing or failed: show 处理 first; results ready: show the overview.
                model.tab = (v.isDone || !edit) ? .overview : .process
                if let t = DemoData.arg("-demoTab").flatMap(ResultModel.Tab.init(rawValue:)) { model.tab = t }
            }
            await model.load(v, canEdit: edit)
        }
        .onChange(of: model.tab) { _, t in if t != .videos { model.pauseAll() } }
    }

    @ViewBuilder
    private func header(_ v: Video) -> some View {
        if Theme.isCourt { courtHeader(v) } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(v.displayTitle).font(.title2.bold())
                Text(metaLine(v) + " · " + (v.isDoubles ? "双打" : "单打")).font(.caption).foregroundStyle(.secondary)
                if !v.isDone {
                    Text(store.statusText(v)).font(.footnote).foregroundStyle(v.isFailed ? .red : .secondary)
                }
            }
            .padding(.horizontal).padding(.top, 8).padding(.bottom, 4)
        }
    }

    /// Cover picture with the title over a dark gradient, like a sports app's match card.
    private func courtHeader(_ v: Video) -> some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let cover = v.coverName {
                    RemoteImage(videoId: v.id, name: cover, size: v.result(cover)?.size, contentMode: .fill)
                } else {
                    Theme.heroGradient
                }
            }
            .clipped()
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(v.isDoubles ? "双打" : "单打")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Theme.yellow, in: Capsule())
                            .foregroundStyle(.black.opacity(0.8))
                        if !v.isDone {
                            Text(store.statusText(v)).font(.caption.weight(.semibold))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background((v.isFailed ? Color.red : Color.white).opacity(0.25), in: Capsule())
                                .lineLimit(1)
                        }
                    }
                    Text(v.displayTitle).font(.title2.bold()).lineLimit(2)
                    Text(metaLine(v)).font(.caption).opacity(0.85).lineLimit(2)
                }
                .foregroundStyle(.white)
                .padding(16)
            }
    }

    private func metaLine(_ v: Video) -> String {
        let m = v.meta ?? .null
        var parts: [String] = []
        if v.title?.isEmpty == false { parts.append(v.filename) }
        parts.append(Fmt.short(v.shotAt))
        if let d = m["duration"].double { parts.append(Fmt.dur(d)) }
        if let w = m["width"].int, let h = m["height"].int {
            parts.append("\(w)×\(h)" + (m["fps"].double.map { " \(Int($0.rounded())) 帧" } ?? ""))
        }
        parts.append(Fmt.bytes(v.size))
        if v.options?["region"].truthy == true { parts.append("有分析区域") }
        return parts.joined(separator: " · ")
    }
}

/// Shown in a tab while there is nothing to show yet.
struct WaitingNote: View {
    let video: Video
    var body: some View {
        Text(video.jobStatus == "archived"
             ? "云端只保留最近约 10 GB 的结果，这一段的结果已经清理，Mac 上还有。点「处理」里的「全部重跑」可以重新生成。"
             : "处理完成后，结果会出现在这里。进度在「处理」里。")
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.title3.bold()) }
}

/// A small grid table (header row + rows), like the website's tables.
struct GridTable: View {
    let header: [String]
    let rows: [[String]]
    var warnColumn: ((Int, Int) -> Bool)? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    ForEach(header.indices, id: \.self) { Text(header[$0]).font(.caption.bold()).foregroundStyle(.secondary) }
                }
                Divider()
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(rows[r].indices, id: \.self) { c in
                            Text(rows[r][c]).font(.subheadline.monospacedDigit())
                                .foregroundStyle(warnColumn?(r, c) == true ? .orange : .primary)
                        }
                    }
                }
            }
        }
    }
}

/// The six result tabs as a text tab bar: large labels, an underline under the current one, a plain
/// (opaque) background that stays pinned under the navigation bar. Switching has no glass effect.
struct TabStrip: View {
    let tabs: [ResultModel.Tab]
    @Binding var selection: ResultModel.Tab
    @Namespace private var underline

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    ForEach(tabs) { t in
                        let on = t == selection
                        Button {
                            withAnimation(.snappy(duration: 0.25)) { selection = t }
                        } label: {
                            VStack(spacing: 6) {
                                Text(t.label)
                                    .font(.system(size: 17, weight: on ? .semibold : .regular))
                                    .foregroundStyle(on ? Color.primary : Color.secondary)
                                    .fixedSize()
                                ZStack {
                                    Capsule().fill(Color.clear).frame(height: 3)
                                    if on {
                                        Capsule().fill(Color.accentColor).frame(height: 3)
                                            .matchedGeometryEffect(id: "line", in: underline)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(t)
                    }
                }
                .padding(.horizontal)
                .padding(.top, 10)
            }
            .onChange(of: selection) { _, t in withAnimation { proxy.scrollTo(t, anchor: .center) } }
        }
        .background(Theme.page)
        .overlay(alignment: .bottom) { Divider() }
    }
}
