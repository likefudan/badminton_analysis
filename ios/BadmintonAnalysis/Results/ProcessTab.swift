import SwiftUI

/// 处理: processing steps and times, rerun buttons, rename, court calibration pictures, delete.
struct ProcessTab: View {
    let video: Video
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var model: ResultModel
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var confirmDelete = false
    @ObservedObject private var refinish = DeviceRefinish.shared
    @State private var redoing = false

    private var device: Bool { video.source == "device" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let e = video.job?.error, !e.isEmpty { Text(e).font(.subheadline).foregroundStyle(.red) }
            StepsView(video: video).card()
            if video.isUploaded && !device {
                HStack {
                    if ["failed", "done", "archived"].contains(video.jobStatus ?? "") {
                        Button("全部重跑") { Task { await retry(["fresh": true], "已排队：全部重跑，从模型开始") } }
                    }
                    if video.isDone {
                        Button("重跑后处理") { Task { await retry(["only": "cards"], "已排队：重跑后处理，模型结果、视频和 AI 报告不动") } }
                    }
                    if video.jobStatus != "processing" {
                        Button(video.isDoubles ? "改成单打重跑" : "改成双打重跑") {
                            Task { await retry(["options": ["mode": video.isDoubles ? "singles" : "doubles"]], "已改成\(video.isDoubles ? "单打" : "双打")并重新排队") }
                        }
                    }
                }
                .buttonStyle(.soft)
                .controlSize(.small)
            }
            if device {
                if refinish.has(video.id) {
                    Button(refinish.running == video.id ? "正在重跑后处理…" : "在手机上重跑后处理") {
                        Task { await refinish.run(video); await store.refresh() }
                    }
                    .buttonStyle(.soft)
                    .controlSize(.small)
                    .disabled(refinish.running != nil)
                    Text("用这台手机留着的逐帧结果重算卡片、统计、击球和得失分（新名字、手动标的回合胜负都会用上），不用原片；视频、截图和 AI 报告不动。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let s = refinish.status[video.id] { Text(s).font(.footnote) }
                } else {
                    Text("这段录像是在手机上分析的，云端和 Mac 上都没有原片；这台手机上也没有它的逐帧结果。").font(.footnote).foregroundStyle(.secondary)
                }
                if video.uploader == nil || video.uploader == app.me?.email {
                    Button("在手机上重新分析（改单/双打、画分析区域）") { redoing = true }
                        .buttonStyle(.soft)
                        .controlSize(.small)
                        .disabled(video.isBusy)
                        .sheet(isPresented: $redoing) { RedoSheet(video: video) }
                }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }

            if renaming {
                HStack {
                    TextField(video.filename, text: $newTitle).textFieldStyle(.roundedBorder)
                    Button("保存") { Task { await rename() } }.buttonStyle(.soft)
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
                .confirmationDialog("从云端删除这段录像和它的结果？", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("删除", role: .destructive) { Task { await delete() } }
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

    private func retry(_ body: [String: Any], _ ok: String) async {
        do {
            var b = body
            if let mode = (b["options"] as? [String: Any])?["mode"] {
                // Keep the other options (analysis region etc.), change only the mode — like the website.
                var opts: [String: Any] = [:]
                if let o = video.options, let d = try? JSONEncoder().encode(o),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { opts = obj }
                opts["mode"] = mode
                b["options"] = opts
            }
            try await APIClient.shared.data("/videos/\(video.id)/job/retry", method: "POST", json: b)
            message = ok
        } catch { message = "没有成功：" + error.localizedDescription }
        await store.refresh()
    }

    private func rename() async {
        do {
            try await APIClient.shared.data("/videos/\(video.id)", method: "PATCH", json: ["title": newTitle])
            renaming = false
        } catch { message = "改标题失败：" + error.localizedDescription }
        await store.refresh()
    }

    private func delete() async {
        do {
            try await APIClient.shared.data("/videos/\(video.id)", method: "DELETE")
            model.pauseAll()
            await store.refresh()
            dismiss()
        } catch { message = "删除失败：" + error.localizedDescription }
    }
}

/// The Mac's per-step progress (job.progress.steps), with live elapsed time while processing.
struct StepsView: View {
    let video: Video
    @EnvironmentObject var store: VideoStore

    static let icon = ["done": "✓", "running": "●", "pending": "○", "skipped": "–", "failed": "✕"]

    var body: some View {
        if video.isUploaded, let p = video.job?.progress, let steps = p.steps {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let live = video.jobStatus == "processing"
                let extra = live ? store.sinceReport(video.job) : 0
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary(p, steps, live: live, extra: extra)).font(.footnote).foregroundStyle(.secondary)
                    ForEach(steps, id: \.self) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(Self.icon[s.status] ?? "○").frame(width: 16)
                                    .foregroundStyle(s.status == "failed" ? .red : s.status == "done" ? .green : .secondary)
                                Text(s.label + (s.status == "running" ? s.percent.map { " \(Int($0))%" } ?? "" : ""))
                                Spacer()
                                Text(time(s, extra: extra)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .font(.subheadline)
                            if s.status == "running", let pc = s.percent { ProgressView(value: pc / 100).padding(.leading, 22) }
                            if let d = s.detail, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).padding(.leading, 22) }
                        }
                    }
                }
            }
        }
    }

    private func summary(_ p: JobProgress, _ steps: [Step], live: Bool, extra: Double) -> String {
        if live {
            var s = "已用 \(Fmt.dur((p.elapsedSeconds ?? 0) + extra))"
            if let eta = p.etaSeconds { s += " · 预计还要\(Fmt.about(max(0, eta - extra)))" } else { s += " · 总时间暂时估不出" }
            if extra > 90 { s += " · Mac 已经 \(Fmt.dur(extra))没有消息" }
            return s
        }
        let total = steps.reduce(0) { $0 + ($1.seconds ?? 0) }
        return (video.isFailed ? "失败前用了 " : "处理用时 ") + Fmt.dur(total) + (p.videoSeconds.map { "（录像 \(Fmt.dur($0))）" } ?? "")
    }

    private func time(_ s: Step, extra: Double) -> String {
        switch s.status {
        case "done", "failed": return Fmt.dur(s.seconds ?? 0)
        case "skipped": return "跳过"
        case "running":
            let left = s.etaSeconds.map { Fmt.about(max(0, $0 - extra)).replacingOccurrences(of: "约", with: "约剩") }
            return "已 \(Fmt.dur((s.seconds ?? 0) + extra))" + (left.map { "，" + $0 } ?? "")
        default: return s.estimateSeconds.map { Fmt.about($0) } ?? ""
        }
    }
}
