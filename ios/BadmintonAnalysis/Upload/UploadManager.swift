import AVFoundation
import Foundation
import UIKit
import UserNotifications

/// Uploads originals to the Mac queue with a background URLSession, so uploads go on while the
/// app is in the background or the phone is locked.
///
/// Same server flow as the website: `POST /videos` → `PUT /videos/{id}/parts/{n}` → `POST /videos/{id}/complete`.
/// Every part is written to its own file first (background sessions only upload from files) and the
/// whole original is deleted after splitting, so the phone needs about one extra copy of the clip.
/// Several clips keep their order: a clip is completed (and so queued on the Mac) only after the
/// clips picked before it.
@MainActor
final class UploadManager: NSObject, ObservableObject {
    static let shared = UploadManager()
    static let sessionId = "dev.llmat.badmintonanalysis.upload"

    struct Item: Codable, Identifiable, Equatable {
        enum State: String, Codable { case preparing, uploading, completing, done, failed }
        var id: String
        var order: Double
        var filename: String
        var size: Int
        var contentType: String
        var title: String
        var mode: String
        var meta: [String: Double]
        var videoId: String?
        var partSize: Int = 0
        var partCount: Int = 0
        var done: Set<Int> = []
        var state: State = .preparing
        var note: String = ""
        var error: String?
        var attempts: [Int: Int] = [:]
        var finishedAt: Date?

        var sentBytes: Int {
            guard partSize > 0 else { return 0 }
            return done.reduce(0) { $0 + min(partSize, size - ($1 - 1) * partSize) }
        }
        var active: Bool { state == .preparing || state == .uploading || state == .completing }
    }

    @Published private(set) var items: [Item] = []
    /// Bytes sent so far by parts still in flight (for the progress bar).
    @Published private(set) var inFlightBytes: [String: Int] = [:]
    /// Set by the app delegate when iOS wakes the app for this session's events.
    var backgroundCompletion: (() -> Void)?

