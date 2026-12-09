import SwiftUI

/// One recording being analysed on this phone, in the video list (both styles).
struct AnalysisJobRow: View {
    @EnvironmentObject var jobs: DeviceJobs
    @EnvironmentObject var app: AppState
    let job: DeviceJobs.Job
    @State private var confirmMac = false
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
            case .running, .uploading, .paused:
                ProgressView(value: job.overall).tint(job.state == .paused ? .orange : Theme.accent)
                Text(statusLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let n = job.note { Text(n).font(.caption).foregroundStyle(.orange).lineLimit(3) }
            case .done:
                Text("分析完了，结果已上传").font(.caption).foregroundStyle(.green)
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
                if job.state != .done && job.state != .uploading && app.me?.canUpload == true {
                    Button("交给 Mac") { confirmMac = true }.buttonStyle(.bordered)
                }
                if job.state != .running && job.state != .uploading {
                    Button(job.state == .done ? "清掉" : "删除", role: .destructive) {
                        if job.state == .done { Task { await jobs.remove(job.id) } } else { confirmRemove = true }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.small)
        }
        .sheet(isPresented: $placingCourt) {
            ManualCourtView(dir: jobs.dir(job), stem: (job.filename as NSString).deletingPathExtension) { jobs.courtPlaced(job.id) }
        }
        .confirmationDialog("改成交给 Mac 分析？", isPresented: $confirmMac, titleVisibility: .visible) {
            Button("上传原片给 Mac") { Task { await jobs.sendToMac(job.id) } }
        } message: {
            Text("手机上的分析会停下，原片上传到 Mac 排队处理（4K60 每分钟约 600 MB）。")
        }
        .confirmationDialog("删除这次手机分析？", isPresented: $confirmRemove, titleVisibility: .visible) {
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

/// The 「这台手机在分析的」 block for the 球场绿 list.
struct AnalysisJobsCard: View {
    @EnvironmentObject var jobs: DeviceJobs

    var body: some View {
        if !jobs.items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("这台手机在分析的").font(.headline)
                    Spacer()
                    if jobs.items.contains(where: { $0.state == .done }) {
                        Button("清掉完成的") { jobs.clearFinished() }.font(.footnote)
                    }
                }
                ForEach(jobs.items) { job in
                    AnalysisJobRow(job: job)
                    if job.id != jobs.items.last?.id { Divider() }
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
        if !jobs.items.isEmpty {
            Section("这台手机在分析的") {
                ForEach(jobs.items) { AnalysisJobRow(job: $0) }
                if jobs.items.contains(where: { $0.state == .done }) {
                    Button("清掉完成的") { jobs.clearFinished() }.font(.footnote)
                }
            }
        }
    }
}
