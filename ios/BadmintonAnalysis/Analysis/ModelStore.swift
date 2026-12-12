import CoreML
import CryptoKit
import Foundation

/// The analysis models are not in the app: before the first on-device analysis they are downloaded from
/// ba.llmat.dev (cloud/src/models.ts, published from the Mac with scripts/publish_app_models.py).
///
/// * `GET /models/manifest` names the current version and every file (path, size, sha256);
/// * each file is downloaded into Application Support/models/download/<version>/, continuing a cut-off
///   file where it stopped (HTTP Range), and checked against its sha256;
/// * the Core ML packages are then compiled on the phone into models/<version>/<name>.mlmodelc, the
///   JSON tree models copied next to them; only then is the version used (UserDefaults "modelsVersion"),
///   and older versions are deleted. Nothing of it is backed up to iCloud (it can be downloaded again).
///
/// A new version on the server is fetched only before a new analysis starts; a paused analysis goes on
/// with the models it has. Without network an installed version is used as it is.
///
/// For the Simulator self-test: launch argument `-modelsDir <folder>` (made by
/// `scripts/publish_app_models.py --out <folder>`) installs from that folder instead of downloading.
@MainActor
final class ModelStore: ObservableObject {
    static let shared = ModelStore()

    struct Manifest: Codable, Equatable {
        struct File: Codable, Equatable {
            var path: String
            var size: Int64
            var sha256: String
        }
        var version: String
        var files: [File]
        var note: String?
        var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    }

    enum Phase: Equatable {
        case idle, checking, downloading, installing, ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var received: Int64 = 0
    @Published private(set) var total: Int64 = 0
    /// Size of what still has to be downloaded (nil: not asked yet, 0: nothing).
    @Published private(set) var pendingBytes: Int64?
    /// The version the server publishes now (nil: not asked yet). The version is one name for the whole
    /// set of models; the app never shows which models are in it.
    @Published private(set) var latestVersion: String?

    /// Installed, and the server has a different version.
    var hasUpdate: Bool { isReady && latestVersion != nil && latestVersion != Self.installedVersion }

    var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
    var isReady: Bool { Self.installedDir != nil }

    private var running: Task<Void, Error>?
    private var lastReport = Date.distantPast

    private init() {
        if Self.installedDir != nil { phase = .ready }
    }

    // MARK: where the models are

    nonisolated static var root: URL {
        let fm = FileManager.default
        var u = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("models", isDirectory: true)
        if !fm.fileExists(atPath: u.path) {
            try? fm.createDirectory(at: u, withIntermediateDirectories: true)
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? u.setResourceValues(v)
        }
        return u
    }

    nonisolated static var installedVersion: String? { UserDefaults.standard.string(forKey: "modelsVersion") }

    /// The folder of the installed version (compiled .mlmodelc + JSON), nil when there is none.
    nonisolated static var installedDir: URL? {
        guard let v = installedVersion else { return nil }
        let d = root.appendingPathComponent(v, isDirectory: true)
        return FileManager.default.fileExists(atPath: d.appendingPathComponent(".ready").path) ? d : nil
    }

    nonisolated static var overrideDir: URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-modelsDir"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath, isDirectory: true)
    }

    // MARK: getting them

    /// Makes sure the models are installed: downloads them when there are none, and (with `update`) when
    /// the server has a newer version. Several callers share one download.
    func ensureReady(update: Bool = false) async throws {
        if let running { return try await running.value }
        if isReady && !update && Self.overrideDir == nil { phase = .ready; return }
        let t = Task { try await self.fetch(update: update) }
        running = t
        defer { running = nil }
        do {
            try await t.value
            phase = .ready
            pendingBytes = 0
            ModelWarmup.startIfNeeded()
        } catch {
            phase = isReady ? .ready : error is CancellationError ? .idle : .failed(error.localizedDescription)
            throw error
        }
    }

    /// Stops a download (it goes on from there next time).
    func cancel() { running?.cancel() }

    /// Asks the server which version is current and how much would have to be downloaded (for the
    /// 「分析录像」 sheet and 「我 › 分析模型」). False when the server could not be asked.
    @discardableResult
    func check() async -> Bool {
        guard running == nil else { return true }
        guard let m = try? await manifest() else { return false }
        latestVersion = m.version
        if m.version == Self.installedVersion, isReady { pendingBytes = 0; return true }
        let done = Self.downloadedBytes(m)
        pendingBytes = max(0, m.totalBytes - done)
        return true
    }

