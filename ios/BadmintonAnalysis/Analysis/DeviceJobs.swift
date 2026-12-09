import AnalysisKit
import BackgroundTasks
import Foundation
import ImageIO
import UIKit

/// Recordings analysed on this phone (DeviceAnalysis), one after the other, then uploaded to the
/// website as a 「手机分析」 video (cloud/README.md 「iPhone App 接口」):
/// `POST /videos {source: "device"}` when the analysis starts (the list on the website and in the
/// app shows it with its progress), the result files with `PUT /videos/{id}/results/<name>`, then
/// `POST /videos/{id}/device-status {status: "done"}`.
///
/// Running in the background, as far as iOS allows it:
/// * iOS 26+: every run is a continued processing task (BGContinuedProcessingTask), so it goes on
///   when the user leaves the app or locks the phone, with iOS's own progress notice; iOS may still
///   end it (then it is paused);
/// * a paused job goes on by itself when the app is opened again, or overnight while the phone is
///   charging (BGProcessingTask with external power);
/// * nothing is lost when a run is cut off: DeviceAnalysis keeps a checkpoint every 15 s.
@MainActor
final class DeviceJobs: ObservableObject {
    static let shared = DeviceJobs()
    static let laterTask = "dev.llmat.badmintonanalysis.analyze-later"
    static let continuedPrefix = "dev.llmat.badmintonanalysis.analyze."

    struct Job: Codable, Identifiable, Equatable {
        enum State: String, Codable { case queued, running, paused, uploading, done, failed }
        var id: String
        var order: Double
        var filename: String
        var title: String
        var mode: String
        var size: Int
        var meta: [String: Double]
        var source: String          // the copy of the original in the job's folder
        var videoId: String?
        var state: State = .queued
        var step: DeviceStep = .calibrate
        var fraction = 0.0          // of the current step
        var detail = ""
        var note: String?           // why it is paused, or what happened
        var error: String?
        var etaSeconds: Double?
        var steps: [String: String] = [:]      // step -> done | running | pending | skipped | failed
        var stepSeconds: [String: Double] = [:]
        var stepDetail: [String: String] = [:]
        var created = Date()
        var started: Date?
        var finished: Date?
        var uploaded: [String] = []
        var needsCourt: Bool?       // automatic calibration found no court: waits for ManualCourtView
        var redoOf: String?         // 「在手机上重新分析」 of this video on the website (its results are replaced)
        var region: String?         // the analysis region, JSON {"keep": [...], "drop": [...]} (normalised)
        var redoSent: Bool?         // the website has dropped the old results for the new ones

        var active: Bool { state == .queued || state == .running || state == .paused || state == .uploading }
        var displayTitle: String { title.isEmpty ? filename : title }
        var singles: Bool { mode != "doubles" }

        /// Whole job 0…1 (the frame pass is most of the time).
        var overall: Double {
            let weight: [DeviceStep: Double] = [.calibrate: 0.03, .background: 0.07, .frames: 0.68, .people: 0.02, .shuttle: 0.02,
                                                .strokes: 0.03, .points: 0.01, .technique: 0.01, .shots: 0.03, .pictures: 0.02, .video: 0.05,
                                                .upload: 0.03]
            if state == .done { return 1 }
            var p = 0.0
            for s in DeviceStep.allCases {
                if s == step { p += (weight[s] ?? 0) * min(1, max(0, fraction)); break }
                p += weight[s] ?? 0
            }
            return min(1, p)
        }
    }

    @Published private(set) var items: [Job] = []
    private var analysis: DeviceAnalysis?
    private var modelTask: Task<Void, Never>?   // downloading the models before the analysis
    private var runningId: String?
    private var lastServerReport = Date.distantPast
    private var continued: AnyObject?         // BGContinuedProcessingTask (iOS 26+)
    private var laterBG: BGTask?
    private var appActive = true
    private let api = APIClient.shared
    private let fm = FileManager.default

