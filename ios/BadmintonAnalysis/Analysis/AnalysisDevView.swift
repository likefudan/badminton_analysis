import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Developer screen: analyse the players of a recording on the phone and compare the result
/// files with the Mac's. The court is calibrated on the phone (CourtAutoCalibration, as the Mac
/// node does it), or taken from a <name>.court.json the Mac made (put into the app's Documents
/// folder with devicectl or picked from Files).
@MainActor
final class AnalysisDevStore: ObservableObject {
    @Published var courts: [URL] = []
    @Published var court: URL?
    @Published var movie: URL?
    @Published var movieName = ""
    var movieStem = "video"
    @Published var progress = OnDeviceAnalysis.Progress()
    @Published var running = false
    @Published var message: String?
    @Published var output: OnDeviceAnalysis.Output?
    @Published var singles = false
    @Published var autoCourt = true
    @Published var autoResult: CourtAutoCalibration.Result?
    private var job: OnDeviceAnalysis?
    private var calJob: CourtAutoCalibration?

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    func refreshCourts() {
        let fm = FileManager.default
        var found: [URL] = []
        if let e = fm.enumerator(at: Self.documents, includingPropertiesForKeys: nil) {
            for case let u as URL in e where u.lastPathComponent.hasSuffix(".court.json") && !u.path.contains("/results/") {
                found.append(u)
            }
        }
        courts = found.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if court == nil || !courts.contains(court!) { court = courts.first }
    }

