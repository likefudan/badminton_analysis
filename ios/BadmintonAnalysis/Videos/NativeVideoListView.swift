import SwiftUI

// 「苹果原生」风格的录像列表（设置 › 界面风格 选「苹果原生」时用；两种风格都保留）。

struct NativeVideoListView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var uploads: UploadManager
    @State private var filter = "all"
    @State private var showUpload = DemoData.arg("-demoSheet") == "upload"
    @State private var path: [String] = DemoData.arg("-demoOpen").map { [$0] } ?? []

    private var me: Me? { app.me }

    private func isMine(_ v: Video) -> Bool { me?.owns(v) == true }

    private var filters: [(String, String, (Video) -> Bool)] {
        [
            ("all", "全部", { _ in true }),
            ("busy", "进行中", { !$0.isUploaded || $0.isBusy }),
            ("done", "已完成", { $0.isDone }),
            ("failed", "失败", { $0.isFailed }),
            ("others", me?.isOwner == true ? "别人传的" : "我传的", { v in me?.isOwner == true ? v.uploader?.isEmpty == false : isMine(v) }),
        ]
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                AnalysisJobsSection()
                if !uploads.items.isEmpty {
                    Section("这台手机在传的") {
                        ForEach(uploads.items) { NativeUploadRow(item: $0) }
                        if uploads.items.contains(where: { !$0.active }) {
                            Button("清掉已完成和失败的") { uploads.clearFinished() }.font(.footnote)
                        }
                    }
                }
                if store.videos.count > 1 {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(filters, id: \.0) { key, label, test in
                                    let n = store.videos.filter(test).count
                                    if key == "all" || n > 0 {
                                        Button { filter = key } label: { Text("\(label) \(n)") }
                                            .buttonStyle(.bordered)
                                            .tint(filter == key ? .accentColor : .secondary)
                                            .controlSize(.small)
                                    }
                                }
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
                Section {
                    let test = filters.first { $0.0 == filter }?.2 ?? { _ in true }
                    let shown = store.videos.filter(test)
                    if !store.loaded && store.error == nil {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if store.videos.isEmpty {
                        Text(me?.canStartAnalysis == true ? "还没有录像。点右上角的「分析」，在这台手机上分析，或者上传给家里的 Mac。" : "还没有录像。")
                            .foregroundStyle(.secondary)
                    } else if shown.isEmpty {
                        Text("这一类里没有录像").foregroundStyle(.secondary)
                    }
                    ForEach(shown) { v in
                        NavigationLink(value: v.id) { NativeVideoRow(video: v, mine: isMine(v)) }
                    }
                } footer: {
                    if let e = store.error { Text("读取失败：" + e).foregroundStyle(.red) }
                    else if let line = nodeLine { Text(line) }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("我的录像")
            .navigationDestination(for: String.self) { ResultView(videoId: $0) }
            .refreshable { await store.refresh() }
            .toolbar {
                if me?.canStartAnalysis == true {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showUpload = true } label: { Label("分析", systemImage: "plus") }
                    }
                }
            }
            .sheet(isPresented: $showUpload) { UploadSheet(macAllowed: me?.canUpload == true).environmentObject(uploads).environmentObject(DeviceJobs.shared) }
            .task { await store.refresh() }
        }
    }

    private var nodeLine: String? {
        guard me?.canUpload == true, let n = store.node else { return nil }
        if store.nodeOnline { return me?.isOwner == true ? "家里的 Mac 在线（\(n.name)），传完的录像会自动处理" : "Mac 在线，传完的录像会自动处理" }
        return "Mac 现在离线，上线后自动继续"
    }
}

struct NativeVideoRow: View {
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var uploads: UploadManager
    let video: Video
    let mine: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottom) {
                if let cover = video.coverName {
                    RemoteImage(videoId: video.id, name: cover, size: video.result(cover)?.size, contentMode: .fill)
                } else {
                    Color.secondary.opacity(0.15).overlay(
                        Text(!video.isUploaded ? "上传中" : video.isBusy ? "等待处理" : "没有封面").font(.caption2).foregroundStyle(.secondary))
                }
                if let p = video.overallProgress {
                    ProgressView(value: p).progressViewStyle(.linear).tint(.green)
                }
            }
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .topTrailing) {
                if let d = video.meta?["duration"].double {
                    Text(Fmt.clock(d)).font(.caption2.monospacedDigit()).padding(.horizontal, 3)
                        .background(.black.opacity(0.6)).foregroundStyle(.white).clipShape(RoundedRectangle(cornerRadius: 3)).padding(2)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(video.displayTitle).font(.body.weight(.medium)).lineLimit(1)
                Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                let badge = store.badge(video, uploading: uploading)
                Text(badge.1).font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(color(badge.0).opacity(0.15)).foregroundStyle(color(badge.0)).clipShape(Capsule())
            }
        }
    }

    private var uploading: Bool { uploads.items.contains { $0.videoId == video.id && $0.active } }

    private var sub: String {
        var parts = [Fmt.short(video.shotAt), video.isDoubles ? "双打" : "单打", Fmt.bytes(video.size)]
        if let u = video.uploader, !u.isEmpty { parts.append(mine ? "我传的" : String(u.split(separator: "@").first ?? "") + " 传的") }
        return parts.joined(separator: " · ")
    }

    private func color(_ t: VideoStore.Tone) -> Color {
        switch t {
        case .busy: return .blue
        case .done: return .green
        case .failed: return .red
        case .warn: return .orange
        case .plain: return .secondary
        }
    }
}

struct NativeUploadRow: View {
    @EnvironmentObject var uploads: UploadManager
    let item: UploadManager.Item

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(item.title.isEmpty ? item.filename : item.title).lineLimit(1)
                Spacer()
                Text(Fmt.bytes(item.size)).font(.caption).foregroundStyle(.secondary)
            }
            switch item.state {
            case .preparing:
                Text(item.note.isEmpty ? "准备中…" : item.note).font(.caption).foregroundStyle(.secondary)
            case .uploading, .completing:
                ProgressView(value: uploads.progress(item))
                Text(item.state == .completing ? "合并文件…" : "已传 \(Int(uploads.progress(item) * 100))% · 锁屏或切到别的 App 也会继续")
                    .font(.caption).foregroundStyle(.secondary)
            case .done:
                Text("传完了，已经排队等 Mac 处理").font(.caption).foregroundStyle(.green)
            case .failed:
                Text(item.error ?? "失败").font(.caption).foregroundStyle(.red)
            }
        }
        .swipeActions {
            if item.active || item.state == .failed {
                Button("取消", role: .destructive) { Task { await uploads.cancel(item.id) } }
            }
            if item.state == .failed && item.videoId != nil {
                Button("重试") { uploads.retry(item.id) }.tint(.blue)
            }
        }
    }
}