    private var root: URL {
        let u = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("device-analysis", isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private var stateFile: URL { root.appendingPathComponent("jobs.json") }
    func dir(_ job: Job) -> URL { root.appendingPathComponent(job.id, isDirectory: true) }

    init() {
        if let d = try? Data(contentsOf: stateFile), let list = try? JSONDecoder().decode([Job].self, from: d) { items = list }
        for i in items.indices where items[i].state == .running {  // the app was closed in the middle
            items[i].state = .paused
            items[i].note = "App 关掉时停在这里，接着分析"
        }
        save()
    }

    var hasActive: Bool { items.contains { $0.active } }

    // MARK: adding

    /// Takes the picked clips (temporary copies; moved into the jobs' folders) and starts on the first.
    func add(_ clips: [UploadManager.Picked], mode: String) async {
        UploadManager.shared.requestNotificationPermission()
        let base = Date().timeIntervalSince1970
        for (k, clip) in clips.enumerated() {
            let size = (try? fm.attributesOfItem(atPath: clip.url.path)[.size] as? Int) ?? 0
            let id = UUID().uuidString
            let ext = (clip.filename as NSString).pathExtension.isEmpty ? "mov" : (clip.filename as NSString).pathExtension
            var job = Job(id: id, order: base + Double(k) / 1000, filename: clip.filename, title: clip.title, mode: mode, size: size,
                          meta: [:], source: "source.\(ext)")
            do {
                try fm.createDirectory(at: dir(job), withIntermediateDirectories: true)
                try fm.moveItem(at: clip.url, to: dir(job).appendingPathComponent(job.source))
            } catch {
                job.state = .failed
                job.error = "拷不进 App：\(error.localizedDescription)"
            }
            job.meta = await UploadManager.probe(dir(job).appendingPathComponent(job.source))
            for s in DeviceStep.allCases { job.steps[s.rawValue] = "pending" }
            items.append(job)
            save()
        }
        for job in items where job.videoId == nil && job.active { await createVideo(job.id) }
        pump()
    }

    /// 「在手机上重新分析」: the recording picked again from the photo library, with another mode or an
    /// analysis region. The old results stay on the website until the new ones are ready to go up.
    func redo(_ clip: UploadManager.Picked, video: Video, mode: String, region: [String: Any]?) async {
        UploadManager.shared.requestNotificationPermission()
        let size = (try? fm.attributesOfItem(atPath: clip.url.path)[.size] as? Int) ?? 0
        let ext = (clip.filename as NSString).pathExtension.isEmpty ? "mov" : (clip.filename as NSString).pathExtension
        var job = Job(id: UUID().uuidString, order: Date().timeIntervalSince1970, filename: video.filename, title: video.displayTitle,
                      mode: mode, size: size, meta: [:], source: "source.\(ext)")
        job.videoId = video.id
        job.redoOf = video.id
        job.region = region.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) }
        do {
            try fm.createDirectory(at: dir(job), withIntermediateDirectories: true)
            try fm.moveItem(at: clip.url, to: dir(job).appendingPathComponent(job.source))
        } catch {
            job.state = .failed
            job.error = "拷不进 App：\(error.localizedDescription)"
        }
        job.meta = await UploadManager.probe(dir(job).appendingPathComponent(job.source))
        for s in DeviceStep.allCases { job.steps[s.rawValue] = "pending" }
        items.append(job)
        save()
        _ = try? await api.data("/videos/\(video.id)/device-status", method: "POST",
                                json: ["status": "processing", "stage": "手机上重新分析（结果出来前先看旧的）"])
        pump()
    }

    /// The website's record of the video (shown in the lists while the phone works on it). Best effort:
    /// without network it is made at upload time.
    private func createVideo(_ id: String) async {
        guard let job = items.first(where: { $0.id == id }), job.videoId == nil else { return }
        do {
            let v = try await api.get(Video.self, "/videos", method: "POST", json: [
                "source": "device", "filename": job.filename, "size": job.size,
                "contentType": UploadManager.contentType(job.filename), "title": job.title,
                "meta": job.meta.merging(["fromApp": 1, "onDevice": 1]) { a, _ in a },
                "options": ["mode": job.mode], "device": UIDevice.current.name.isEmpty ? "iPhone" : UIDevice.current.name,
            ] as [String: Any])
            update(id) { $0.videoId = v.id }
            await reportServer(force: true)
        } catch {
            update(id) { $0.note = "还没在网站上建好记录（\(error.localizedDescription)），传结果时再建" }
        }
    }

