import Foundation
import ImageIO
import UIKit

/// 「重跑后处理」 for recordings analysed on this phone, without the video (the Mac's `refresh_cards`
/// and rally-label sync): after the upload the per-frame logs stay here (Application Support/kept/<video id>/),
/// and when the result page's player names or hand-set rally winners change, or the person asks for it,
/// DeviceAnalysis.refinish redoes the cards, statistics, strokes, points, technique and the AI report's
/// inputs and puts them over the old results on the website. Videos, pictures and the AI report stay.
@MainActor
final class DeviceRefinish: ObservableObject {
    static let shared = DeviceRefinish()

    struct Record: Codable {
        var videoId: String
        var filename: String
        var title: String
        var singles: Bool
        var names: [String: String] = [:]     // the names the results on the website were made with
        var labelsSyncedAt: String?           // rallyLabels.changedAt they follow
        var keptAt = Date()
        var lastRun: Date?
    }

    @Published private(set) var running: String?          // video id
    @Published private(set) var status: [String: String] = [:]

    /// Logs of the most recent recordings, up to this many bytes together.
    static let keepBytes: Int64 = 3_000_000_000
    private let fm = FileManager.default
    private let api = APIClient.shared
    private var checking = false

    private var root: URL {
        let u = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("kept", isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    func dir(_ videoId: String) -> URL { root.appendingPathComponent(videoId, isDirectory: true) }
    private func recordURL(_ videoId: String) -> URL { dir(videoId).appendingPathComponent("record.json") }

    func record(_ videoId: String) -> Record? {
        (try? Data(contentsOf: recordURL(videoId))).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }
    private func save(_ r: Record) { try? JSONEncoder().encode(r).write(to: recordURL(r.videoId)) }

    /// Can this phone redo the after-processing of this recording?
    func has(_ videoId: String) -> Bool { record(videoId) != nil }

    /// Called by DeviceJobs once a job's results are on the website: move what `refinish` needs out of the job folder.
    func keep(from jobDir: URL, videoId: String, filename: String, title: String, singles: Bool) {
        let stem = (filename as NSString).deletingPathExtension
        let d = dir(videoId)
        try? fm.removeItem(at: d)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        for name in DeviceAnalysis.refinishInputs + ["\(stem).court.json", "\(stem).court.png"] {
            let src = jobDir.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) { try? fm.copyItem(at: src, to: d.appendingPathComponent(name)) }
        }
        guard fm.fileExists(atPath: d.appendingPathComponent("frames.json").path) else { try? fm.removeItem(at: d); return }
        save(Record(videoId: videoId, filename: filename, title: title, singles: singles))
        trim()
    }

    /// Forget the oldest recordings' logs beyond keepBytes.
    private func trim() {
        let dirs = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
        var entries: [(URL, Date, Int64)] = dirs.compactMap { d in
            guard let r = record(d.lastPathComponent) else { return nil }
            let size = ((try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return (d, r.keptAt, size)
        }
        entries.sort { $0.1 > $1.1 }
        var total: Int64 = 0
        for (d, _, size) in entries {
            total += size
            if total > Self.keepBytes { try? fm.removeItem(at: d) }
        }
    }

    func forget(_ videoId: String) { try? fm.removeItem(at: dir(videoId)) }

    /// When the app comes to the front: redo the recordings whose names or rally winners changed on the website.
    func checkAll() async {
        guard !checking, running == nil, APIClient.shared.token != nil else { return }
        checking = true
        defer { checking = false }
        let ids = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).map(\.lastPathComponent)
        for id in ids {
            guard let r = record(id) else { continue }
            let v: Video
            do { v = try await api.get(Video.self, "/videos/\(id)") } catch let e as APIError where e.status == 404 || e.status == 403 {
                forget(id); continue
            } catch { return }  // offline: next time
            if let why = reason(r, v) { await run(v, why: why) }
        }
    }

    /// Why the results on the website no longer follow what was set there; nil when they do.
    func reason(_ r: Record, _ v: Video) -> String? {
        if (v.playerNames ?? [:]) != r.names { return "球员名字改了" }
        if let changed = v.rallyLabels?.changedAt, changed != r.labelsSyncedAt { return "回合胜负改了" }
        return nil
    }

    /// Redo it now; puts the new files on the website.
    func run(_ v: Video, why: String = "") async {
        guard running == nil, var r = record(v.id) else { return }
        running = v.id
        defer { running = nil }
        status[v.id] = "重跑后处理" + (why.isEmpty ? "" : "（\(why)）")
        do {
            // what is set on the website now
            var labels: [(frame: Int, winner: String)] = []
            var changedAt: String? = nil
            if let d = try? await api.data("/videos/\(v.id)/rally-labels"),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                changedAt = o["changedAt"] as? String
                for (k, val) in (o["labels"] as? [String: Any]) ?? [:] {
                    if let f = Int(k), let w = (val as? [String: Any])?["winner"] as? String { labels.append((f, w)) }
                }
                labels.sort { $0.frame < $1.frame }
            }
            let names = v.playerNames ?? [:]
            var byId: [Int: String] = [:]
            for (k, n) in names { if let i = Int(k), !n.isEmpty { byId[i] = n } }

            let a = DeviceAnalysis(dir: dir(v.id), video: dir(v.id).appendingPathComponent("no-video"), filename: r.filename, singles: r.singles)
            a.names = byId
            a.rallyLabels = labels
            let id = v.id
            let files = try await Task.detached(priority: .userInitiated) {
                try await a.refinish { p in Task { @MainActor in DeviceRefinish.shared.status[id] = "重跑后处理：\(p.step.label) · \(p.detail)" } }
            }.value
            try await upload(files, videoId: v.id, stem: (r.filename as NSString).deletingPathExtension)
            if let changedAt {
                _ = try? await api.data("/videos/\(v.id)/rally-labels/synced", method: "POST", json: ["changedAt": changedAt])
            }
            r.names = names
            r.labelsSyncedAt = changedAt
            r.lastRun = Date()
            save(r)
            status[v.id] = "重跑后处理完成，\(files.count) 个结果已更新"
        } catch {
            status[v.id] = "重跑后处理没成功：\(error.localizedDescription)"
        }
    }

    /// The small results only: pictures from the video, the court picture and the timing note are not redone.
    static let skipped: Set<String> = ["cover.jpg", "frame.jpg", "court.jpg", "players.jpg"]

    private func upload(_ files: [URL], videoId: String, stem: String) async throws {
        for f in files {
            var name = f.lastPathComponent
            if name.hasPrefix(stem + ".") { name = String(name.dropFirst(stem.count + 1)) }
            name = name.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
            if Self.skipped.contains(name) || name.hasSuffix(".mp4") || name.hasSuffix(".txt") || name.hasPrefix("shot.") { continue }
            var body = try Data(contentsOf: f)
            if name.hasSuffix(".png"), let src = CGImageSourceCreateWithData(body as CFData, nil),
               let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let j = jpeg(img, width: 2400) {
                body = j
                name = String(name.dropLast(4)) + ".jpg"
            }
            var r = api.request("/videos/\(videoId)/results/\(name)", method: "PUT")
            r.httpBody = body
            r.setValue(DeviceJobs.mime(name), forHTTPHeaderField: "Content-Type")
            r.timeoutInterval = 300
            _ = try await api.send(r)
        }
    }
}