    private var buffers: [Int: Data] = [:]
    private var inFlight: Set<String> = []
    private let api = APIClient.shared
    private let fm = FileManager.default

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.sessionId)
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        c.allowsCellularAccess = UserDefaults.standard.object(forKey: "uploadOnCellular") as? Bool ?? true
        c.httpMaximumConnectionsPerHost = 4
        c.timeoutIntervalForRequest = 120
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()

    private var root: URL {
        let u = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("uploads", isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private var stateFile: URL { root.appendingPathComponent("queue.json") }
    private func dir(_ item: Item) -> URL { root.appendingPathComponent(item.id, isDirectory: true) }
    private func partFile(_ item: Item, _ n: Int) -> URL { dir(item).appendingPathComponent("part-\(n)") }
    private var emptyBody: URL {
        let u = root.appendingPathComponent("empty.json")
        if !fm.fileExists(atPath: u.path) { try? Data("{}".utf8).write(to: u) }
        return u
    }

    // MARK: start

    override init() {
        super.init()
        if let d = try? Data(contentsOf: stateFile), let list = try? JSONDecoder().decode([Item].self, from: d) { items = list }
        // Anything still "preparing" was cut off while splitting the file: the original is gone.
        for i in items.indices where items[i].state == .preparing {
            items[i].state = .failed
            items[i].error = "准备文件时 App 被关掉了，请重新选这段录像"
        }
    }

    /// Reconnect to the background session and resend whatever is neither done nor in flight.
    func resume() {
        session.getAllTasks { tasks in
            Task { @MainActor in
                self.inFlight = Set(tasks.filter { $0.state == .running || $0.state == .suspended }.compactMap(\.taskDescription))
                self.pump()
            }
        }
    }

    var hasActive: Bool { items.contains { $0.active } }

    // MARK: add clips

    struct Picked {
        var url: URL          // a copy of the original in our temporary directory; deleted after splitting
        var filename: String
        var title: String
    }

    /// Creates the server records in order, then splits each file into parts and starts sending.
    func add(_ clips: [Picked], mode: String) async {
        requestNotificationPermission()
        let me = try? await api.get(Me.self, "/me")
        let partSize = me?.partSize ?? 8 * 1024 * 1024
        let base = Date().timeIntervalSince1970
        for (k, clip) in clips.enumerated() {
            let size = (try? fm.attributesOfItem(atPath: clip.url.path)[.size] as? Int) ?? 0
            var item = Item(id: UUID().uuidString, order: base + Double(k) / 1000, filename: clip.filename, size: size,
                            contentType: Self.contentType(clip.filename), title: clip.title, mode: mode, meta: [:])
            item.note = "读取录像参数…"
            items.append(item)
            save()
            item.meta = await Self.probe(clip.url)
            update(item.id) { $0.meta = item.meta; $0.note = "在服务器上新建…" }
            do {
                guard size > 0 else { throw APIError(status: 0, message: "读不到这个文件") }
                let v = try await api.get(Video.self, "/videos", method: "POST", json: [
                    "filename": clip.filename, "size": size, "contentType": item.contentType,
                    "title": clip.title, "meta": item.meta.merging(["fromApp": 1]) { a, _ in a },
                    "options": ["mode": mode],
                ] as [String: Any])
                let ps = v.partSize ?? partSize
                let count = v.partCount ?? Int((Double(size) / Double(ps)).rounded(.up))
                update(item.id) { $0.videoId = v.id; $0.partSize = ps; $0.partCount = count; $0.note = "切分文件…" }
                guard let current = items.first(where: { $0.id == item.id }) else { continue }
                try await split(clip.url, into: current)
                update(item.id) { $0.state = .uploading; $0.note = "" }
            } catch {
                update(item.id) { $0.state = .failed; $0.error = error.localizedDescription; $0.note = "" }
                try? fm.removeItem(at: dir(item))
            }
            try? fm.removeItem(at: clip.url.deletingLastPathComponent())
            pump()
        }
    }

    private func split(_ src: URL, into item: Item) async throws {
        let folder = dir(item)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let ps = item.partSize, count = item.partCount, id = item.id
        try await Task.detached(priority: .userInitiated) {
            let h = try FileHandle(forReadingFrom: src)
            defer { try? h.close() }
            for n in 1...count {
                let d = try h.read(upToCount: ps) ?? Data()
                try d.write(to: folder.appendingPathComponent("part-\(n)"))
                if n % 20 == 0 {
                    await MainActor.run { UploadManager.shared.update(id) { $0.note = "切分文件 \(n * 100 / count)%" } }
                }
            }
        }.value
    }

    // MARK: send

    /// Starts every missing part, and completes clips in order once all their parts are in.
    private func pump() {
        guard api.token != nil else { return }
        for item in items.sorted(by: { $0.order < $1.order }) where item.state == .uploading || item.state == .completing {
            guard let vid = item.videoId else { continue }
            for n in 1...max(1, item.partCount) where !item.done.contains(n) {
                let key = "\(item.id)|part|\(n)"
                if inFlight.contains(key) { continue }
                let file = partFile(item, n)
                guard fm.fileExists(atPath: file.path) else {
                    update(item.id) { $0.state = .failed; $0.error = "第 \(n) 片的临时文件不见了，请重新上传这段录像" }
                    break
                }
                var r = api.request("/videos/\(vid)/parts/\(n)", method: "PUT")
                r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                start(r, file: file, key: key, delay: backoff(item.attempts[n] ?? 0))
            }
        }
        // Complete in order: the first clip that is not finished blocks the ones after it.
        for item in items.sorted(by: { $0.order < $1.order }) where item.active {
            if item.state == .uploading, item.partCount > 0, item.done.count >= item.partCount, let vid = item.videoId {
                let key = "\(item.id)|complete|0"
                if !inFlight.contains(key) {
                    update(item.id) { $0.state = .completing }
                    start(api.request("/videos/\(vid)/complete", method: "POST"), file: emptyBody, key: key, delay: backoff(item.attempts[0] ?? 0))
                }
            }
            break
        }
        save()
    }

    private func backoff(_ attempts: Int) -> TimeInterval {
        attempts == 0 ? 0 : min(60, pow(2, Double(min(attempts, 6))))
    }

    private func start(_ request: URLRequest, file: URL, key: String, delay: TimeInterval) {
        let t = session.uploadTask(with: request, fromFile: file)
        t.taskDescription = key
        if delay > 0 { t.earliestBeginDate = Date().addingTimeInterval(delay) }
        inFlight.insert(key)
        t.resume()
    }

    private func finished(_ task: URLSessionTask, error: Error?) {
        guard let key = task.taskDescription else { return }
        inFlight.remove(key)
        inFlightBytes[key] = nil
        let body = buffers.removeValue(forKey: task.taskIdentifier) ?? Data()
        let parts = key.split(separator: "|")
        guard parts.count == 3, let n = Int(parts[2]), let item = items.first(where: { $0.id == String(parts[0]) }), item.active else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let kind = parts[1]

        if error == nil, (200..<300).contains(status) {
            if kind == "part" {
                update(item.id) { $0.done.insert(n); $0.attempts[n] = nil }
                try? fm.removeItem(at: partFile(item, n))
            } else {
                update(item.id) { $0.state = .done; $0.finishedAt = Date() }
                try? fm.removeItem(at: dir(item))
                notify(title: "上传完成", body: "\(item.title.isEmpty ? item.filename : item.title) 已经排队等 Mac 处理")
            }
        } else if status == 401 {
            update(item.id) { $0.state = .failed; $0.error = "登录已过期，重新登录后点「重试」" }
        } else if kind == "complete", status == 409, let j = JSONValue.parse(body), !j["missing"].array.isEmpty {
            let missing = Set(j["missing"].array.compactMap(\.int))
            update(item.id) { $0.state = .uploading; $0.done.subtract(missing) }
            if missing.contains(where: { !fm.fileExists(atPath: partFile(item, $0).path) }) {
                update(item.id) { $0.state = .failed; $0.error = "服务器缺 \(missing.count) 片，手机上已经删了，请重新上传" }
            }
        } else if kind == "part", status == 409 {
            // 「这个录像已经传完」: someone completed it already.
            update(item.id) { $0.done.insert(n) }
        } else if (400..<500).contains(status), status != 408, status != 429 {
            let msg = APIClient.errorMessage(body, status: status)
            update(item.id) { $0.state = .failed; $0.error = msg }
            if status == 404 { try? fm.removeItem(at: dir(item)) }
        } else {
            // Network error or server busy: try again later, forever (like the website).
            update(item.id) {
                $0.attempts[n] = ($0.attempts[n] ?? 0) + 1
                if kind == "complete" { $0.state = .uploading }
            }
        }
        pump()
    }

    // MARK: user actions

    func retry(_ id: String) {
        guard let item = items.first(where: { $0.id == id }), item.state == .failed, item.videoId != nil,
              fm.fileExists(atPath: dir(item).path) else { return }
        update(id) { $0.state = .uploading; $0.error = nil; $0.attempts = [:] }
        pump()
    }

    /// Stops a clip and deletes the half-uploaded copy on the server.
    func cancel(_ id: String) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let tasks = await session.allTasks
        for t in tasks where t.taskDescription?.hasPrefix(id + "|") == true { t.cancel() }
        if item.state != .done, let vid = item.videoId { _ = try? await api.data("/videos/\(vid)", method: "DELETE") }
        try? fm.removeItem(at: dir(item))
        items.removeAll { $0.id == id }
        save()
    }

    func clearFinished() {
        for item in items where item.state == .failed { try? fm.removeItem(at: dir(item)) }
        items.removeAll { $0.state == .done || $0.state == .failed }
        save()
    }

    func cancelAll() async {
        for item in items where item.active { await cancel(item.id) }
    }

    func progress(_ item: Item) -> Double {
        guard item.size > 0 else { return 0 }
        let live = inFlightBytes.filter { $0.key.hasPrefix(item.id + "|part") }.values.reduce(0, +)
        return min(1, Double(item.sentBytes + live) / Double(item.size))
    }

    // MARK: helpers

    fileprivate func update(_ id: String, _ change: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: stateFile, options: .atomic) }
    }

    static func contentType(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "mov": return "video/quicktime"
        case "mp4", "m4v": return "video/mp4"
        default: return "application/octet-stream"
        }
    }

    /// Same fields as the website's probeVideo, plus the shooting date.
    static func probe(_ url: URL) async -> [String: Double] {
        let asset = AVURLAsset(url: url)
        var m: [String: Double] = [:]
        if let d = try? await asset.load(.duration), d.seconds.isFinite { m["duration"] = (d.seconds * 100).rounded() / 100 }
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let size = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) {
                let r = CGRect(origin: .zero, size: size).applying(t)
                m["width"] = abs(r.width).rounded()
                m["height"] = abs(r.height).rounded()
            }
            if let fps = try? await track.load(.nominalFrameRate), fps > 0 { m["fps"] = (Double(fps) * 10).rounded() / 10 }
        }
        if let item = try? await asset.load(.creationDate), let date = try? await item.load(.dateValue) {
            m["lastModified"] = (date.timeIntervalSince1970 * 1000).rounded()
        } else if let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.creationDate] as? Date {
            m["lastModified"] = (date.timeIntervalSince1970 * 1000).rounded()
        }
        return m
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notify(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

extension UploadManager: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated { buffers[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                                totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        MainActor.assumeIsolated {
            if let key = task.taskDescription, key.contains("|part|") { inFlightBytes[key] = Int(totalBytesSent) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated { finished(task, error: error) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundCompletion?()
            backgroundCompletion = nil
        }
    }
}
