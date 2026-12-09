import SwiftUI

/// The recordings analysed on this phone (nothing comes from a server).
struct VideoListView: View {
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var jobs: DeviceJobs
    @State private var showAnalyze = false

    var body: some View {
        if Theme.isCourt { court } else { NativeVideoListView() }
    }

    private var court: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Button { showAnalyze = true } label: { Label("分析录像", systemImage: "plus.circle.fill") }
                        .buttonStyle(.primary)
                    AnalysisJobsCard()
                    list
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Theme.page)
            .navigationTitle("我的录像")
            .navigationDestination(for: String.self) { ResultView(videoId: $0) }
            .sheet(isPresented: $showAnalyze) { AnalyzeSheet().environmentObject(jobs) }
        }
    }

    @ViewBuilder
    private var list: some View {
        if store.videos.isEmpty && jobs.unfinished.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "video.badge.plus").font(.system(size: 40)).foregroundStyle(Theme.accent)
                Text("还没有录像").font(.headline)
                Text("点上面的「分析录像」，从相册选一段比赛录像。分析在这台手机上做，录像和结果都只留在手机里。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 40)
        }
        ForEach(store.videos) { v in
            NavigationLink(value: v.id) { VideoRow(video: v) }
                .buttonStyle(.plain)
        }
    }
}

struct VideoRow: View {
    @EnvironmentObject var store: VideoStore
    let video: Video

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(video.displayTitle).font(.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    let badge = store.badge(video)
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
                            Image(systemName: "photo")
                                .font(.system(size: 28))
                            Text("没有封面").font(.subheadline)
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

    private var sub: String { [Fmt.short(video.shotAt), Fmt.bytes(video.size)].joined(separator: " · ") }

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
