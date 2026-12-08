import PhotosUI
import SwiftUI

/// Pick clips from Photos (originals, not transcoded), choose singles/doubles, upload in the picked order.
struct UploadSheet: View {
    @EnvironmentObject var uploads: UploadManager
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
                    Text("可以一次选多段，按选的顺序上传和排队。传的是原片（4K60 每分钟约 600 MB），建议连 Wi‑Fi。")
                }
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
            .navigationTitle("上传录像")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("上传") { Task { await start() } }.disabled(picked.isEmpty || busy != nil)
                }
            }
            .interactiveDismissDisabled(busy != nil)
        }
    }

    private func start() async {
        UserDefaults.standard.set(mode, forKey: "uploadMode")
        error = nil
        var clips: [UploadManager.Picked] = []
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
        await uploads.add(clips, mode: mode)
    }
}

/// The original file from Photos, keeping its name (IMG_1234.MOV) for the website and the Mac.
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
