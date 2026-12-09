import SwiftUI

// 「苹果原生」风格的录像列表（设置 › 界面风格 选「苹果原生」时用；两种风格都保留）。

struct NativeVideoListView: View {
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var jobs: DeviceJobs
    @State private var showAnalyze = false

    var body: some View {
        NavigationStack {
            List {
                AnalysisJobsSection()
                Section {
                    if store.videos.isEmpty && jobs.unfinished.isEmpty {
                        Text("还没有录像。点右上角的「分析」，从相册选一段比赛录像。分析在这台手机上做，录像和结果都只留在手机里。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.videos) { v in
                        NavigationLink(value: v.id) { NativeVideoRow(video: v) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("我的录像")
            .navigationDestination(for: String.self) { ResultView(videoId: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAnalyze = true } label: { Label("分析", systemImage: "plus") }
                }
            }
            .sheet(isPresented: $showAnalyze) { AnalyzeSheet().environmentObject(jobs) }
        }
    }
}

struct NativeVideoRow: View {
    @EnvironmentObject var store: VideoStore
    let video: Video

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottom) {
                if let cover = video.coverName {
                    RemoteImage(videoId: video.id, name: cover, size: video.result(cover)?.size, contentMode: .fill)
                } else {
                    Color.secondary.opacity(0.15).overlay(
                        Text("没有封面").font(.caption2).foregroundStyle(.secondary))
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
                let badge = store.badge(video)
                Text(badge.1).font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(color(badge.0).opacity(0.15)).foregroundStyle(color(badge.0)).clipShape(Capsule())
            }
        }
    }

    private var sub: String { [Fmt.short(video.shotAt), video.isDoubles ? "双打" : "单打", Fmt.bytes(video.size)].joined(separator: " · ") }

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
