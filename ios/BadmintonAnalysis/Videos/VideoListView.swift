import SwiftUI

struct VideoListView: View {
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
        if Theme.isCourt { court } else { NativeVideoListView() }
    }

    private var court: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if me?.canStartAnalysis == true {
                        Button { showUpload = true } label: { Label("分析录像", systemImage: "plus.circle.fill") }
                            .buttonStyle(.primary)
                    }
                    AnalysisJobsCard()
                    if !uploads.items.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("这台手机在传的").font(.headline)
                                Spacer()
                                if uploads.items.contains(where: { !$0.active }) {
                                    Button("清掉完成的") { uploads.clearFinished() }.font(.footnote)
                                }
                            }
                            ForEach(uploads.items) { item in
                                UploadRow(item: item)
                                if item.id != uploads.items.last?.id { Divider() }
                            }
                        }
                        .card()
                    }
                    if store.videos.count > 1 { chips }
                    list
                    if let e = store.error {
                        Label("读取失败：" + e, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
                    } else if let line = nodeLine {
                        HStack(spacing: 6) {
                            Circle().fill(store.nodeOnline ? Color.green : Color.red).frame(width: 7, height: 7)
                            Text(line)
                        }
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Theme.page)
            .navigationTitle("我的录像")
            .navigationDestination(for: String.self) { ResultView(videoId: $0) }
            .refreshable { await store.refresh() }
            .sheet(isPresented: $showUpload) { UploadSheet(macAllowed: me?.canUpload == true).environmentObject(uploads).environmentObject(DeviceJobs.shared) }
            .task { await store.refresh() }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.0) { key, label, test in
                    let n = store.videos.filter(test).count
                    if key == "all" || n > 0 {
                        let on = filter == key
                        Button { withAnimation(.snappy) { filter = key } } label: {
                            HStack(spacing: 4) {
                                Text(label)
                                Text("\(n)").foregroundStyle(on ? Color.white.opacity(0.75) : Color.secondary)
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .background(on ? Theme.primary : Theme.card, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        let test = filters.first { $0.0 == filter }?.2 ?? { _ in true }
        let shown = store.videos.filter(test)
        if !store.loaded && store.error == nil {
            HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, 40)
        } else if store.videos.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "video.badge.plus").font(.system(size: 40)).foregroundStyle(Theme.accent)
                Text("还没有录像").font(.headline)
                Text(me?.canStartAnalysis == true ? "点上面的「分析录像」，在这台手机上分析，或者上传给家里的 Mac。" : "有人分享录像给你后会出现在这里。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 40)
        } else if shown.isEmpty {
            Text("这一类里没有录像").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 30)
        }
        ForEach(shown) { v in
            NavigationLink(value: v.id) { VideoRow(video: v, mine: isMine(v)) }
                .buttonStyle(.plain)
        }
    }

    private var nodeLine: String? {
        guard me?.canUpload == true, let n = store.node else { return nil }
        if store.nodeOnline { return me?.isOwner == true ? "家里的 Mac 在线（\(n.name)），传完的录像会自动处理" : "Mac 在线，传完的录像会自动处理" }
        return "Mac 现在离线，上线后自动继续"
    }
}

struct VideoRow: View {
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var uploads: UploadManager
    let video: Video
    let mine: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(video.displayTitle).font(.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    let badge = store.badge(video, uploading: uploading)
                    Pill(text: badge.1, color: color(badge.0))
                }
                Text(sub).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(14)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
    }

    private var cover: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let cover = video.coverName {
                    RemoteImage(videoId: video.id, name: cover, size: video.result(cover)?.size, contentMode: .fill)
                } else {
                    ZStack {
                        Theme.heroGradient
                        VStack(spacing: 6) {
                            Image(systemName: !video.isUploaded ? "icloud.and.arrow.up" : video.isBusy ? "hourglass" : "photo")
                                .font(.system(size: 28))
                            Text(!video.isUploaded ? "上传中" : video.isBusy ? "等待处理" : "没有封面").font(.subheadline)
                        }
                        .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                Text(video.isDoubles ? "双打" : "单打")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Theme.yellow, in: Capsule())
                    .foregroundStyle(.black.opacity(0.8))
                    .padding(10)
            }
            .overlay(alignment: .bottomTrailing) {
                if let d = video.meta?["duration"].double {
                    Text(Fmt.clock(d)).font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white).padding(10)
                }
            }
            .overlay(alignment: .bottom) {
                if let p = video.overallProgress {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.black.opacity(0.35))
                            Rectangle().fill(Theme.yellow).frame(width: g.size.width * p)
                        }
                    }
                    .frame(height: 4)
                }
            }
    }

    private var uploading: Bool { uploads.items.contains { $0.videoId == video.id && $0.active } }

    private var sub: String {
        var parts = [Fmt.short(video.shotAt), Fmt.bytes(video.size)]
        if let u = video.uploader, !u.isEmpty { parts.append(mine ? "我传的" : String(u.split(separator: "@").first ?? "") + " 传的") }
        return parts.joined(separator: " · ")
    }

    private func color(_ t: VideoStore.Tone) -> Color {
        switch t {
        case .busy: return .blue
        case .done: return Theme.accent
        case .failed: return .red
        case .warn: return .orange
        case .plain: return .secondary
        }
    }
}

struct UploadRow: View {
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
                ProgressView(value: uploads.progress(item)).tint(Theme.accent)
                Text(item.state == .completing ? "合并文件…" : "已传 \(Int(uploads.progress(item) * 100))% · 锁屏或切到别的 App 也会继续")
                    .font(.caption).foregroundStyle(.secondary)
            case .done:
                Text("传完了，已经排队等 Mac 处理").font(.caption).foregroundStyle(.green)
            case .failed:
                Text(item.error ?? "失败").font(.caption).foregroundStyle(.red)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 8) {
                if item.state == .failed && item.videoId != nil {
                    Button("重试") { uploads.retry(item.id) }.buttonStyle(.soft)
                }
                if item.active || item.state == .failed {
                    Button("取消") { Task { await uploads.cancel(item.id) } }.buttonStyle(.soft(.red))
                }
            }
            .controlSize(.small)
        }
    }
}
