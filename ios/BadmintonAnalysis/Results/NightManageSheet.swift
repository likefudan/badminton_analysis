import SwiftUI

/// 结果页右上角「…」：这段录像的管理。改标题、球员名字、存视频到相册、重新分析、重算统计、看球场标定、删除。
/// 都只动这台手机上的东西（DeviceJobs）。
struct NightManageSheet: View {
    enum Start: String, Identifiable { case menu, names; var id: String { rawValue } }
    enum Page: Hashable { case names, save, court, timing }

    let video: Video
    @EnvironmentObject var model: ResultModel
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Page]
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var redoing = false
    @State private var confirmDelete = false

    init(video: Video, start: Start = .menu) {
        self.video = video
        _path = State(initialValue: start == .names ? [.names] : [])
    }

    private var redoRunning: Bool { jobs.items.contains { $0.redoOf == video.id } }
    private var files: [(ResultFile, String)] { SaveVideoButton.order.compactMap { name, title in video.result(name).map { ($0, title) } } }
    private var courtPictures: [(ResultFile, String)] {
        video.results.compactMap { r in
            if r.name == "court.png" || r.name == "court.jpg" { return (r, String(localized: "绿线应该压在球场的白线上。压得不准的话，位置和距离都会偏，可以「重新分析」。")) }
            if r.name == "court.rejected.png" || r.name == "court.rejected.jpg" { return (r, String(localized: "自动标定找到的最好结果（红线），没有采用。")) }
            return nil
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.displayTitle).font(.system(size: 24, weight: .bold)).foregroundStyle(Night.text).lineLimit(2)
                        Text(meta).font(.system(size: 13)).foregroundStyle(Night.secondary)
                    }
                    .padding(.horizontal, 4)
                    NightGroup {
                        Button { newTitle = video.title ?? ""; renaming = true } label: { NightRow(icon: "pencil", title: "改标题") }
                        NavigationLink(value: Page.names) {
                            NightRow(icon: "person.2", title: "球员名字", sub: names)
                        }
                    }
                    NightGroup {
                        if !files.isEmpty {
                            NavigationLink(value: Page.save) {
                                NightRow(icon: "square.and.arrow.down", title: "存视频到相册", sub: L10n.list(files.map(\.1)))
                            }
                        }
                        Button { redoing = true } label: {
                            NightRow(icon: "arrow.clockwise", title: "重新分析", sub: redoRunning ? String(localized: "正在重新分析，进度在首页") : String(localized: "改单双打，或者只分析画面的一部分"))
                        }
                        .disabled(redoRunning)
                        if jobs.canRefinish(video.id) {
                            Button { Task { await jobs.refinish(video.id) } } label: {
                                NightRow(icon: "function", title: jobs.refinishing == video.id ? "正在重算…" : "重算统计",
                                         sub: jobs.refinishStatus[video.id] ?? String(localized: "用新名字和你标的回合胜负重算，不用原片")) {
                                    if jobs.refinishing == video.id { ProgressView().tint(Night.secondary) }
                                }
                            }
                            .disabled(jobs.refinishing != nil)
                        }
                        if !courtPictures.isEmpty {
                            NavigationLink(value: Page.court) { NightRow(icon: "viewfinder", title: "看球场标得准不准") }
                        }
                        NavigationLink(value: Page.timing) { NightRow(icon: "timer", title: "分析用了多久") }
                    }
                    NightGroup {
                        Button { confirmDelete = true } label: {
                            NightRow(icon: "trash", title: "删除这段录像", color: Night.red) { EmptyView() }
                        }
                    }
                    Text("删除只删这台手机上的分析结果和回合视频，相册里的原片不受影响。")
                        .font(.system(size: 13)).foregroundStyle(Night.secondary).padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
            }
            .background(Night.bg.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .navigationDestination(for: Page.self) { page in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { content(page) }
                        .padding(16)
                }
                .background(Night.bg.ignoresSafeArea())
                .navigationTitle(title(page))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            }
            .alert("改标题", isPresented: $renaming) {
                TextField(video.filename, text: $newTitle)
                Button("保存") { jobs.rename(video.id, title: newTitle) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("空着就用文件名 \(video.filename)。")
            }
            .sheet(isPresented: $redoing) { RedoSheet(video: video).environmentObject(jobs) }
            .confirmationDialog("删除这段录像的分析结果？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    model.pauseAll()
                    dismiss()
                    Task { await jobs.remove(video.id) }
                }
            } message: {
                Text("结果和回合视频会从这台手机上删掉，不能恢复。相册里的原片不受影响。")
            }
        }
        .preferredColorScheme(.dark)
    }

    private var meta: String {
        let m = video.meta ?? .null
        var parts = [video.filename]
        if let h = m["height"].int { parts.append((h >= 2160 ? "4K" : "\(h)p") + (m["fps"].double.map { String(localized: " \(Int($0.rounded())) 帧") } ?? "")) }
        parts.append(L10n.singles(!video.isDoubles))
        if video.options?["region"].truthy == true { parts.append(String(localized: "有分析区域")) }
        return parts.joined(separator: " · ")
    }

    private var names: String {
        let who = model.names(video)
        return L10n.list((model.movement?["players"].array ?? []).compactMap { $0["id"].string }.map { who[$0] ?? L10n.player($0) })
    }

    private func title(_ page: Page) -> String {
        switch page {
        case .names: return String(localized: "球员名字")
        case .save: return String(localized: "存视频到相册")
        case .court: return String(localized: "球场标定")
        case .timing: return String(localized: "分析用了多久")
        }
    }

    @ViewBuilder
    private func content(_ page: Page) -> some View {
        switch page {
        case .names:
            PlayersBox(video: video, edit: true)
        case .save:
            ForEach(files, id: \.0.name) { r, title in
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                    SaveVideoButton(video: video, file: r)
                }
                .nightCard(padding: 16, radius: 20)
            }
            Text("存的是剪好的回合视频。原片一直在相册里，App 不留。").font(.system(size: 13)).foregroundStyle(Night.secondary)
        case .court:
            ForEach(courtPictures, id: \.0.name) { r, note in
                VStack(alignment: .leading, spacing: 10) {
                    ZoomableResultImage(videoId: video.id, name: r.name, size: r.size)
                    Text(note).font(.system(size: 13)).foregroundStyle(Night.secondary)
                }
                .nightCard(padding: 12, radius: 20)
            }
        case .timing:
            StepsView(video: video).nightCard(padding: 16, radius: 20)
        }
    }
}
