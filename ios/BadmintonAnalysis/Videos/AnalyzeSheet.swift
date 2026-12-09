import PhotosUI
import SwiftUI

/// Pick clips from Photos (originals, not transcoded), choose singles/doubles, analyse them on this phone in the picked order.
struct AnalyzeSheet: View {
    @EnvironmentObject var jobs: DeviceJobs
    @ObservedObject private var models = ModelStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [PhotosPickerItem] = []
    @State private var mode = UserDefaults.standard.string(forKey: "uploadMode") ?? "doubles"
    @State private var busy: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PhotosPicker(selection: $picked, maxSelectionCount: 20, selectionBehavior: .ordered,
                                 matching: .videos, preferredItemEncoding: .current) {
                        Label(picked.isEmpty ? "从相册选录像" : "已选 \(picked.count) 段（点这里重选）", systemImage: "video.badge.plus")
                    }
                } footer: {
                    Text("可以一次选多段，按选的顺序一段一段分析。录像和结果都只留在这台手机里，不上传。")
                }
                Section("在这台 iPhone 上分析") {
                    Text("10 分钟的 4K60 录像大约要 30 分钟，手机会发热。离开 App 或锁屏后 iOS 一般会让它继续（锁屏上能看到进度）；被系统停下的话，回到 App 或者充电时会从停下的地方接着分析。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !models.isReady { modelSection }
                Section("打法") {
                    Picker("打法", selection: $mode) {
                        Text("双打").tag("doubles")
                        Text("单打").tag("singles")
                    }
                    .pickerStyle(.segmented)
                }
                if let busy { Section { HStack { ProgressView(); Text(busy) } } }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("分析录像")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始分析") { Task { await start() } }.disabled(picked.isEmpty || busy != nil)
                }
            }
            .interactiveDismissDisabled(busy != nil)
            .task { if !models.isReady { await models.check() } }
        }
    }

    /// The app comes without the analysis models: the first analysis on this iPhone downloads them (ModelStore).
    private var modelSection: some View {
        Section {
            switch models.phase {
            case .downloading, .installing:
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: models.fraction)
                    Text(models.phase == .installing ? "在手机上准备模型…"
                         : "已下载 \(models.received / 1_048_576)/\(models.total / 1_048_576) MB")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Text(message).font(.footnote).foregroundStyle(.red)
            default:
                EmptyView()
            }
        } header: {
            Text("分析模型")
        } footer: {
            Text("第一次分析要先下载分析模型（不用登录）\(models.pendingBytes.map { $0 > 0 ? "（约 \(max(1, $0 / 1_048_576)) MB，建议连 Wi‑Fi）" : "" } ?? "（约 200 MB，建议连 Wi‑Fi）")，下载完自动开始分析；断了会从断的地方接着下。以后不用再下。")
        }
    }

    private func start() async {
        UserDefaults.standard.set(mode, forKey: "uploadMode")
        error = nil
        var clips: [PickedClip] = []
        for (i, item) in picked.enumerated() {
            busy = "从相册取原片 \(i + 1)/\(picked.count)…"
            do {
                guard let movie = try await item.loadTransferable(type: OriginalMovie.self) else { continue }
                clips.append(.init(url: movie.url, filename: movie.filename, title: ""))
            } catch {
                self.error = "第 \(i + 1) 段取不出来：\(error.localizedDescription)"
            }
        }
        busy = nil
        guard !clips.isEmpty else { return }
        dismiss()
        await jobs.add(clips, mode: mode)
    }
}

/// The original file from Photos, keeping its name (IMG_1234.MOV).
struct OriginalMovie: Transferable {
    let url: URL
    let filename: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let name = received.file.lastPathComponent
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let dst = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return OriginalMovie(url: dst, filename: name)
        }
    }
}
