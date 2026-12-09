import SwiftUI

/// One recording being analysed on this phone, in the video list (both styles).
struct AnalysisJobRow: View {
    @EnvironmentObject var jobs: DeviceJobs
    let job: DeviceJobs.Job
    @State private var confirmRemove = false
    @State private var placingCourt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "iphone.gen3").foregroundStyle(.secondary)
                Text(job.displayTitle).lineLimit(1)
                Spacer()
                Text(job.singles ? "单打" : "双打").font(.caption).foregroundStyle(.secondary)
            }
            switch job.state {
            case .queued:
                Text("排队，前面的分析完就开始").font(.caption).foregroundStyle(.secondary)
            case .running, .paused:
                ProgressView(value: job.overall).tint(job.state == .paused ? .orange : Theme.accent)
                Text(statusLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let n = job.note { Text(n).font(.caption).foregroundStyle(.orange).lineLimit(3) }
            case .done, .uploading:
                Text("分析完了").font(.caption).foregroundStyle(.green)
            case .failed:
                Text(job.error ?? "失败").font(.caption).foregroundStyle(.red).lineLimit(4)
            }
            HStack(spacing: 8) {
                Spacer()
                if job.state == .running { Button("暂停") { jobs.pause(job.id) }.buttonStyle(.bordered) }
                if job.needsCourt == true {
                    Button("手动标定") { placingCourt = true }.buttonStyle(.borderedProminent)
                } else if job.state == .paused || job.state == .failed {
                    Button(job.state == .failed ? "重试" : "继续") { jobs.resume(job.id) }.buttonStyle(.bordered)
                }
                if job.state != .running {
                    Button("删除", role: .destructive) { confirmRemove = true }.buttonStyle(.bordered)
                }
            }
            .controlSize(.small)
        }
        .sheet(isPresented: $placingCourt) {
            ManualCourtView(dir: jobs.dir(job), stem: (job.filename as NSString).deletingPathExtension) { jobs.courtPlaced(job.id) }
        }
        .confirmationDialog("删除这次分析？", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("删除", role: .destructive) { Task { await jobs.remove(job.id) } }
        } message: {
            Text("App 里拷的原片和分析到一半的结果都会删掉（相册里的原片不受影响）。")
        }
    }

    private var statusLine: String {
        var s = job.step.label
        if job.state == .paused { s = "暂停在：" + s }
        if !job.detail.isEmpty { s += " · " + job.detail }
        if job.state == .running, let e = job.etaSeconds { s += " · 还要约 \(max(1, Int((e / 60).rounded()))) 分钟" }
        return s
    }
}

extension DeviceJobs {
    /// What the list shows as 「正在分析的」: everything not finished (finished ones are recordings in the list).
    var unfinished: [Job] { items.filter { $0.state != .done }.sorted { $0.order < $1.order } }
}

/// The 「正在分析的」 block for the 球场绿 list.
struct AnalysisJobsCard: View {
    @EnvironmentObject var jobs: DeviceJobs

    var body: some View {
        let list = jobs.unfinished
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("正在分析的").font(.headline)
                ForEach(list) { job in
                    AnalysisJobRow(job: job)
                    if job.id != list.last?.id { Divider() }
                }
            }
            .card()
        }
    }
}

/// The same as a List section for the 苹果原生 list.
struct AnalysisJobsSection: View {
    @EnvironmentObject var jobs: DeviceJobs

    var body: some View {
        let list = jobs.unfinished
        if !list.isEmpty {
            Section("正在分析的") {
                ForEach(list) { AnalysisJobRow(job: $0) }
            }
        }
    }
}
