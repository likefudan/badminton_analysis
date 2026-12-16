import AnalysisKit
import BackgroundTasks
import Foundation
import ImageIO
import os
import UIKit

/// The recordings on this phone: analysed here (DeviceAnalysis), one after the other, and kept here.
/// Nothing is uploaded and no account is needed (the App is standalone; the website is for groups).
/// A finished job is a recording in the list (VideoStore turns it into a `Video`); its folder
/// (Application Support/device-analysis/<id>/) holds `results/` (named like the Mac's, with the
/// recording's stem in front), the rally videos, and the per-frame logs that 「重跑后处理」 needs.
/// Player names and hand-set rally winners are kept in the job and baked into the results by `refinish`.
///
/// Running in the background, as far as iOS allows it:
/// * iOS 26+: every run is a continued processing task (BGContinuedProcessingTask), so it goes on
///   when the user leaves the app or locks the phone, with iOS's own progress notice; iOS may still
///   end it (then it is paused). Since iOS 27 the Neural Engine can only be used in the background
///   with the entitlement com.apple.developer.background-tasks.continued-processing.inference (the
///   models run there). The GPU (GPUShrink) needs com.apple.developer.background-tasks.continued-processing.gpu
///   and a device that offers it (BGTaskScheduler.supportedResources); without it GPUShrink falls back
///   to the CPU (same bytes);
/// * a paused job goes on by itself when the app is opened again, or overnight while the phone is
///   charging (BGProcessingTask with external power);
/// * nothing is lost when a run is cut off: DeviceAnalysis keeps a checkpoint every 15 s.
@MainActor
final class DeviceJobs: ObservableObject {
    static let shared = DeviceJobs()
    /// Task identifiers start with the app's own bundle id (iOS requires it; the test builds BA Dev etc.
    /// have their own), matching BGTaskSchedulerPermittedIdentifiers in the Info.plist.
    nonisolated static let bundleId = Bundle.main.bundleIdentifier ?? "dev.llmat.badmintonanalysis"
    nonisolated static let laterTask = bundleId + ".analyze-later"
    nonisolated static let continuedPrefix = bundleId + ".analyze."
    nonisolated static let log = Logger(subsystem: "dev.llmat.badmintonanalysis", category: "background")
    /// The steps of an analysis (`.upload` is only still there to read jobs saved by older versions).
    nonisolated static let steps = DeviceStep.allCases.filter { $0 != .upload }

    struct Job: Codable, Identifiable, Equatable {
        /// `uploading` is from older versions (results went to the website): read as done.
        enum State: String, Codable { case queued, running, paused, uploading, done, failed }
        var id: String
        var order: Double
        var filename: String
        var title: String
        var mode: String
        var size: Int
        var meta: [String: Double]
        var source: String          // the copy of the original in the job's folder (deleted when done)
        var videoId: String?        // older versions: the record on the website (only used to move its kept logs back)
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
        var needsCourt: Bool?       // automatic calibration found no court: waits for ManualCourtView
        var redoOf: String?         // 「重新分析」 of this recording (job id): replaces it when done
        var region: String?         // the analysis region, JSON {"keep": [...], "drop": [...]} (normalised)
        var names: [String: String]?            // player id -> name, typed on the result page
        var namesWas: [String: [String]]?       // names shown before (the AI report may still use them; NameSwap)
        var rallyWinners: [String: String]?     // rally's last frame -> near | far | none, set by hand
        var rallyEdits: [RallyEdit]?            // rally starts and ends set by hand (also the labels for the rally-cut model)
        var undoneEdits: [RallyEdit]?           // taken back or replaced, but maybe still worked into the results (until the next refinish)
        var needsRefinish: Bool?    // names, rally winners or spans changed since the results were made
        var reportStale: Bool?      // the numbers the AI report was written from changed since (written again clears it)
        var resultsVersion: Int?    // goes up when the result files change (the views reload)
        var busySeconds: Double?    // time the analysis actually ran (not paused): for Pace

        /// Frames in the recording (length × frame rate).
        var frames: Double? {
            guard let d = meta["duration"], let f = meta["fps"], d > 0, f > 0 else { return nil }
            return (d * f).rounded()
        }

        var active: Bool { state == .queued || state == .running || state == .paused }
        var displayTitle: String { title.isEmpty ? filename : title }
        var singles: Bool { mode != "doubles" }
        var stem: String { (filename as NSString).deletingPathExtension }