    private func manifest() async throws -> Manifest {
        if let dir = Self.overrideDir {
            let d = try Data(contentsOf: dir.appendingPathComponent("manifest.json"))
            return try JSONDecoder().decode(Manifest.self, from: d)
        }
        var r = APIClient.shared.request("/models/manifest", open: true)
        r.timeoutInterval = 20
        let d = try await APIClient.shared.send(r)
        do { return try JSONDecoder().decode(Manifest.self, from: d) } catch {
            throw APIError(status: 200, message: String(localized: "模型清单看不懂：\(error.localizedDescription)"))
        }
    }

    private func fetch(update: Bool) async throws {
        phase = .checking
        let m: Manifest
        do { m = try await manifest() } catch {
            if isReady { return }  // no network: go on with what is installed
            throw APIError(status: (error as? APIError)?.status ?? 0, message: String(localized: "下载不了分析模型：\(error.localizedDescription)"))
        }
        latestVersion = m.version
        if m.version == Self.installedVersion && isReady { return }
        try Self.checkSpace(m)
        let dl = Self.root.appendingPathComponent("download", isDirectory: true).appendingPathComponent(m.version, isDirectory: true)
        total = m.totalBytes
        received = Self.downloadedBytes(m)
        phase = .downloading
        for f in m.files {
            try Task.checkCancellation()
            let dst = dl.appendingPathComponent(f.path)
            if Self.verified(dst, f) { continue }
            if let dir = Self.overrideDir {
                try Self.copy(dir.appendingPathComponent(f.path), to: dst)
                received += f.size
            } else {
                try await download(m.version, f, to: dst)
            }
            guard try await Self.hash(dst) == f.sha256 else {
                try? FileManager.default.removeItem(at: dst)
                // what people see names no model: the file goes to the log only
                print("ModelStore: sha256 mismatch for \(f.path) in \(m.version)")
                throw APIError(status: 0, message: String(localized: "下载的分析模型校验不对，请再试一次"))
            }
            Self.markVerified(dst, f)
        }
        phase = .installing
        try await Self.install(m, from: dl)
    }

