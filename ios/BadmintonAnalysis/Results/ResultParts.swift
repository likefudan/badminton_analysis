import Photos
import SwiftUI

// 结果页里几处共用的小控件：球员名字、分析用时、存视频到相册、没有结果时的提示。

private let sideZh = ["near": "近端", "far": "远端"]

/// Shown in a tab while there is nothing to show yet.
struct WaitingNote: View {
    let video: Video
    var body: some View {
        Text(video.jobStatus == "archived"
             ? "这一段的结果已经清理。"
             : "这段录像没有这一项结果。")
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.title3.bold()) }
}

struct PlayersBox: View {
    let video: Video
    let edit: Bool
    @EnvironmentObject var model: ResultModel
    @EnvironmentObject var store: VideoStore
    @State private var inputs: [String: String] = [:]
    @State private var levels: [String: String] = [:]
    @State private var note: String?
    @State private var saving = false

    private var list: [JSONValue] { model.movement?["players"].array ?? [] }
    private var pic: ResultFile? { video.results.first { $0.name == "players.png" || $0.name == "players.jpg" } }

    var body: some View {
        if pic != nil || !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("球员是谁")
                if let pic { ZoomableResultImage(videoId: video.id, name: pic.name, size: pic.size) }
                if edit && !list.isEmpty { editor } else { readOnly }
            }
            .card()
            .onAppear { inputs = video.playerNames ?? [:]; levels = video.playerLevels ?? [:] }
        }
    }

    private func side(_ p: JSONValue) -> String { p["side"].string.flatMap { sideZh[$0] } ?? "" }

    private var readOnly: some View {
        let names = model.names(video)
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(list.indices, id: \.self) { i in
                let id = list[i]["id"].string ?? "?"
                Text("**\(id) 号** \(side(list[i]))：\(names[id] ?? "球员 \(id)")")
            }
        }
    }

    private var editor: some View {
        let baked = model.bakedNames()
        return VStack(alignment: .leading, spacing: 8) {
            Text("照着上面图里的编号填名字，空着就还叫「球员 N」。名字只属于这一段录像。")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(list.indices, id: \.self) { i in
                let id = list[i]["id"].string ?? "?"
                HStack {
                    Text("\(id) 号" + (side(list[i]).isEmpty ? "" : " · " + side(list[i]))).frame(width: 90, alignment: .leading)
                    TextField(baked[id] ?? "球员 \(id)", text: Binding(get: { inputs[id] ?? "" }, set: { inputs[id] = String($0.prefix(20)) }))
                        .textFieldStyle(.roundedBorder)
                }
                // 水平：教练报告里的训练按它换成容易些或难一些的做法；「进阶」就是训练的原样。选了马上生效，不用重新分析
                Picker("\(id) 号的水平", selection: Binding(get: { levels[id] ?? "" }, set: { v in
                    levels[id] = v.isEmpty ? nil : v
                    DeviceJobs.shared.setLevel(video.id, player: id, level: v.isEmpty ? nil : v)
                })) {
                    Text("入门").tag("入门"); Text("进阶").tag(""); Text("熟练").tag("熟练")
                }
                .pickerStyle(.segmented).padding(.leading, 98)
                .accessibilityIdentifier("level-\(id)")
            }
            Text("水平只影响教练报告里的训练怎么做：入门给容易些的做法，熟练给难一些的。")
                .font(.footnote).foregroundStyle(.secondary)
            Button(saving ? "保存中…" : "保存名字") { Task { await save() } }
                .buttonStyle(.soft).disabled(saving)
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func save() async {
        let names = model.names(video)
        var body: [String: [String: String]] = ["names": [:], "shown": [:]]
        for p in list {
            guard let id = p["id"].string else { continue }
            let v = (inputs[id] ?? "").trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { body["names"]![id] = v }
            body["shown"]![id] = names[id] ?? "球员 \(id)"
        }
        saving = true
        defer { saving = false }
        let jobs = DeviceJobs.shared
        jobs.setNames(video.id, names: body["names"]!, shown: body["shown"]!)
        if jobs.canRefinish(video.id) {
            note = "已保存，正在用新名字重画卡片。"
            await jobs.refinish(video.id, why: "球员名字改了")
            note = jobs.refinishStatus[video.id]
        } else {
            note = "已保存。这台手机上没有这段录像的逐帧结果了，卡片图片上的名字不会变。"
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
                Text("分析用时 " + Fmt.dur(total) + (p.videoSeconds.map { "（录像 \(Fmt.dur($0))）" } ?? "")).font(.footnote).foregroundStyle(.secondary)
                ForEach(steps, id: \.self) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(Self.icon[s.status] ?? "○").frame(width: 16)
                                .foregroundStyle(s.status == "failed" ? .red : s.status == "done" ? .green : .secondary)
                            Text(s.label)
                            Spacer()
                            Text(s.status == "skipped" ? "跳过" : s.seconds.map { Fmt.dur($0) } ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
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
        ("combined.mp4", "羽毛球轨迹 + 骨架"), ("skeleton.mp4", "骨架视频"),
        ("rallies.mp4", "只有回合的精简版"), ("longest.mp4", "最长的几个回合"),
    ]

    var body: some View {
        HStack {
            Button(busy ? "正在存…" : "存到相册" + (file.size.map { "（\(Fmt.bytes($0))）" } ?? "")) { Task { await save() } }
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
            guard let src = DeviceJobs.shared.resultURL(video.id, file.name) else { state = "找不到这个视频"; return }
            let stem = video.displayTitle.replacingOccurrences(of: #"[\\/:*?"<>|]+"#, with: " ", options: .regularExpression)
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)_\(file.name)")
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: src, to: dst)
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