        /// Whole job 0…1 (the frame pass is most of the time).
        var overall: Double {
            let weight: [DeviceStep: Double] = [.calibrate: 0.03, .background: 0.07, .frames: 0.70, .people: 0.02, .shuttle: 0.02,
                                                .strokes: 0.03, .points: 0.01, .technique: 0.01, .shots: 0.03, .pictures: 0.02, .video: 0.06]
            if state == .done { return 1 }
            var p = 0.0
            for s in DeviceJobs.steps {
                if s == step { p += (weight[s] ?? 0) * min(1, max(0, fraction)); break }
                p += weight[s] ?? 0
            }
            return min(1, p)
        }
    }

    @Published private(set) var items: [Job] = []
    @Published private(set) var refinishing: String?            // job id
    @Published private(set) var refinishStatus: [String: String] = [:]
    /// Making full.mp4 from the original picked again (0…1), and why it failed.
    @Published private(set) var attaching: [String: Double] = [:]
    @Published private(set) var attachError: [String: String] = [:]
    private var analysis: DeviceAnalysis?
    private var modelTask: Task<Void, Never>?   // downloading the models before the analysis
    private var runningId: String?
    private var runStart: Date?               // busySeconds of the running job are counted up to here
    private var continued: AnyObject?         // BGContinuedProcessingTask (iOS 26+)
    private var laterBG: BGTask?
    private var appActive = true
    private let fm = FileManager.default

    /// Per-frame logs of the most recent recordings, up to this many bytes together (older ones can no longer be refinished).
    static let keepLogBytes: Int64 = 3_000_000_000

    private var root: URL {
        if let demo = DemoData.dir { return demo.appendingPathComponent("jobs", isDirectory: true) }   // 界面开发用的示例数据
        let u = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("device-analysis", isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private var stateFile: URL { root.appendingPathComponent("jobs.json") }
    func dir(_ job: Job) -> URL { root.appendingPathComponent(job.id, isDirectory: true) }
    func job(_ id: String) -> Job? { items.first { $0.id == id } }

    init() {
        if let d = try? Data(contentsOf: stateFile), let list = try? JSONDecoder().decode([Job].self, from: d) { items = list }
        if DemoData.dir != nil { return }
        for i in items.indices {
            if items[i].state == .running {  // the app was closed in the middle
                items[i].state = .paused
                items[i].note = String(localized: "App 关掉时停在这里，接着分析")
            }
            if items[i].state == .uploading || items[i].step == .upload {  // older versions: analysed, results are here
                items[i].state = .done
                items[i].step = .video
                items[i].fraction = 1
                items[i].note = nil
                if items[i].finished == nil { items[i].finished = Date() }
            }
            items[i].steps[DeviceStep.upload.rawValue] = nil
        }
        moveKeptLogsBack()
        items.forEach(restoreSetAside)
        save()
        Pace.seedOnce(self)
    }

    /// Older versions kept the logs for 「重跑后处理」 in Application Support/kept/<website video id>/: back into the job folders.
    private func moveKeptLogsBack() {
        let kept = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("kept", isDirectory: true)
        guard fm.fileExists(atPath: kept.path) else { return }
        for i in items.indices {
            guard let vid = items[i].videoId else { continue }
            let from = kept.appendingPathComponent(vid, isDirectory: true)
            for name in DeviceAnalysis.refinishInputs + ["\(items[i].stem).court.json", "\(items[i].stem).court.png"] {
                let src = from.appendingPathComponent(name), dst = dir(items[i]).appendingPathComponent(name)
                if fm.fileExists(atPath: src.path) && !fm.fileExists(atPath: dst.path) { try? fm.moveItem(at: src, to: dst) }
            }
            struct Record: Decodable { var names: [String: String]? }
            if items[i].names == nil, let d = try? Data(contentsOf: from.appendingPathComponent("record.json")),
               let r = try? JSONDecoder().decode(Record.self, from: d), let n = r.names, !n.isEmpty { items[i].names = n }
        }
        try? fm.removeItem(at: kept)
    }

    var hasActive: Bool { items.contains { $0.active } }

    // MARK: adding

    private func newJob(_ clip: PickedClip, filename: String, title: String, mode: String, order: Double) async -> Job {
        let size = (try? fm.attributesOfItem(atPath: clip.url.path)[.size] as? Int) ?? 0
        let ext = (clip.filename as NSString).pathExtension.isEmpty ? "mov" : (clip.filename as NSString).pathExtension
        var job = Job(id: UUID().uuidString, order: order, filename: filename, title: title, mode: mode, size: size,
                      meta: [:], source: "source.\(ext)")
        do {
            try fm.createDirectory(at: dir(job), withIntermediateDirectories: true)
            try fm.moveItem(at: clip.url, to: dir(job).appendingPathComponent(job.source))
        } catch {
            job.state = .failed
            job.error = String(localized: "拷不进 App：\(error.localizedDescription)")
        }
        job.meta = await Clips.probe(dir(job).appendingPathComponent(job.source))
        for s in Self.steps { job.steps[s.rawValue] = "pending" }
        return job
    }

    /// Takes the picked clips (temporary copies; moved into the jobs' folders) and starts on the first.
    func add(_ clips: [PickedClip], mode: String) async {
        Notices.ask()
        let base = Date().timeIntervalSince1970
        for (k, clip) in clips.enumerated() {
            items.append(await newJob(clip, filename: clip.filename, title: clip.title, mode: clip.mode ?? mode, order: base + Double(k) / 1000))
            save()
        }
        pump()
    }

    /// 「重新分析」: the recording picked again from the photo library, with another mode or an analysis
    /// region. The old results stay until the new ones are ready; names and rally winners are kept.
    func redo(_ clip: PickedClip, video: Video, mode: String, region: [String: Any]?) async {
        Notices.ask()
        var job = await newJob(clip, filename: video.filename, title: video.title ?? "", mode: mode, order: Date().timeIntervalSince1970)
        job.redoOf = video.id
        job.region = region.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) }
        if let old = self.job(video.id) {
            job.names = old.names
            job.namesWas = old.namesWas
            job.rallyWinners = old.rallyWinners
        }
        items.append(job)
        save()
        pump()
    }