    /// One file, continuing a `.part` left by an earlier try; up to 6 tries on network errors.
    private func download(_ version: String, _ f: Manifest.File, to dst: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = dst.appendingPathExtension("part")
        let path = f.path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
        var wait = 2.0
        for attempt in 0..<6 {
            let have = (try? fm.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
            if have >= f.size { break }
            var r = APIClient.shared.request("/models/files/\(version)/\(path)", open: true)
            r.timeoutInterval = 60
            if have > 0 { r.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
            do {
                try await RangeDownload.run(r, into: part, offset: have) { [weak self] n, restarted in
                    Task { @MainActor in
                        guard let self else { return }
                        if restarted { self.received -= have }
                        self.received += Int64(n)
                    }
                }
            } catch let e as APIError where e.status >= 400 && e.status < 500 {
                throw e
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if attempt == 5 { throw APIError(status: 0, message: String(localized: "下载模型时网络断了，再试一次会从断的地方接着下（\(error.localizedDescription)）")) }
                try await Task.sleep(for: .seconds(wait))
                wait *= 2
            }
        }
        try? fm.removeItem(at: dst)
        try fm.moveItem(at: part, to: dst)
    }

    // MARK: files (off the main actor)

    /// Bytes already on the phone for this version (whole files and `.part`s).
    nonisolated static func downloadedBytes(_ m: Manifest) -> Int64 {
        let dl = root.appendingPathComponent("download", isDirectory: true).appendingPathComponent(m.version, isDirectory: true)
        let fm = FileManager.default
        var n: Int64 = 0
        for f in m.files {
            let u = dl.appendingPathComponent(f.path)
            if let s = try? fm.attributesOfItem(atPath: u.path)[.size] as? Int64, s == f.size { n += s; continue }
            if let s = try? fm.attributesOfItem(atPath: u.appendingPathExtension("part").path)[.size] as? Int64 { n += min(s, f.size) }
        }
        return n
    }

    /// Needs room for the download and the compiled models (about the same again), plus some.
    nonisolated static func checkSpace(_ m: Manifest) throws {
        let need = (m.totalBytes - downloadedBytes(m)) + m.totalBytes + 200 * 1024 * 1024
        if let v = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = v.volumeAvailableCapacityForImportantUsage, free < need {
            throw APIError(status: 0, message: String(localized: "手机空间不够：分析模型要约 \(need / 1_048_576) MB，现在只剩 \(free / 1_048_576) MB"))
        }
    }

    // a checked file gets a marker, so a later run does not hash all of it again
    nonisolated private static func marker(_ u: URL) -> URL { u.deletingLastPathComponent().appendingPathComponent("." + u.lastPathComponent + ".ok") }
    nonisolated static func verified(_ u: URL, _ f: Manifest.File) -> Bool {
        (try? String(contentsOf: marker(u), encoding: .utf8)) == f.sha256
            && (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int64) == f.size
    }
    nonisolated static func markVerified(_ u: URL, _ f: Manifest.File) { try? f.sha256.write(to: marker(u), atomically: true, encoding: .utf8) }

    nonisolated static func copy(_ src: URL, to dst: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: dst)
        try fm.copyItem(at: src, to: dst)
    }

    nonisolated static func hash(_ u: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let h = try FileHandle(forReadingFrom: u)
            defer { try? h.close() }
            var sha = SHA256()
            while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { sha.update(data: d) }
            return sha.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// Compiles every .mlpackage of the version and copies the other files, then switches to it.
    nonisolated static func install(_ m: Manifest, from dl: URL) async throws {
        let fm = FileManager.default
        let dst = root.appendingPathComponent(m.version, isDirectory: true)
        try? fm.removeItem(at: dst)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let tops = Set(m.files.map { String($0.path.split(separator: "/")[0]) }).sorted()
        for name in tops {
            let src = dl.appendingPathComponent(name)
            if name.hasSuffix(".mlpackage") {
                let compiled: URL
                do { compiled = try await MLModel.compileModel(at: src) } catch {
                    print("ModelStore: could not compile \(name) of \(m.version): \(error)")
                    throw APIError(status: 0, message: String(localized: "分析模型在这台手机上准备不了，请再试一次（版本 \(m.version)）"))
                }
                let out = dst.appendingPathComponent((name as NSString).deletingPathExtension + ".mlmodelc")
                try? fm.removeItem(at: out)
                try fm.moveItem(at: compiled, to: out)
            } else {
                try copy(src, to: dst.appendingPathComponent(name))
            }
        }
        try Data(m.version.utf8).write(to: dst.appendingPathComponent(".ready"))
        UserDefaults.standard.set(m.version, forKey: "modelsVersion")
        // older versions and the downloaded packages are no longer needed
        for u in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent != m.version {
            try? fm.removeItem(at: u)
        }
    }
}

/// One HTTP GET streamed into a file (appending at `offset` when the server answers 206 to a Range request,
/// from the start when it sends the whole file). `progress(bytes, restarted)`.
private final class RangeDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: URL
    private let offset: Int64
    private let progress: (Int, Bool) -> Void
    private var handle: FileHandle?
    private var failure: Error?
    private var cont: CheckedContinuation<Void, Error>?

    private init(file: URL, offset: Int64, progress: @escaping (Int, Bool) -> Void) {
        self.file = file
        self.offset = offset
        self.progress = progress
    }

    static func run(_ r: URLRequest, into file: URL, offset: Int64, progress: @escaping (Int, Bool) -> Void) async throws {
        let d = RangeDownload(file: file, offset: offset, progress: progress)
        let task = APIClient.shared.session.dataTask(with: r)
        task.delegate = d
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                d.cont = c
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 206 else {
            failure = APIError(status: status, message: status == 429 ? String(localized: "下载得太频繁，请过一分钟再试") : String(localized: "下载模型失败（\(status)）"))
            completionHandler(.cancel)
            return
        }
        let fm = FileManager.default
        if status == 200 || !fm.fileExists(atPath: file.path) {
            fm.createFile(atPath: file.path, contents: nil)  // whole file: start again
            if offset > 0 { progress(0, true) }
        }
        do {
            let h = try FileHandle(forWritingTo: file)
            try h.seekToEnd()
            handle = h
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle?.write(contentsOf: data)
            progress(data.count, false)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        let c = cont
        cont = nil
        if let failure { c?.resume(throwing: failure) }
        else if let e = error as? URLError, e.code == .cancelled { c?.resume(throwing: CancellationError()) }
        else if let error { c?.resume(throwing: error) }
        else { c?.resume() }
    }
}
