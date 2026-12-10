import Combine
import Foundation
import SwiftUI

/// The recordings in the list: the analyses finished on this phone (DeviceJobs), as `Video` values
/// so that the result pages read them like the website's. Nothing comes from a server.
@MainActor
final class VideoStore: ObservableObject {
    @Published var videos: [Video] = []
    @Published var error: String?
    @Published var loaded = true

    private let jobs = DeviceJobs.shared
    private var watch: AnyCancellable?
    private var cache: [String: (key: String, files: [ResultFile])] = [:]
    private static let iso = ISO8601DateFormatter()

    init() {
        rebuild(jobs.items)
        watch = jobs.$items
            .throttle(for: .milliseconds(300), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] items in MainActor.assumeIsolated { self?.rebuild(items) } }
    }

    func video(_ id: String) -> Video? { videos.first { $0.id == id } }

    func refresh() async { rebuild(jobs.items) }

    private func rebuild(_ items: [DeviceJobs.Job]) {
        let done = items.filter { $0.state == .done }.sorted { ($0.finished ?? $0.created) > ($1.finished ?? $1.created) }
        var keep: [String: (key: String, files: [ResultFile])] = [:]
        let list = done.map { job -> Video in
            let key = "\(job.resultsVersion ?? 0)"
            let files = cache[job.id]?.key == key ? cache[job.id]!.files : jobs.resultFiles(job)
            keep[job.id] = (key, files)
            return Self.video(job, files: files)
        }
        cache = keep
        if list != videos { videos = list }
    }

    /// A finished job as the website's video record.
    static func video(_ job: DeviceJobs.Job, files: [ResultFile]) -> Video {
        var options: [String: JSONValue] = ["mode": .string(job.mode)]
        if let r = job.region, let v = JSONValue.parse(Data(r.utf8)) { options["region"] = v }
        let steps = DeviceJobs.steps.map { s in
            Step(label: s.label, status: job.steps[s.rawValue] ?? "done", percent: nil, seconds: job.stepSeconds[s.rawValue],
                 etaSeconds: nil, estimateSeconds: nil, detail: job.stepDetail[s.rawValue])
        }
        let progress = JobProgress(steps: steps, elapsedSeconds: nil, etaSeconds: nil, videoSeconds: job.meta["duration"])
        return Video(id: job.id, title: job.title.isEmpty ? nil : job.title, filename: job.filename, size: job.size, status: "uploaded",
                     meta: .object(job.meta.mapValues { .number($0) }), options: .object(options),
                     createdAt: iso.string(from: job.created), completedAt: job.finished.map(iso.string(from:)),
                     source: "device", job: Job(status: "done", progress: progress), results: files,
                     playerNames: job.names, playerNamesWas: job.namesWas)
    }

    // MARK: status text

    func statusText(_ v: Video) -> String { v.isDone ? String(localized: "已完成") : String(localized: "分析中") }

    enum Tone { case busy, done, failed, warn, plain }
    func badge(_ v: Video) -> (Tone, String) { v.isDone ? (.done, String(localized: "已完成")) : (.busy, String(localized: "分析中")) }
}