    func importCourt(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let dst = Self.documents.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dst)
        do {
            try FileManager.default.copyItem(at: url, to: dst)
            refreshCourts()
            court = dst
        } catch {
            message = "拷不进来：\(error.localizedDescription)"
        }
    }

    func pick(_ item: PhotosPickerItem) {
        message = "从相册拷原片…"
        if let old = movie { try? FileManager.default.removeItem(at: old) }
        movie = nil
        Task {
            do {
                guard let m = try await item.loadTransferable(type: PickedMovie.self) else { message = nil; return }
                movie = m.url
                movieStem = (m.originalName as NSString).deletingPathExtension
                let mb = Double((try? FileManager.default.attributesOfItem(atPath: m.url.path)[.size] as? Int) ?? 0) / 1e6
                let asset = AVURLAsset(url: m.url)
                let secs = (try? await asset.load(.duration).seconds) ?? 0
                var when = ""
                if let d = try? await asset.load(.creationDate), let date = try? await d.load(.dateValue) {
                    let f = DateFormatter()
                    f.dateFormat = "M月d日 HH:mm"
                    when = f.string(from: date) + "，"
                }
                movieName = String(format: "%@，%@%d 分 %02d 秒，%.0f MB", m.originalName, when, Int(secs) / 60, Int(secs) % 60, mb)
                message = nil
            } catch {
                message = "拷原片失败：\(error.localizedDescription)"
            }
        }
    }

    var stem: String {
        if autoCourt { return movieStem }
        return court.map { String($0.lastPathComponent.dropLast(".court.json".count)) } ?? "video"
    }

    var canStart: Bool { movie != nil && (autoCourt || court != nil) }

    func start() {
        guard let movie, autoCourt || court != nil else { return }
        let court = self.court, auto = autoCourt
        output = nil
        message = nil
        autoResult = nil
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        let stem = self.stem, singles = self.singles
        let dir = Self.documents.appendingPathComponent("results").appendingPathComponent(stem)
        Task.detached(priority: .userInitiated) {
            do {
                var json: Data
                var calNote: [String] = []
                if auto {
                    let cal = CourtAutoCalibration(video: movie)
                    await MainActor.run { self.calJob = cal }
                    let c0 = Date()
                    let res = try await cal.run { text, f in
                        Task { @MainActor in
                            self.progress = OnDeviceAnalysis.Progress(frame: Int(f * 100), total: 100, stage: "自动标定球场：" + text)
                        }
                    }
                    let secs = Date().timeIntervalSince(c0)
                    json = res.courtJSON
                    calNote = ["球场标定（手机）：\(res.summary)，用时 \(String(format: "%.1f", secs)) 秒"]
                        + res.attempts.map { "  第 \($0.timeS) 秒：\($0.message)（\(String(format: "%.1f", $0.seconds)) 秒）" }
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try json.write(to: dir.appendingPathComponent("\(stem).court.json"))
                    try Data(calNote.joined(separator: "\n").utf8).write(to: dir.appendingPathComponent("\(stem).autocal.txt"))
                    if let img = res.preview, let png = pngData(img) { try png.write(to: dir.appendingPathComponent("\(stem).court.png")) }
                    await MainActor.run { self.autoResult = res; self.calJob = nil }
                } else {
                    json = try Data(contentsOf: court!)
                }
                let a = try OnDeviceAnalysis(video: movie, stem: stem, courtJSON: json, singles: singles)
                await MainActor.run { self.job = a }
                var out = try await a.run(into: dir) { p in Task { @MainActor in self.progress = p } }
                if !calNote.isEmpty {
                    out.timing = calNote.joined(separator: "\n") + "\n" + out.timing
                    try? Data(out.timing.utf8).write(to: dir.appendingPathComponent("\(stem).device_timing.txt"))
                    for name in ["\(stem).court.png", "\(stem).autocal.txt"] {
                        let u = dir.appendingPathComponent(name)
                        if FileManager.default.fileExists(atPath: u.path), !out.files.contains(u) { out.files.append(u) }
                    }
                }
                let finished = out
                await MainActor.run { self.output = finished }
            } catch is CancellationError {
                await MainActor.run { self.message = "已停止" }
            } catch {
                await MainActor.run { self.message = "分析失败：\(error.localizedDescription)" }
            }
            await MainActor.run {
                self.running = false
                self.job = nil
                self.calJob = nil
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    func stop() { calJob?.cancel(); job?.cancel() }
}

struct AnalysisDevView: View {
    @StateObject private var store = AnalysisDevStore()
    @State private var picked: PhotosPickerItem?
    @State private var importing = false

    var body: some View {
        List {
            Section {
                Text("在手机上跑检测、骨架、跟踪、跑动和站位（每 2 帧一次，和 Mac 一样），结果文件和 Mac 的同名。球场标定先用 Mac 的 court.json。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("1. 球场标定") {
                Toggle("在手机上自动标定", isOn: $store.autoCourt)
                if store.autoCourt {
                    Text("和 Mac 一样：先看第 1 秒，不够好再看录像的 50%、25%、75%、10%、90% 处，每处取 5 帧的中值找白线。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    if store.courts.isEmpty {
                        Text("App 的文稿里还没有 court.json").foregroundStyle(.secondary)
                    } else {
                        Picker("court.json", selection: $store.court) {
                            ForEach(store.courts, id: \.self) { Text($0.lastPathComponent).tag(Optional($0)) }
                        }
                    }
                    Button("从“文件”选 court.json") { importing = true }
                }
                Toggle("单打", isOn: $store.singles)
            }
            Section("2. 录像") {
                PhotosPicker(store.movie == nil ? "从相册选录像" : "换一段录像", selection: $picked,
                             matching: .videos, preferredItemEncoding: .current)
                if store.movie != nil { Text(store.movieName).font(.callout) }
            }
            Section("3. 分析") {
                if store.running {
                    ProgressView(value: store.progress.fraction) {
                        Text(store.progress.stage)
                    } currentValueLabel: {
                        Text(progressText)
                    }
                    Button("停止", role: .destructive) { store.stop() }
                } else {
                    Button("开始分析 \(store.stem)") { store.start() }
                        .disabled(!store.canStart)
                }
                if let m = store.message { Text(m).foregroundStyle(.red) }
            }
            if let cal = store.autoResult {
                Section("球场标定（\(cal.confidencePct)%）") {
                    Text(cal.summary).font(.caption)
                    ForEach(Array(cal.attempts.enumerated()), id: \.offset) { _, a in
                        Text("第 \(String(format: "%g", a.timeS)) 秒：\(a.message)").font(.caption2)
                    }
                    if let img = cal.preview { Image(decorative: img, scale: 1).resizable().scaledToFit() }
                }
            }
            if let out = store.output {
                Section("结果（\(String(format: "%.1f", out.seconds / 60)) 分钟）") {
                    Text(out.timing).font(.caption.monospaced())
                    ForEach(out.summary, id: \.self) { Text($0).font(.caption) }
                    Button("复制耗时") { UIPasteboard.general.string = out.timing }
                    ShareLink("分享结果文件", items: out.files)
                    ForEach(out.files.filter { $0.pathExtension == "png" }, id: \.self) { u in
                        if let img = UIImage(contentsOfFile: u.path) {
                            Image(uiImage: img).resizable().scaledToFit()
                        }
                    }
                }
            }
        }
        .navigationTitle("手机分析球员")
        .onAppear { store.refreshCourts() }
        .onChange(of: picked) { _, item in if let item { store.pick(item) } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
            if case let .success(url) = r { store.importCourt(url) }
        }
    }

    var progressText: String {
        let p = store.progress
        var s = "\(p.frame)/\(p.total) 帧 · \(String(format: "%.1f", p.framesPerSecond)) 帧/秒"
        if p.framesPerSecond > 0 && p.total > p.frame {
            s += " · 还要约 \(String(format: "%.0f", Double(p.total - p.frame) / p.framesPerSecond / 60)) 分钟"
        }
        return s
    }
}

/// PNG bytes of a picture.
func pngData(_ img: CGImage) -> Data? {
    let data = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dst, img, nil)
    return CGImageDestinationFinalize(dst) ? data as Data : nil
}