    // MARK: running

    /// Starts the next job when nothing runs. Jobs run one at a time, in the order they were added.
    func pump() {
        guard runningId == nil, DemoData.dir == nil else { return }
        guard let job = items.sorted(by: { $0.order < $1.order }).first(where: { ($0.state == .queued || $0.state == .paused) && $0.needsCourt != true }) else {
            finishBackground(success: true)
            return
        }
        run(job)
    }

    private func run(_ job: Job) {
        runningId = job.id
        runStart = nil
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
                            let text = store.phase == .installing ? String(localized: "在手机上准备分析模型（只有第一次）")
                                : String(localized: "下载分析模型 \(Int(store.fraction * 100))%（\(store.received / 1_048_576)/\(store.total / 1_048_576) MB）")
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
        runStart = Date()   // after the models are downloaded
        let a = analyser(job, video: job.source)
        analysis = a
        let id = job.id
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let files = try await a.run { p in Task { @MainActor in self?.progress(id, p) } }
                await self?.analysed(id, files: files.count)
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
        // counted as it goes, so a run the app was killed in the middle of is not lost
        let now = Date(), busy = runningId == id ? runStart.map { now.timeIntervalSince($0) } : nil
        if busy != nil { runStart = now }
        update(id, persist: Date().timeIntervalSince(lastSave) > 5) { j in
            if let busy { j.busySeconds = (j.busySeconds ?? 0) + busy }
            if j.step != p.step {
                j.steps[j.step.rawValue] = "done"
                if let s = j.started { j.stepSeconds[j.step.rawValue] = Date().timeIntervalSince(s) - j.stepSeconds.values.reduce(0, +) }
            }
            for s in Self.steps {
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
        PerfMonitor.shared.record(id, p.perf)
        updateContinued()
    }

    /// DeviceAnalysis on the job's folder, with what was set on the result page.
    private func analyser(_ job: Job, video: String) -> DeviceAnalysis {
        let a = DeviceAnalysis(dir: dir(job), video: dir(job).appendingPathComponent(video), filename: job.filename, singles: job.singles)
        a.region = job.region.flatMap { try? JSON.parse($0) }.flatMap(Region.from)
        for (k, n) in job.names ?? [:] { if let i = Int(k), !n.isEmpty { a.names[i] = n } }
        a.rallyLabels = (job.rallyWinners ?? [:]).compactMap { k, w in Int(k).map { (frame: $0, winner: w) } }.sorted { $0.frame < $1.frame }
        a.rallySpans = (job.rallyEdits ?? []).map { Points.UserSpan(startS: $0.startS, endS: $0.endS, winner: $0.winner) }
        return a
    }

    /// The run of `id` ended (done, paused, stopped, failed): its time goes into busySeconds.
    private func addBusy(_ id: String) {
        guard runningId == id, let t = runStart else { return }
        runStart = nil
        let s = Date().timeIntervalSince(t)
        update(id, persist: false) { $0.busySeconds = ($0.busySeconds ?? 0) + s }
    }

    private func analysed(_ id: String, files: Int) {
        analysis = nil
        addBusy(id)
        runningId = nil
        UIApplication.shared.isIdleTimerDisabled = false
        guard let job = job(id) else { pump(); return }
        // the copy of the recording is big (the original is in the photo library): keep the results and
        // what 「重跑后处理」 needs (the per-frame logs, tens of MB)
        for name in [job.source, "background.rgb"] { try? fm.removeItem(at: dir(job).appendingPathComponent(name)) }
        if let oldId = job.redoOf, let old = self.job(oldId) {  // the new analysis takes the old one's place
            try? fm.removeItem(at: dir(old))
            items.removeAll { $0.id == oldId }
        }
        update(id) {
            for s in Self.steps where $0.steps[s.rawValue] != "skipped" { $0.steps[s.rawValue] = "done" }
            if let s = $0.started { $0.stepSeconds[$0.step.rawValue] = max(0, Date().timeIntervalSince(s) - $0.stepSeconds.values.reduce(0, +)) }
            $0.state = .done
            $0.finished = Date()
            $0.fraction = 1
            $0.detail = String(localized: "\(files) 个结果文件")
            $0.note = nil
            $0.redoOf = nil
            $0.needsRefinish = nil
            $0.undoneEdits = nil
            $0.resultsVersion = ($0.resultsVersion ?? 0) + 1
        }
        if let j = self.job(id), let frames = j.frames, let busy = j.busySeconds { Pace.record(frames: frames, seconds: busy, height: j.meta["height"]) }
        trimLogs()
        Notices.post(title: String(localized: "分析完成"), body: String(localized: "\(job.displayTitle) 的分析结果出来了"))
        pump()
    }

    private func stoppedInBackground(_ id: String, _ note: String) {
        update(id) { $0.note = note }
        stopped(id)
        Self.scheduleLater()
    }

    private func stopped(_ id: String) {
        analysis = nil
        addBusy(id)
        runningId = nil
        UIApplication.shared.isIdleTimerDisabled = false
        update(id) { if $0.state == .running { $0.state = .paused } }
        finishBackground(success: false)
        // paused by the user: stays paused; stopped by iOS: goes on when the app is opened again
        if pausedByUser.remove(id) == nil && appActive { pump() }
    }

    /// The automatic calibration found no court: wait for the person to place it (ManualCourtView);
    /// the next recording goes on meanwhile.
    private func courtNeeded(_ id: String, _ message: String) async {
        analysis = nil
        addBusy(id)
        runningId = nil
        UIApplication.shared.isIdleTimerDisabled = false
        update(id) {
            $0.state = .paused
            $0.needsCourt = true
            $0.note = String(localized: "自动标定没找到球场，请点「手动标定」，把球场的角点出来。")
            $0.detail = message
        }
        if let job = job(id) {
            Notices.post(title: String(localized: "需要手动标定球场"), body: String(localized: "\(job.displayTitle)：自动标定没找到球场，打开 App 点「手动标定」"))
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
        Self.log.error("analysis failed (active: \(self.appActive)): \(message, privacy: .public)")
        if !appActive {
            // an error in the background is most likely iOS taking something away (Neural Engine, GPU,
            // media services): pause, and go on from the checkpoint when the app is opened again
            stoppedInBackground(id, String(localized: "在后台停下了（\(message)），打开 App 会接着分析"))
            return
        }
        analysis = nil
        addBusy(id)
        runningId = nil
        UIApplication.shared.isIdleTimerDisabled = false
        update(id) {
            $0.state = .failed
            $0.error = message
            $0.steps[$0.step.rawValue] = "failed"
        }
        if let job = job(id) { Notices.post(title: String(localized: "分析失败"), body: "\(job.displayTitle)：\(message)") }
        finishBackground(success: false)
        pump()
    }

    // MARK: the result files

    func resultsDir(_ job: Job) -> URL { dir(job).appendingPathComponent("results", isDirectory: true) }

    /// A result file by its short name (movement.json, cover.jpg, rallies.mp4 …); nil when there is none.
    func resultURL(_ id: String, _ name: String) -> URL? {
        guard let job = job(id) else { return nil }
        if name == Self.fullName {
            let u = dir(job).appendingPathComponent(name)
            return fm.fileExists(atPath: u.path) ? u : nil
        }
        let d = resultsDir(job)
        for n in ["\(job.stem).\(name)", name] {
            let u = d.appendingPathComponent(n)
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// The result files with their short names (the stem taken off, like on the website).
    func resultFiles(_ job: Job) -> [ResultFile] {
        var files = (try? fm.contentsOfDirectory(at: resultsDir(job), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let full = dir(job).appendingPathComponent(Self.fullName)
        if fm.fileExists(atPath: full.path) { files.append(full) }
        return files.compactMap { f -> ResultFile? in
            var name = f.lastPathComponent
            if name.hasPrefix(".") { return nil }
            if name.hasPrefix(job.stem + ".") { name = String(name.dropFirst(job.stem.count + 1)) }
            return ResultFile(name: name, size: (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil, contentType: nil)
        }.sorted { $0.name < $1.name }
    }

    /// Writes (or with nil removes) a text result, e.g. the AI report (review.md).
    func writeResult(_ id: String, _ name: String, text: String?) {
        guard let job = job(id) else { return }
        let u = resultsDir(job).appendingPathComponent("\(job.stem).\(name)")
        if let text { try? Data(text.utf8).write(to: u, options: .atomic) } else { try? fm.removeItem(at: u) }
        update(id) { j in
            j.resultsVersion = (j.resultsVersion ?? 0) + 1
            if name == "review.md" { j.reportStale = nil }
        }
    }

    func rename(_ id: String, title: String) {
        update(id) { $0.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// The names typed on the result page; `shown` is what the page showed before (kept so that an AI
    /// report written with the old names can be shown with the new ones).
    func setNames(_ id: String, names: [String: String], shown: [String: String]) {
        update(id) { j in
            var was = j.namesWas ?? [:]
            for (pid, old) in shown where !old.isEmpty && old != names[pid] && !(was[pid] ?? []).contains(old) { was[pid, default: []].append(old) }
            j.namesWas = was
            j.names = names
            j.needsRefinish = true
        }
    }

    /// Who won the rally that ends at `frame`: near | far, none (not a rally), let (无效回合: a rally played again
    /// from the serve, no one won it), or nil for the program's own call.
    func setRallyWinner(_ id: String, frame: Int, winner: String?) {
        update(id) { j in
            var w = j.rallyWinners ?? [:]
            w[String(frame)] = winner
            j.rallyWinners = w
            j.needsRefinish = true
        }
        writeRallyLabels(id)
    }

    // MARK: rally starts and ends set by hand

    /// Saves a rally's start and end (replacing any earlier one it overlaps). Only saved: the pages show it at once
    /// (RallyTable.lay), the statistics and rally videos wait for 「更新统计」 (`refinish`), so that many rallies can be set in a row.
    func setRallyEdit(_ id: String, _ edit: RallyEdit) {
        update(id) { j in
            func gone(_ e: RallyEdit) -> Bool { e.id == edit.id || (e.startS < edit.endS && edit.startS < e.endS) }
            j.undoneEdits = (j.undoneEdits ?? []) + (j.rallyEdits ?? []).filter { gone($0) && $0.id != edit.id }
            var list = (j.rallyEdits ?? []).filter { !gone($0) }
            list.append(edit)
            j.rallyEdits = list.sorted { $0.startS < $1.startS }
            j.needsRefinish = true
        }
        writeRallyLabels(id)
    }

    /// Who won a rally whose span was set by hand: kept with the span (its last hit may change when the span does).
    func setRallyEditWinner(_ id: String, editId: String, winner: String?) {
        update(id) { j in
            guard let i = j.rallyEdits?.firstIndex(where: { $0.id == editId }) else { return }
            j.rallyEdits?[i].winner = winner
            j.needsRefinish = true
        }
        writeRallyLabels(id)
    }

    /// 「还原」: back to the program's start and end.
    func removeRallyEdit(_ id: String, editId: String) {
        update(id) { j in
            j.undoneEdits = (j.undoneEdits ?? []) + (j.rallyEdits ?? []).filter { $0.id == editId }
            j.rallyEdits = (j.rallyEdits ?? []).filter { $0.id != editId }
            j.needsRefinish = true
        }
        writeRallyLabels(id)
    }

    /// rally_labels.json in the job's folder (not in results, which refinish rewrites): every start and end set by hand,
    /// with the program's, and the winners (by the last hit's frame: near | far | none = not a rally | let = 无效回合, a
    /// rally all the same, but no one won it). Stays on the phone; read from the app's container to train the rally-cut model.
    private func writeRallyLabels(_ id: String) {
        guard let job = job(id) else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        struct Doc: Encodable {
            var schema = "badminton.rally_labels/1"
            var video: String, durationS: Double?, fps: Double?
            var edits: [RallyEdit], winners: [String: String]
            enum CodingKeys: String, CodingKey { case schema, video, durationS = "duration_s", fps, edits, winners }
        }
        let doc = Doc(video: job.filename, durationS: job.meta["duration"], fps: job.meta["fps"], edits: job.rallyEdits ?? [],
                      winners: job.rallyWinners ?? [:])
        if let d = try? enc.encode(doc) { try? d.write(to: dir(job).appendingPathComponent("rally_labels.json"), options: .atomic) }
    }

    // MARK: the whole recording (full.mp4)

    /// The whole recording, smaller (RallyVideoWriter.fullHeight), in the job's folder; listed with the results.
    nonisolated static let fullName = "full.mp4"

    /// 调整起止 / 加一个回合 pages open now. While one is, the rally videos are not cut again: that decodes
    /// full.mp4 and encodes a few hundred MB, and dragging the picture on the page crawled while it ran
    /// (the user saves one missed rally and goes on to the next).
    nonisolated static let scrubbing = OSAllocatedUnfairLock(initialState: 0)
    nonisolated static var isScrubbing: Bool { scrubbing.withLock { $0 > 0 } }

    /// Recordings analysed before the app kept full.mp4: the original picked again from the photo library
    /// (`clip` is a copy, deleted here). Its length must match the one analysed.
    func attachOriginal(_ id: String, clip: PickedClip) async {
        defer { try? fm.removeItem(at: clip.url) }
        guard let job = job(id), attaching[id] == nil else { return }
        attachError[id] = nil
        let meta = await Clips.probe(clip.url)
        if let want = job.meta["duration"], let got = meta["duration"], abs(want - got) > 1.5 {
            attachError[id] = String(localized: "选的这段录像长 \(Fmt.clock(got))，分析的那段长 \(Fmt.clock(want))，不是同一段。")
            return
        }
        attaching[id] = 0
        defer { attaching[id] = nil }
        let firstPTS = Checkpoint.load(dir(job).appendingPathComponent("checkpoint.json"))?.firstPTS ?? 0
        let out = dir(job).appendingPathComponent(Self.fullName)
        let src = clip.url
        do {
            let d = meta["duration"] ?? job.meta["duration"] ?? 0
            try await Task.detached(priority: .userInitiated) {
                let w = RallyVideoWriter(video: src, firstPTS: firstPTS, maxHeight: RallyVideoWriter.fullHeight,
                                         bitrate: RallyVideoWriter.fullBitrate, hevc: true) { false }
                try await w.writeFull(durationS: d, to: out) { f in Task { @MainActor in DeviceJobs.shared.attaching[id] = f } }
            }.value
            update(id) { $0.resultsVersion = ($0.resultsVersion ?? 0) + 1 }
        } catch {
            attachError[id] = String(localized: "没存成：\(error.localizedDescription)")
        }
    }

    // MARK: 「重跑后处理」

    private func setAsideDir(_ job: Job) -> URL { dir(job).appendingPathComponent("results.aside", isDirectory: true) }

    /// Puts back the results set aside by `refinish`: every file the results folder does not have now.
    /// Also run when the app starts, in case it was killed in the middle.
    private func restoreSetAside(_ job: Job) {
        let aside = setAsideDir(job), results = resultsDir(job)
        guard fm.fileExists(atPath: aside.path) else { return }
        try? fm.createDirectory(at: results, withIntermediateDirectories: true)
        for f in (try? fm.contentsOfDirectory(at: aside, includingPropertiesForKeys: nil)) ?? [] {
            let to = results.appendingPathComponent(f.lastPathComponent)
            if !fm.fileExists(atPath: to.path) { try? fm.moveItem(at: f, to: to) }
        }
        try? fm.removeItem(at: aside)
    }

    /// Does this phone still have the recording's per-frame logs?
    func canRefinish(_ id: String) -> Bool {
        guard let job = job(id), job.state == .done else { return false }
        return ["people.log", "frames.json", "\(job.stem).court.json"].allSatisfy { fm.fileExists(atPath: dir(job).appendingPathComponent($0).path) }
    }

    /// Cards, statistics, strokes, points, technique and the AI report's inputs again from the logs, with
    /// the names, rally winners and spans set on the result page, and then the rally videos from full.mp4. The
    /// pictures from the video and the AI report stay as they are. Written beside the results and moved in when
    /// done, so every page goes on showing the old ones meanwhile. Something changed while it runs stays
    /// pending (needsRefinish) for the next 「更新统计」.
    func refinish(_ id: String, why: String = "") async {
        guard refinishing == nil, let job = job(id), canRefinish(id) else { return }
        refinishing = id
        defer { refinishing = nil }
        refinishStatus[id] = why.isEmpty ? String(localized: "重跑后处理") : String(localized: "重跑后处理（\(why)）")
        let a = analyser(job, video: "no-video")
        func same() -> Bool {
            self.job(id).map { ($0.rallyEdits ?? []) == (job.rallyEdits ?? []) && ($0.rallyWinners ?? [:]) == (job.rallyWinners ?? [:]) && ($0.names ?? [:]) == (job.names ?? [:]) } ?? true
        }
        restoreSetAside(job)
        let results = resultsDir(job)
        // what the AI report is written from (the statistics summary and the coach drafts): changed → say so on its tab
        func reportBasis() -> [Data?] {
            ["review.request.json", "coach.json"].map { n in (try? Data(contentsOf: results.appendingPathComponent("\(job.stem).\(n)"))) }
        }
        let basisBefore = reportBasis()
        a.resultsName = "results.new"
        let fresh = a.resultsDir
        defer { try? fm.removeItem(at: fresh) }
        do {
            let files = try await Task.detached(priority: .userInitiated) {
                try await a.refinish { p in Task { @MainActor in DeviceJobs.shared.refinishStatus[id] = p.detail } }
            }.value
            for f in files {
                let to = results.appendingPathComponent(f.lastPathComponent)
                if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: f) } else { try fm.moveItem(at: f, to: to) }
            }
            a.resultsName = "results"
            if reportBasis() != basisBefore, fm.fileExists(atPath: results.appendingPathComponent("\(job.stem).review.md").path) {
                update(id) { $0.reportStale = true }
            }
            // the new numbers show now; the rally videos take longer
            update(id) {
                let baked = Set((job.undoneEdits ?? []).map(\.id))
                $0.undoneEdits = $0.undoneEdits?.filter { !baked.contains($0.id) }
                $0.resultsVersion = ($0.resultsVersion ?? 0) + 1
            }
            // The rally videos follow the new rallies (cut again from full.mp4; a failure keeps the old ones). Not while a
            // 调整起止 page is open (stopped when one opens and done again after), and not when the rallies changed again
            // meanwhile: the next 「更新统计」 cuts them.
            var recutError: String?
            while true { do {
                refinishStatus[id] = String(localized: "重剪回合视频")
                while Self.isScrubbing { try? await Task.sleep(for: .milliseconds(500)) }
                if !same() { break }
                if try await Task.detached(priority: .utility, operation: {
                    try await a.recutRallyVideos(stopped: { DeviceJobs.isScrubbing }) { p in Task { @MainActor in DeviceJobs.shared.refinishStatus[id] = p.detail } }
                }).value { update(id) { $0.resultsVersion = ($0.resultsVersion ?? 0) + 1 } }
                break
            } catch is CancellationError where Self.isScrubbing {
                continue
            } catch {
                recutError = String(localized: "回合视频没重剪：\(error.localizedDescription)")
                break
            } }
            if same() { update(id) { $0.needsRefinish = nil } }
            refinishStatus[id] = String(localized: "重跑后处理完成，\(files.count) 个结果已更新")
            if let recutError { refinishStatus[id] = recutError }
        } catch {
            refinishStatus[id] = String(localized: "重跑后处理没成功：\(error.localizedDescription)")
        }
    }

    /// Recordings whose spots.json is being made now (the 「跑位」 page says so), and those it could not be made for.
    @Published private(set) var spotting: Set<String> = []
    private var spotsFailed: Set<String> = []

    /// spots.json (the stroke and ready positions the 「跑位」 page draws) for a recording that was analysed
    /// before the app wrote one: made from the logs when the page is opened. Nothing else in the results changes.
    func ensureSpots(_ id: String) async {
        guard DemoData.dir == nil, refinishing == nil, !spotting.contains(id), !spotsFailed.contains(id),
              let job = job(id), canRefinish(id), resultURL(id, "spots.json") == nil else { return }
        spotting.insert(id)
        defer { spotting.remove(id) }
        let a = analyser(job, video: "no-video")
        let made = await Task.detached(priority: .utility) { (try? a.addSpots()) != nil }.value
        if made { update(id) { $0.resultsVersion = ($0.resultsVersion ?? 0) + 1 } } else { spotsFailed.insert(id) }
    }

    /// Names, rally winners or spans changed since the results were made: work them in (before an AI report).
    func refinishIfNeeded(_ id: String) async {
        while refinishing != nil { try? await Task.sleep(for: .milliseconds(300)) }
        if job(id)?.needsRefinish == true { await refinish(id, why: String(localized: "名字、回合胜负或起止改了")) }
    }

    /// Drop the oldest recordings' logs beyond keepLogBytes (their results stay).
    private func trimLogs() {
        var total: Int64 = 0
        for job in items.filter({ $0.state == .done }).sorted(by: { ($0.finished ?? .distantPast) > ($1.finished ?? .distantPast) }) {
            let logs = ["people.log", "shuttle.log"].map { dir(job).appendingPathComponent($0) }
            total += logs.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            if total > Self.keepLogBytes { logs.forEach { try? fm.removeItem(at: $0) } }
        }
    }

    // MARK: user actions

    private var pausedByUser: Set<String> = []

    func pause(_ id: String) {
        guard runningId == id, analysis != nil || modelTask != nil else { return }
        pausedByUser.insert(id)
        update(id) { $0.note = String(localized: "已暂停") }
        stopWork()
    }

    func resume(_ id: String) {
        update(id) { if $0.state == .paused || $0.state == .failed { $0.state = .queued; $0.error = nil; $0.note = nil } }
        pump()
    }

    /// Stop and forget a job, or delete a finished recording with its results (the original in the photo library stays).
    func remove(_ id: String) async {
        guard let job = job(id) else { return }
        if runningId == id { pausedByUser.insert(id); stopWork(); try? await Task.sleep(for: .milliseconds(500)) }
        try? fm.removeItem(at: dir(job))
        items.removeAll { $0.id == id }
        save()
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
                if let id = self.runningId { self.update(id) { $0.note = String(localized: "充电时的后台时间用完了，下次接着分析") } }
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
                Self.log.notice("continued task started \(ident, privacy: .public)")
                Self.note("started \(ident)")
                t.progress.totalUnitCount = 1000
                t.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        Self.log.notice("continued task expired")
                        Self.note("expired")
                        if let id = self.runningId { self.update(id) { $0.note = String(localized: "iOS 停了后台分析，打开 App 会接着分析") } }
                        self.stopWork()
                        Self.scheduleLater()
                    }
                }
                self.updateContinued()
                if self.runningId == nil { self.finishBackground(success: true) }
            }
        }
        guard ok else { Self.log.error("register \(ident, privacy: .public) failed"); return }
        let r = BGContinuedProcessingTaskRequest(identifier: ident, title: String(localized: "分析 \(job.displayTitle)"), subtitle: String(localized: "在手机上找人和球"))
        r.strategy = .queue
        // the GPU in the background (GPUShrink), where the phone offers it; otherwise the CPU does that step
        let gpu = BGTaskScheduler.supportedResources.contains(.gpu)
        if gpu { r.requiredResources = .gpu }
        Self.log.notice("background GPU supported: \(gpu)")
        Self.note("submit \(ident) gpu supported=\(gpu) resources=\(BGTaskScheduler.supportedResources.rawValue)")
        do { try BGTaskScheduler.shared.submit(r); Self.log.notice("submitted \(ident, privacy: .public)") } catch {
            Self.log.error("submit \(ident, privacy: .public) failed: \(error, privacy: .public)")
            update(job.id) { $0.note = String(localized: "iOS 没有给后台时间（\(error.localizedDescription)）：请留在 App 里，或者锁屏后回来接着分析") }
        }
    }

    private func updateContinued() {
        guard #available(iOS 26.0, *), let t = continued as? BGContinuedProcessingTask,
              let id = runningId, let job = items.first(where: { $0.id == id }) else { return }
        t.progress.completedUnitCount = Int64(job.overall * 1000)
        var sub = job.step.label
        if let e = job.etaSeconds { sub += String(localized: " · 还要约 \(max(1, Int((e / 60).rounded()))) 分钟") }
        t.updateTitle(t.title, subtitle: sub)
    }

    // MARK: helpers

    /// A line in Documents/background.log (the phone's system log can't be read from the Mac without
    /// root; this file can be copied off with devicectl). Kept under 64 KB.
    nonisolated static func note(_ line: String) {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("background.log")
        var text = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
        if text.utf8.count > 64_000 { text = String(text.suffix(32_000)) }
        text += ISO8601DateFormatter().string(from: Date()) + " " + line + "\n"
        try? text.write(to: u, atomically: true, encoding: .utf8)
    }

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
        if DemoData.dir != nil { return }
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: stateFile, options: .atomic) }
    }
}

/// A rally's start and end set by hand on the result page (seconds in the recording).
struct RallyEdit: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var startS: Double
    var endS: Double
    /// The program's start and end of this rally; nil for a rally the program did not find.
    var programStartS: Double?
    var programEndS: Double?
    /// near | far | none | let set together with the span (so the call stays with the rally when its last hit changes).
    var winner: String?
    var at = Date()

    enum CodingKeys: String, CodingKey {
        case id, startS = "start_s", endS = "end_s", programStartS = "program_start_s", programEndS = "program_end_s", winner, at
    }
}
