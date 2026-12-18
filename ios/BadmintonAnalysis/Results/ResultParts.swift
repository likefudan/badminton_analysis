import Photos
import SwiftUI

// 结果页里几处共用的小控件：球员名字、分析用时、存视频到相册、没有结果时的提示。



/// Shown in a tab while there is nothing to show yet.
struct WaitingNote: View {
    let video: Video
    var body: some View {
        Text(video.jobStatus == "archived"
             ? "这一段的结果已经清理。"
             : "这段录像没有这一项结果。")
            .font(.ui(size: 15)).foregroundStyle(Night.secondary)
            .nightCard(radius: 20)
    }
}

/// 「球员名字」那一页：上面是带编号的图，下面一行一个人。
struct PlayersBox: View {
    let video: Video
    @EnvironmentObject var model: ResultModel
    @State private var inputs: [String: String] = [:]
    @State private var note: String?
    @State private var saving = false
    @State private var saved = 0
    @FocusState private var typing: String?

    private var list: [JSONValue] { model.movement?["players"].array ?? [] }
    private var ids: [String] { list.map { $0["id"].string ?? "?" } }
    private var pic: ResultFile? { video.results.first { $0.name == "players.png" || $0.name == "players.jpg" } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let pic {
                ZoomableResultImage(videoId: video.id, name: pic.name, size: pic.size)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            if list.isEmpty {
                WaitingNote(video: video)
            } else {
                Text("照着上面图里的编号填名字，空着就用衣着称呼（比如「白衣黑短裤白鞋」）。名字只属于这一段录像。")
                    .font(.ui(size: 14)).foregroundStyle(Night.secondary).padding(.horizontal, 4)
                fields
                Button(saving ? "保存中…" : "保存名字") { Task { await save() } }
                    .buttonStyle(NightPrimaryButtonStyle(height: 52)).opacity(saving ? 0.5 : 1).disabled(saving)
                if let note { Text(note).font(.ui(size: 14)).foregroundStyle(Night.secondary).padding(.horizontal, 4) }
            }
        }
        .sensoryFeedback(.success, trigger: saved)
        .onAppear { inputs = video.playerNames ?? [:] }
    }

    private var fields: some View {
        let baked = model.bakedNames()
        return NightGroup {
            ForEach(list.indices, id: \.self) { i in
                let id = ids[i], side = list[i]["side"].string
                HStack(spacing: 12) {
                    Text(id).font(Night.num(15)).foregroundStyle(Night.onSide)
                        .frame(minWidth: 30, minHeight: 30).background(Night.side(side), in: Circle())
                    TextField(text: Binding(get: { inputs[id] ?? "" }, set: { inputs[id] = String($0.prefix(20)) }),
                              prompt: Text(verbatim: baked[id].map(L10n.name) ?? L10n.player(id)).foregroundStyle(Night.dim)) { Text("\(id) 号") }
                        .font(.ui(size: 17, weight: .semibold)).foregroundStyle(Night.text)
                        .autocorrectionDisabled()
                        .focused($typing, equals: id)
                        .submitLabel(i + 1 < list.count ? .next : .done)
                        .onSubmit { typing = i + 1 < list.count ? ids[i + 1] : nil }
                    if let side { Text(L10n.side(side)).font(.ui(size: 13)).foregroundStyle(Night.secondary).fixedSize() }
                }
                .padding(.horizontal, 16).frame(minHeight: 60)
                .contentShape(Rectangle())
                .onTapGesture { typing = id }
            }
        }
    }

    private func save() async {
        let names = model.names(video)
        var body: [String: [String: String]] = ["names": [:], "shown": [:]]
        for p in list {
            guard let id = p["id"].string else { continue }
            let v = (inputs[id] ?? "").trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { body["names"]![id] = v }
            body["shown"]![id] = names[id] ?? "球员 \(id)"   // 写进结果文件的默认名字和 Mac 上一样，显示时再翻译
        }
        typing = nil
        saving = true
        defer { saving = false }
        saved += 1
        let jobs = DeviceJobs.shared
        jobs.setNames(video.id, names: body["names"]!, shown: body["shown"]!)
        if jobs.canRefinish(video.id) {
            note = String(localized: "已保存，正在用新名字重画卡片。")
            await jobs.refinish(video.id, why: String(localized: "球员名字改了"))
            note = jobs.refinishStatus[video.id]
        } else {
            note = String(localized: "已保存。这台手机上没有这段录像的逐帧结果了，卡片图片上的名字不会变。")
        }
    }
}

/// The steps of the finished analysis and how long each took.
struct StepsView: View {
    let video: Video

    static let icon = ["done": "✓", "running": "●", "pending": "○", "skipped": "–", "failed": "✕"]

    var body: some View {
        if let p = video.job?.progress, let steps = p.steps {
            VStack(alignment: .leading, spacing: 6) {
                let total = steps.reduce(0) { $0 + ($1.seconds ?? 0) }
                Text(String(localized: "分析用时 \(Fmt.dur(total))") + (p.videoSeconds.map { String(localized: "（录像 \(Fmt.dur($0))）") } ?? "")).font(.footnote).foregroundStyle(.secondary)
                ForEach(steps, id: \.self) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(Self.icon[s.status] ?? "○").frame(width: 16)
                                .foregroundStyle(s.status == "failed" ? .red : s.status == "done" ? .green : .secondary)
                            Text(s.label)
                            Spacer()
                            Text(s.status == "skipped" ? String(localized: "跳过") : s.seconds.map { Fmt.dur($0) } ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        if let d = s.detail, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).padding(.leading, 22) }
                    }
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

    /// 能存到相册的视频，按这个顺序列出来。
    static let order: [(String, String)] = [
        ("combined.mp4", String(localized: "羽毛球轨迹 + 骨架")), ("skeleton.mp4", String(localized: "骨架视频")),
        ("rallies.mp4", String(localized: "只有回合的精简版")), ("longest.mp4", String(localized: "最长的几个回合")),
    ]

    var body: some View {
        HStack {
            Button(busy ? String(localized: "正在存…") : file.size.map { String(localized: "存到相册（\(Fmt.bytes($0))）") } ?? String(localized: "存到相册")) { Task { await save() } }
                .buttonStyle(.soft).controlSize(.small).disabled(busy)
            if let state { Text(state).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { state = String(localized: "没有相册权限：到「设置」里打开"); return }
            guard let src = DeviceJobs.shared.resultURL(video.id, file.name) else { state = String(localized: "找不到这个视频"); return }
            let stem = video.displayTitle.replacingOccurrences(of: #"[\\/:*?"<>|]+"#, with: " ", options: .regularExpression)
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)_\(file.name)")
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: src, to: dst)
            defer { try? FileManager.default.removeItem(at: dst) }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: dst)
            }
            state = String(localized: "已存到相册")
        } catch {
            state = String(localized: "没存上：\(error.localizedDescription)")
        }
    }
}