    // MARK: running

    /// Starts the next job when nothing runs. Jobs run one at a time, in the order they were added.
    func pump() {
        guard runningId == nil, APIClient.shared.token != nil else { return }
        guard let job = items.sorted(by: { $0.order < $1.order }).first(where: { ($0.state == .queued || $0.state == .paused || $0.state == .uploading) && $0.needsCourt != true }) else {
            finishBackground(success: true)
            return
        }
        if job.state == .uploading { Task { await upload(job.id) }; return }
        run(job)
    }

    private func run(_ job: Job) {
        runningId = job.id
        update(job.id) {
            $0.state = .running
            $0.error = nil
            if $0.started == nil { $0.started = Date() }
        }
        UIApplication.shared.isIdleTimerDisabled = appActive
        beginContinued(job)
        // the app has no models: download them first (ModelStore). A new analysis also takes a newer
        // version from the server; one that already started goes on with the models it has.
        let fresh = !fm.fileExists(atPath: dir(job).appendingPathComponent("checkpoint.json").path)
        let store = ModelStore.shared
        if !store.isReady || fresh {
            let id = job.id
            modelTask = Task { [weak self] in
                guard let self else { return }
                let watch = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        if store.phase == .downloading || store.phase == .installing {
                            let text = store.phase == .installing ? "在手机上准备分析模型（只有第一次）"
                                : "下载分析模型 \(Int(store.fraction * 100))%（\(store.received / 1_048_576)/\(store.total / 1_048_576) MB）"
                            self?.update(id, persist: false) { $0.detail = text; $0.stepDetail[$0.step.rawValue] = text }
                            self?.updateContinued()
                        }
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
                var failure: Error?
                do { try await store.ensureReady(update: fresh) } catch { failure = error }
                watch.cancel()
                self.modelTask = nil
                if let failure {
                    if failure is CancellationError || self.pausedByUser.contains(id) { self.stopped(id) }
                    else { await self.failed(id, failure.localizedDescription) }
                    return
                }
                guard self.runningId == id, let job = self.items.first(where: { $0.id == id }) else { return }
                self.analyse(job)
            }
            return
        }
        analyse(job)
    }

