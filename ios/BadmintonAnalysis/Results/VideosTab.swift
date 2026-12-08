import AVKit
import Photos
import SwiftUI

/// 视频: the result videos (track + skeleton, skeleton only, rallies only, longest rallies),
/// streamed with the Bearer header; each can be saved to Photos.
struct VideosTab: View {
    let video: Video
    @EnvironmentObject var model: ResultModel

    static let order: [(String, String)] = [
        ("combined.mp4", "羽毛球轨迹 + 骨架"), ("skeleton.mp4", "骨架视频"),
        ("rallies.mp4", "只有回合的精简版"), ("longest.mp4", "最长的几个回合"),
    ]

    var body: some View {
        let list = Self.order.compactMap { name, title in video.result(name).map { ($0, title) } }
        if list.isEmpty {
            WaitingNote(video: video)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(list, id: \.0.name) { r, title in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(title).font(.headline)
                        VideoPlayer(player: model.player(video, r.name))
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        SaveVideoButton(video: video, file: r)
                    }
                    .card(padding: 12)
                }
            }
        }
    }
}

struct SaveVideoButton: View {
    let video: Video
    let file: ResultFile
    @State private var state: String?
    @State private var busy = false

    var body: some View {
        HStack {
            Button(busy ? "正在取视频…" : "存到相册" + (file.size.map { "（\(Fmt.bytes($0))）" } ?? "")) { Task { await save() } }
                .buttonStyle(.soft).controlSize(.small).disabled(busy)
            if let state { Text(state).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { state = "没有相册权限：到「设置」里打开"; return }
            var r = URLRequest(url: APIClient.shared.resultURL(video.id, file.name))
            for (k, v) in APIClient.shared.authHeaders { r.setValue(v, forHTTPHeaderField: k) }
            let (tmp, res) = try await URLSession.shared.download(for: r)
            guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw APIError(status: 0, message: "下载失败") }
            let stem = video.displayTitle.replacingOccurrences(of: #"[\\/:*?"<>|]+"#, with: " ", options: .regularExpression)
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)_\(file.name)")
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.moveItem(at: tmp, to: dst)
            defer { try? FileManager.default.removeItem(at: dst) }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: dst)
            }
            state = "已存到相册"
        } catch {
            state = "没存上：" + error.localizedDescription
        }
    }
}
