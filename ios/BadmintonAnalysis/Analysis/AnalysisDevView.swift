import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Developer screen: analyse the players of a recording on the phone, with the court
/// calibration the Mac made (<name>.court.json, put into the app's Documents folder from the Mac
/// with devicectl or picked from Files), and compare the result files with the Mac's.
@MainActor
final class AnalysisDevStore: ObservableObject {
    @Published var courts: [URL] = []
    @Published var court: URL?
    @Published var movie: URL?
    @Published var movieName = ""
    @Published var progress = OnDeviceAnalysis.Progress()
    @Published var running = false
    @Published var message: String?
    @Published var output: OnDeviceAnalysis.Output?
    @Published var singles = false
    private var job: OnDeviceAnalysis?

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

    var stem: String { court.map { String($0.lastPathComponent.dropLast(".court.json".count)) } ?? "video" }

    func start() {
        guard let movie, let court else { return }
        output = nil
        message = nil
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        let stem = self.stem, singles = self.singles
        let dir = Self.documents.appendingPathComponent("results").appendingPathComponent(stem)
        Task.detached(priority: .userInitiated) {
            do {
                let json = try Data(contentsOf: court)
                let a = try OnDeviceAnalysis(video: movie, stem: stem, courtJSON: json, singles: singles)
                await MainActor.run { self.job = a }
                let out = try await a.run(into: dir) { p in Task { @MainActor in self.progress = p } }
                await MainActor.run { self.output = out }
            } catch is CancellationError {
                await MainActor.run { self.message = "已停止" }
            } catch {
                await MainActor.run { self.message = "分析失败：\(error.localizedDescription)" }
            }
            await MainActor.run {
                self.running = false
                self.job = nil
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    func stop() { job?.cancel() }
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
                if store.courts.isEmpty {
                    Text("App 的文稿里还没有 court.json").foregroundStyle(.secondary)
                } else {
                    Picker("court.json", selection: $store.court) {
                        ForEach(store.courts, id: \.self) { Text($0.lastPathComponent).tag(Optional($0)) }
                    }
                }
                Button("从“文件”选 court.json") { importing = true }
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
                        .disabled(store.movie == nil || store.court == nil)
                }
                if let m = store.message { Text(m).foregroundStyle(.red) }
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