    private func analyse(_ job: Job) {
        let a = DeviceAnalysis(dir: dir(job), video: dir(job).appendingPathComponent(job.source), filename: job.filename, singles: job.singles)
        a.region = job.region.flatMap { try? JSON.parse($0) }.flatMap(Region.from)
        analysis = a
        let id = job.id
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let files = try await a.run { p in Task { @MainActor in self?.progress(id, p) } }
                await self?.analysed(id, files: files)
            } catch is CancellationError {
                await self?.stopped(id)
            } catch let need as ManualCourtNeeded {
                await self?.courtNeeded(id, need.message)
            } catch {
                await self?.failed(id, error.localizedDescription)
            }
        }
    }

    private func progress(_ id: String, _ p: DeviceAnalysis.Progress) {
        update(id, persist: Date().timeIntervalSince(lastSave) > 5) { j in
            if j.step != p.step {
                j.steps[j.step.rawValue] = "done"
                if let s = j.started { j.stepSeconds[j.step.rawValue] = Date().timeIntervalSince(s) - j.stepSeconds.values.reduce(0, +) }
            }
            for s in DeviceStep.allCases {
                if s == p.step { break }
                if j.steps[s.rawValue] == "pending" || j.steps[s.rawValue] == "running" { j.steps[s.rawValue] = "done" }
            }
            j.step = p.step
            j.steps[p.step.rawValue] = "running"
            j.fraction = p.fraction
            j.detail = p.detail
            j.stepDetail[p.step.rawValue] = p.detail
            if let e = p.etaSeconds { j.etaSeconds = e }
            j.note = nil
        }
        updateContinued()
        if Date().timeIntervalSince(lastServerReport) > 20 { Task { await reportServer() } }
    }

    private func analysed(_ id: String, files: [URL]) async {
        update(id) {
            for s in DeviceStep.allCases where s != .upload { if $0.steps[s.rawValue] != "skipped" { $0.steps[s.rawValue] = "done" } }
            $0.state = .uploading
            $0.step = .upload
            $0.fraction = 0
            $0.detail = "准备上传 \(files.count) 个文件"
        }
        analysis = nil
        await upload(id)
    }

    private func stopped(_ id: String) {
        analysis = nil
        runningId = nil
        UIApplication.shared.isIdleTimerDisabled = false
        update(id) { if $0.state == .running { $0.state = .paused } }
        if let job = items.first(where: { $0.id == id }), let vid = job.videoId {
            let stage = "手机上暂停在「\(job.step.label)」，打开 App 会接着分析"
            Task { _ = try? await api.data("/videos/\(vid)/device-status", method: "POST", json: ["status": "processing", "stage": stage]) }
        }
        finishBackground(success: false)
        // paused by the user: stays paused; stopped by iOS: goes on when the app is opened again
        if pausedByUser.remove(id) == nil && appActive { pump() }
    }

    /// The automatic calibration found no court: wait for the person to place it (ManualCourtView);
    /// the next recording goes on meanwhile.
    private func courtNeeded(_ id: String, _ message: String) async {
        analysis = nil
        runningId = nil
        UIApplication.shared.isIdleTimerDisabled = false
        update(id) {
            $0.state = .paused
            $0.needsCourt = true
            $0.note = "自动标定没找到球场，请点「手动标定」，把球场的角点出来。"
            $0.detail = message
        }
        if let job = items.first(where: { $0.id == id }) {
            UploadManager.shared.notify(title: "需要手动标定球场", body: "\(job.displayTitle)：自动标定没找到球场，打开 App 点「手动标定」")
            if let vid = job.videoId {
                _ = try? await api.data("/videos/\(vid)/device-status", method: "POST",
                                        json: ["status": "processing", "stage": "手机上等手动标定球场"])
            }
        }
        finishBackground(success: false)
        pump()
    }

    /// ManualCourtView saved the court: go on with the analysis.
    func courtPlaced(_ id: String) {
        update(id) { $0.needsCourt = nil; $0.note = nil; if $0.state == .paused || $0.state == .failed { $0.state = .queued; $0.error = nil } }
        pump()
    }

    private func failed(_ id: String, _ message: String) async {
        analysis = nil
        runningId = nil
        UIApplication.shared.isIdleTimerDisabled = false
        update(id) {
            $0.state = .failed
            $0.error = message
            $0.steps[$0.step.rawValue] = "failed"
        }
        if let job = items.first(where: { $0.id == id }) {
            UploadManager.shared.notify(title: "手机分析失败", body: "\(job.displayTitle)：\(message)")
            if let vid = job.videoId {
                _ = try? await api.data("/videos/\(vid)/device-status", method: "POST", json: ["status": "failed", "error": message])
            }
        }
        finishBackground(success: false)
        pump()
    }

    // MARK: upload

    /// Name on the website: the Mac's (stem stripped), pictures as JPEG.
    private func webName(_ file: URL, stem: String) -> String {
        var name = file.lastPathComponent
        if name.hasPrefix(stem + ".") { name = String(name.dropFirst(stem.count + 1)) }
        return name.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
    }

    private func upload(_ id: String) async {
        guard var job = items.first(where: { $0.id == id }) else { return }
        runningId = id
        defer { if runningId == id { runningId = nil } }
        if job.videoId == nil { await createVideo(id); job = items.first(where: { $0.id == id }) ?? job }
        guard let vid = job.videoId else {
            update(id) { $0.note = "没有网络，等有网时再传（打开 App 会自动重试）" }
            finishBackground(success: false)
            return
        }
        if job.redoOf != nil && job.redoSent != true {  // a new analysis of a video on the website: drop the old results
            var options: [String: Any] = ["mode": job.mode]
            if let r = job.region, let d = r.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) { options["region"] = o }
            do {
                _ = try await withRetry { try await self.api.data("/videos/\(vid)/device-redo", method: "POST", json: ["options": options]) }
                update(id) { $0.redoSent = true; $0.uploaded = [] }
                job = items.first(where: { $0.id == id }) ?? job
            } catch {
                update(id) { $0.note = "上传没成功（\(error.localizedDescription)），打开 App 会接着传" }
                finishBackground(success: false)
                return
            }
        }
        let stem = (job.filename as NSString).deletingPathExtension
        let results = dir(job).appendingPathComponent("results", isDirectory: true)
        let files = ((try? fm.contentsOfDirectory(at: results, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasSuffix(".device_timing.txt") && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        do {
            for (k, f) in files.enumerated() {
                var name = webName(f, stem: stem)
                if job.uploaded.contains(name) { continue }
                let size = (try? fm.attributesOfItem(atPath: f.path)[.size] as? Int) ?? 0
                if size > Self.singlePutLimit {  // the rally videos: in parts, never the whole file in memory
                    let label = "第 \(k + 1)/\(files.count) 个：\(name)"
                    try await uploadInParts(f, to: "/videos/\(vid)/results/\(name)", size: size) { done in
                        self.update(id, persist: false) {
                            $0.fraction = (Double(k) + done) / Double(max(1, files.count))
                            $0.detail = label + String(format: "（%.0f/%.0f MB）", done * Double(size) / 1e6, Double(size) / 1e6)
                        }
                    }
                    let sent = name
                    update(id) { $0.uploaded.append(sent) }
                    job = items.first(where: { $0.id == id }) ?? job
                    continue
                }
                var body = try Data(contentsOf: f)
                if name.hasSuffix(".png"), let src = CGImageSourceCreateWithData(body as CFData, nil),
                   let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let j = jpeg(img, width: 2400) {
                    body = j
                    name = String(name.dropLast(4)) + ".jpg"
                }
                update(id) { $0.fraction = Double(k) / Double(max(1, files.count)); $0.detail = "第 \(k + 1)/\(files.count) 个：\(name)" }
                var r = api.request("/videos/\(vid)/results/\(name)", method: "PUT")
                r.httpBody = body
                r.setValue(Self.mime(name), forHTTPHeaderField: "Content-Type")
                r.timeoutInterval = 300
                _ = try await withRetry { try await self.api.send(r) }
                let sent = name
                update(id) { $0.uploaded.append(sent) }
                job = items.first(where: { $0.id == id }) ?? job
            }
            update(id) { $0.detail = "告诉网站分析完了" }
            _ = try await withRetry { try await self.api.data("/videos/\(vid)/device-status", method: "POST", json: ["status": "done"]) }
            // like the Mac node: have the website write the AI report from review.request.json (best effort)
            if job.uploaded.contains("review.request.json") {
                update(id) { $0.detail = "请网站写 AI 报告" }
                var r = api.request("/videos/\(vid)/review", method: "POST", json: [String: Any]())
                r.timeoutInterval = 600
                _ = try? await api.send(r)
            }
            await uploadLabelPack(id, vid: vid)
        } catch {
            update(id) { $0.note = "上传没成功（\(error.localizedDescription)），打开 App 会接着传" }
            finishBackground(success: false)
            return
        }
        update(id) {
            $0.state = .done
            $0.finished = Date()
            $0.steps[DeviceStep.upload.rawValue] = "done"
            $0.fraction = 1
            $0.detail = "\(files.count) 个结果文件已上传"
            $0.note = nil
        }
        // the copy of the recording and the working files are big: keep only the results, and what
        // 「重跑后处理」 on this phone needs (the per-frame logs, tens of MB; DeviceRefinish)
        let d = dir(job)
        DeviceRefinish.shared.keep(from: d, videoId: vid, filename: job.filename, title: job.displayTitle, singles: job.singles)
        for name in [job.source, "people.log", "shuttle.log", "background.rgb"] { try? fm.removeItem(at: d.appendingPathComponent(name)) }
        UploadManager.shared.notify(title: "手机分析完成", body: "\(job.displayTitle) 的分析结果出来了")
        runningId = nil
        pump()
    }

    /// The stroke-type labelling material (StrokePack) to /videos/{id}/strokes/files/, then ready on the website.
    /// Best effort: the results are what counts; a failure is noted on the job and on the website.
    private func uploadLabelPack(_ id: String, vid: String) async {
        guard let job = items.first(where: { $0.id == id }) else { return }
        let pack = dir(job).appendingPathComponent("labelpack", isDirectory: true)
        let names = ["skeleton.npz", "strokes.json", StrokePack.clipName, StrokePack.stateName]  // state last: the page sees a complete set
        guard names.allSatisfy({ fm.fileExists(atPath: pack.appendingPathComponent($0).path) }) else { return }
        do {
            for name in names {
                let f = pack.appendingPathComponent(name)
                let size = (try? fm.attributesOfItem(atPath: f.path)[.size] as? Int) ?? 0
                update(id, persist: false) { $0.detail = "上传击球标注材料：\(name)（\(size / 1_000_000) MB）" }
                if size > Self.singlePutLimit {
                    try await uploadInParts(f, to: "/videos/\(vid)/strokes/files/\(name)", size: size) { _ in }
                } else {
                    var r = api.request("/videos/\(vid)/strokes/files/\(name)", method: "PUT")
                    r.httpBody = try Data(contentsOf: f)
                    r.setValue(name.hasSuffix(".mp4") ? "video/mp4" : name.hasSuffix(".json") ? "application/json" : "application/octet-stream",
                               forHTTPHeaderField: "Content-Type")
                    r.timeoutInterval = 600
                    _ = try await withRetry { try await self.api.send(r) }
                }
            }
            var stage = ""
            if let d = try? Data(contentsOf: pack.appendingPathComponent(StrokePack.stateName)),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let rows = o["strokes"] as? [[String: Any]] {
                stage = "\(rows.count) 拍，其中 \(rows.filter { ($0["needs_review"] as? Bool) == true }.count) 拍模型没把握"
            }
            _ = try await withRetry { try await self.api.data("/videos/\(vid)/strokes/device", method: "POST", json: ["status": "ready", "stage": stage]) }
            try? fm.removeItem(at: pack)
        } catch {
            _ = try? await api.data("/videos/\(vid)/strokes/device", method: "POST", json: ["status": "failed", "error": error.localizedDescription])
        }
    }

    static let singlePutLimit = 64 * 1024 * 1024  // as the Mac node: larger results go up in parts
    static let partSize = 16 * 1024 * 1024        // R2: every part but the last the same size, at least 5 MiB

    /// `POST …/multipart` → uploadId, `PUT …/multipart?uploadId=…&part=N` per 16 MiB, `POST …/multipart?uploadId=…`
    /// with the parts (cloud/README.md). A cut-off upload starts the file again.
    private func uploadInParts(_ file: URL, to base: String, size: Int, progress: @escaping (Double) -> Void) async throws {
        let created = try await withRetry { try await self.api.data(base + "/multipart", method: "POST", json: [String: Any]()) }
        guard let obj = try? JSONSerialization.jsonObject(with: created) as? [String: Any], let uploadId = obj["uploadId"] as? String else {
            throw APIError(status: 0, message: "分片上传没开始")
        }
        let q = uploadId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? uploadId
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var parts: [[String: Any]] = []
        var n = 0
        while let chunk = try handle.read(upToCount: Self.partSize), !chunk.isEmpty {
            n += 1
            var r = api.request("\(base)/multipart?uploadId=\(q)&part=\(n)", method: "PUT")
            r.httpBody = chunk
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            r.timeoutInterval = 300
            let res = try await withRetry { try await self.api.send(r) }
            guard let p = try? JSONSerialization.jsonObject(with: res) as? [String: Any], let etag = p["etag"] as? String else {
                throw APIError(status: 0, message: "第 \(n) 片没传成")
            }
            parts.append(["partNumber": n, "etag": etag])
            progress(min(1, Double(n * Self.partSize) / Double(max(size, 1))))
        }
        var done = api.request("\(base)/multipart?uploadId=\(q)", method: "POST", json: ["parts": parts])
        done.timeoutInterval = 300
        _ = try await withRetry { try await self.api.send(done) }
    }

    private func withRetry<T>(_ body: @escaping () async throws -> T) async throws -> T {
        var wait = 2.0
        for attempt in 0..<5 {
            do { return try await body() } catch let e as APIError where e.status == 0 || e.status >= 500 {
                if attempt == 4 { throw e }
                try await Task.sleep(for: .seconds(wait))
                wait *= 2
            }
        }
        throw APIError(status: 0, message: "上传失败")
    }

    static func mime(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "json": return "application/json"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "csv": return "text/csv"
        case "mp4": return "video/mp4"
        default: return "application/octet-stream"
        }
    }

    /// The job's progress for the website (same shape as the Mac node's: steps with status, percent, detail).
    private func reportServer(force: Bool = false) async {
        guard let id = runningId, let job = items.first(where: { $0.id == id }), let vid = job.videoId, job.state == .running else { return }
        if !force && Date().timeIntervalSince(lastServerReport) < 20 { return }
        lastServerReport = Date()
        let steps: [[String: Any]] = DeviceStep.allCases.map { s in
            var d: [String: Any] = ["label": s.label, "status": job.steps[s.rawValue] ?? "pending"]
            if s == job.step { d["percent"] = (job.fraction * 100).rounded() }
            if let t = job.stepDetail[s.rawValue] { d["detail"] = t }
            return d
        }
        var progress: [String: Any] = ["steps": steps, "videoSeconds": job.meta["duration"] ?? 0]
        if let s = job.started { progress["elapsedSeconds"] = Date().timeIntervalSince(s).rounded() }
        if let e = job.etaSeconds { progress["etaSeconds"] = e.rounded() }
        _ = try? await api.data("/videos/\(vid)/device-status", method: "POST",
                                json: ["status": "processing", "stage": "手机上：" + job.step.label, "progress": progress])
    }

    // MARK: user actions

    private var pausedByUser: Set<String> = []

    func pause(_ id: String) {
        guard runningId == id, analysis != nil || modelTask != nil else { return }
        pausedByUser.insert(id)
        update(id) { $0.note = "已暂停" }
        stopWork()
    }

    func resume(_ id: String) {
        update(id) { if $0.state == .paused || $0.state == .failed { $0.state = .queued; $0.error = nil; $0.note = nil } }
        pump()
    }

    /// Stop and forget a job; its record on the website is deleted too (nothing was uploaded yet) or kept (done).
    func remove(_ id: String) async {
        guard let job = items.first(where: { $0.id == id }) else { return }
        if runningId == id { pausedByUser.insert(id); stopWork(); try? await Task.sleep(for: .milliseconds(500)) }
        if job.state != .done, let vid = job.videoId { _ = try? await api.data("/videos/\(vid)", method: "DELETE") }
        try? fm.removeItem(at: dir(job))
        items.removeAll { $0.id == id }
        save()
        pump()
    }

    func clearFinished() {
        for job in items where job.state == .done { try? fm.removeItem(at: dir(job)) }
        items.removeAll { $0.state == .done }
        save()
    }

    /// 「交给 Mac」: stop here and upload the original to the Mac queue instead (the normal upload).
    func sendToMac(_ id: String) async {
        guard let job = items.first(where: { $0.id == id }) else { return }
        let src = dir(job).appendingPathComponent(job.source)
        guard fm.fileExists(atPath: src.path) else { return }
        if runningId == id { pausedByUser.insert(id); stopWork(); try? await Task.sleep(for: .milliseconds(800)) }
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        let moved = tmp.appendingPathComponent(job.filename)
        do { try fm.moveItem(at: src, to: moved) } catch { update(id) { $0.error = "拷不出原片：\(error.localizedDescription)" }; return }
        if let vid = job.videoId { _ = try? await api.data("/videos/\(vid)", method: "DELETE") }
        try? fm.removeItem(at: dir(job))
        items.removeAll { $0.id == id }
        save()
        await UploadManager.shared.add([.init(url: moved, filename: job.filename, title: job.title)], mode: job.mode)
        pump()
    }

    // MARK: app state and background time

    func appBecameActive() {
        appActive = true
        if runningId != nil { UIApplication.shared.isIdleTimerDisabled = true }
        pump()
    }

    func appWentToBackground() {
        appActive = false
        UIApplication.shared.isIdleTimerDisabled = false
        if items.contains(where: { $0.active }) { Self.scheduleLater() }
    }

    /// While the phone charges (usually overnight), iOS may give the app time to go on with paused jobs.
    static func scheduleLater() {
        let r = BGProcessingTaskRequest(identifier: laterTask)
        r.requiresExternalPower = true
        r.requiresNetworkConnectivity = ModelStore.installedDir == nil  // the models are still to be downloaded
        r.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    /// The BGProcessingTask handler (registered at launch).
    func runLater(_ task: BGTask) {
        laterBG = task
        task.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if let id = self.runningId { self.update(id) { $0.note = "充电时的后台时间用完了，下次接着分析" } }
                self.stopWork()
                Self.scheduleLater()
            }
        }
        pump()
        if runningId == nil { finishBackground(success: true) }
    }

    private func finishBackground(success: Bool) {
        if let t = laterBG {
            laterBG = nil
            if items.contains(where: { $0.active }) { Self.scheduleLater() }
            t.setTaskCompleted(success: success)
        }
        if #available(iOS 26.0, *), let t = continued as? BGContinuedProcessingTask {
            continued = nil
            t.setTaskCompleted(success: success)
        }
    }

    private func beginContinued(_ job: Job) {
        guard #available(iOS 26.0, *), continued == nil, laterBG == nil else { return }
        // one identifier per run: registering an identifier twice ends the app
        let ident = Self.continuedPrefix + job.id.prefix(8).lowercased() + "-" + String(Int(Date().timeIntervalSince1970))
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: ident, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let t = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                self.continued = t
                t.progress.totalUnitCount = 1000
                t.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        if let id = self.runningId { self.update(id) { $0.note = "iOS 停了后台分析，打开 App 会接着分析" } }
                        self.stopWork()
                        Self.scheduleLater()
                    }
                }
                self.updateContinued()
                if self.runningId == nil { self.finishBackground(success: true) }
            }
        }
        guard ok else { return }
        let r = BGContinuedProcessingTaskRequest(identifier: ident, title: "分析 \(job.displayTitle)", subtitle: "在手机上找人和球")
        r.strategy = .queue
        do { try BGTaskScheduler.shared.submit(r) } catch {
            update(job.id) { $0.note = "iOS 没有给后台时间（\(error.localizedDescription)）：请留在 App 里，或者锁屏后回来接着分析" }
        }
    }

    private func updateContinued() {
        guard #available(iOS 26.0, *), let t = continued as? BGContinuedProcessingTask,
              let id = runningId, let job = items.first(where: { $0.id == id }) else { return }
        t.progress.completedUnitCount = Int64(job.overall * 1000)
        var sub = job.step.label
        if let e = job.etaSeconds { sub += " · 还要约 \(max(1, Int((e / 60).rounded()))) 分钟" }
        t.updateTitle(t.title, subtitle: sub)
    }

    // MARK: helpers

    /// Stops the running analysis, or the model download before it (the job is then paused).
    private func stopWork() {
        if let a = analysis { a.stop(); return }
        if modelTask != nil { ModelStore.shared.cancel() }
    }

    private func update(_ id: String, persist: Bool = true, _ change: (inout Job) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        if persist { save() }
    }

    private var lastSave = Date.distantPast
    private func save() {
        lastSave = Date()
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: stateFile, options: .atomic) }
    }
}
