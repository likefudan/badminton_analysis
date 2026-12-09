import SwiftUI

/// 处理: the analysis steps and times, 「重跑后处理」, 「重新分析」, rename, court calibration pictures, delete.
/// Everything is on this phone.
struct ProcessTab: View {
    let video: Video
    @EnvironmentObject var model: ResultModel
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var confirmDelete = false
    @State private var redoing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepsView(video: video).card()
            if jobs.canRefinish(video.id) {
                Button(jobs.refinishing == video.id ? "正在重跑后处理…" : "重跑后处理") {
                    Task { await jobs.refinish(video.id) }
                }
                .buttonStyle(.soft)
                .controlSize(.small)
                .disabled(jobs.refinishing != nil)
                Text("用手机里留着的逐帧结果重算卡片、统计、击球和得失分（新名字、手动标的回合胜负都会用上），不用原片；视频、截图和 AI 报告不动。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("这台手机上没有这段录像的逐帧结果了（只留最近的），不能重跑后处理；可以重新分析。").font(.footnote).foregroundStyle(.secondary)
            }
            if let s = jobs.refinishStatus[video.id] { Text(s).font(.footnote) }
            Button("重新分析（改单/双打、画分析区域）") { redoing = true }
                .buttonStyle(.soft)
                .controlSize(.small)
                .disabled(jobs.items.contains { $0.redoOf == video.id })
                .sheet(isPresented: $redoing) { RedoSheet(video: video) }
            if jobs.items.contains(where: { $0.redoOf == video.id }) {
                Text("正在重新分析，进度在录像列表最上面；分析完会换成新结果。").font(.footnote).foregroundStyle(.secondary)
            }

            if renaming {
                HStack {
                    TextField(video.filename, text: $newTitle).textFieldStyle(.roundedBorder)
                    Button("保存") { jobs.rename(video.id, title: newTitle); renaming = false }.buttonStyle(.soft)
                }
            } else {
                Button("改标题") { newTitle = video.title ?? ""; renaming = true }.font(.subheadline)
            }

            ForEach(courtPictures, id: \.0.name) { r, title in
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.headline)
                    ZoomableResultImage(videoId: video.id, name: r.name, size: r.size)
                }
                .card(padding: 12)
            }

            Button(role: .destructive) { confirmDelete = true } label: { Text("删除这段录像") }
                .buttonStyle(.soft(.red))
                .padding(.top, 12)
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
    }

    private var courtPictures: [(ResultFile, String)] {
        video.results.compactMap { r in
            if r.name == "court.png" || r.name == "court.jpg" { return (r, "球场标定（绿线应该压在白线上）") }
            if r.name == "court.rejected.png" || r.name == "court.rejected.jpg" { return (r, "自动标定找到的最好结果（红线，没有采用）") }
            return nil
        }
    }
}

/// The steps of the finished analysis and how long each took.
struct StepsView: View {
    let video: Video

    static let icon = ["done": "✓", "running": "●", "pending": "○", "skipped": "–", "failed": "✕"]

    var body: some View {
        if let p = video.job?.progress, let steps = p.steps {
            VStack(alignment: .leading, spacing: 6) {
                let total = steps.reduce(0) { $0 + ($1.seconds ?? 0) }
                Text("分析用时 " + Fmt.dur(total) + (p.videoSeconds.map { "（录像 \(Fmt.dur($0))）" } ?? "")).font(.footnote).foregroundStyle(.secondary)
                ForEach(steps, id: \.self) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(Self.icon[s.status] ?? "○").frame(width: 16)
                                .foregroundStyle(s.status == "failed" ? .red : s.status == "done" ? .green : .secondary)
                            Text(s.label)
                            Spacer()
                            Text(s.status == "skipped" ? "跳过" : s.seconds.map { Fmt.dur($0) } ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        if let d = s.detail, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).padding(.leading, 22) }
                    }
                }
            }
        }
    }
}
