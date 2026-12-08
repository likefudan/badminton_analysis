import Foundation
import SwiftUI

/// The video list (`GET /videos`), refreshed every 3 s while something is uploading or processing,
/// like the website. Notices when a clip finishes processing and posts a local notification.
@MainActor
final class VideoStore: ObservableObject {
    @Published var videos: [Video] = []
    @Published var node: Node?
    @Published var error: String?
    @Published var loaded = false
    /// Server clock minus phone clock, so "seconds since the Mac last reported" is right.
    var clockSkew: TimeInterval = 0

    private var poll: Task<Void, Never>?
    private let api = APIClient.shared

    func video(_ id: String) -> Video? { videos.first { $0.id == id } }

    func refresh() async {
        do {
            let list = try await api.get(VideoList.self, "/videos")
            let before = Dictionary(uniqueKeysWithValues: videos.map { ($0.id, $0.jobStatus) })
            if loaded { announce(list.videos, before: before) }
            videos = list.videos
            node = list.node
            if let now = Fmt.date(list.now) { clockSkew = now.timeIntervalSinceNow }
            error = nil
            loaded = true
            Self.rememberStates(list.videos)
        } catch {
            if (error as? APIError)?.isUnauthorized != true { self.error = error.localizedDescription }
        }
        schedule()
    }

    private func schedule() {
        poll?.cancel()
        guard videos.contains(where: { $0.isBusy || !$0.isUploaded }) || UploadManager.shared.hasActive else { return }
        poll = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if Task.isCancelled { return }
            await self?.refresh()
        }
    }

    func stop() { poll?.cancel() }

    private func announce(_ now: [Video], before: [String: String?]) {
        for v in now {
            guard let was = before[v.id], was != v.jobStatus else { continue }
            if v.jobStatus == "done" { UploadManager.shared.notify(title: "处理完成", body: "\(v.displayTitle) 的分析结果出来了") }
            if v.jobStatus == "failed" { UploadManager.shared.notify(title: "处理失败", body: "\(v.displayTitle)：\(v.job?.error ?? "")") }
        }
    }

    // MARK: background refresh

    /// Job states seen last time, kept across launches for the background check.
    static func rememberStates(_ videos: [Video]) {
        let m = Dictionary(uniqueKeysWithValues: videos.map { ($0.id, $0.jobStatus ?? "") })
        UserDefaults.standard.set(m, forKey: "jobStates")
    }

    /// Called from a background app refresh: tell the user about clips that finished since last time.
    static func backgroundCheck() async {
        guard APIClient.shared.token != nil,
              let list = try? await APIClient.shared.get(VideoList.self, "/videos") else { return }
        let before = UserDefaults.standard.dictionary(forKey: "jobStates") as? [String: String] ?? [:]
        for v in list.videos {
            guard let was = before[v.id], was != (v.jobStatus ?? "") else { continue }
            if v.jobStatus == "done" { await UploadManager.shared.notify(title: "处理完成", body: "\(v.displayTitle) 的分析结果出来了") }
            if v.jobStatus == "failed" { await UploadManager.shared.notify(title: "处理失败", body: v.displayTitle) }
        }
        rememberStates(list.videos)
    }

    // MARK: status text (same as the website's statusText / badgeOf)

    func sinceReport(_ j: Job?) -> Double {
        guard let d = Fmt.date(j?.updatedAt) else { return 0 }
        return max(0, Date().addingTimeInterval(clockSkew).timeIntervalSince(d))
    }

    var nodeOnline: Bool {
        guard let n = node, let d = Fmt.date(n.seenAt) else { return false }
        return Date().addingTimeInterval(clockSkew).timeIntervalSince(d) < 90
    }

    func queueText(_ v: Video) -> String {
        let ahead = v.job?.ahead ?? videos.filter { x in
            x.id != v.id && x.isUploaded && (x.jobStatus == "processing" || (x.jobStatus == "queued" && (x.completedAt ?? "") < (v.completedAt ?? "")))
        }.count
        let whereText = ahead > 0 ? "排队中，前面还有 \(ahead) 局" : "排队中，下一个就是它"
        if node == nil { return whereText + "。Mac 上的处理程序还没连接过" }
        return whereText + (nodeOnline ? "" : "。Mac 现在离线，上线后自动开始")
    }

    func etaText(_ v: Video) -> String? {
        guard let eta = v.job?.progress?.etaSeconds else { return nil }
        return Fmt.about(max(0, eta - sinceReport(v.job))).replacingOccurrences(of: "约", with: "约剩")
    }

    func statusText(_ v: Video) -> String {
        if !v.isUploaded { return "上传中 \(Int((v.overallProgress ?? 0) * 100))%" }
        switch v.jobStatus {
        case "queued": return queueText(v)
        case "processing": return "处理中：" + (v.job?.stage ?? "") + (etaText(v).map { "，" + $0 } ?? "")
        case "done": return "已完成"
        case "failed": return "处理失败"
        case "archived": return "云端结果已清理，Mac 上还有"
        default: return "已上传"
        }
    }

    enum Tone { case busy, done, failed, warn, plain }
    func badge(_ v: Video, uploading: Bool) -> (Tone, String) {
        if !v.isUploaded {
            let pct = Int((v.overallProgress ?? 0) * 100)
            return uploading ? (.busy, "上传中 \(pct)%") : (.warn, "没传完 \(pct)%")
        }
        switch v.jobStatus {
        case "queued": return (.busy, "排队中")
        case "processing": return (.busy, "处理中" + (etaText(v).map { "，" + $0 } ?? ""))
        case "done": return (.done, "已完成")
        case "failed": return (.failed, "处理失败")
        case "archived": return (.plain, "云端结果已清理")
        default: return (.plain, "已上传")
        }
    }
}
