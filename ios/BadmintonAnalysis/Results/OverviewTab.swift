import SwiftUI

/// 数据概览: who the players are (names editable), headline numbers, player table, points.
struct OverviewTab: View {
    let video: Video
    let edit: Bool
    @EnvironmentObject var model: ResultModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PlayersBox(video: video, edit: edit)
            if let mv = model.movement {
                StatsBox(mv: mv, names: model.names(video))
            } else if !video.has("movement.json") {
                WaitingNote(video: video)
            }
            if let pts = model.points {
                PointsCard(video: video, doc: pts, names: model.names(video), edit: edit)
            }
        }
    }
}

private let sideZh = ["near": "近端", "far": "远端"]

struct PlayersBox: View {
    let video: Video
    let edit: Bool
    @EnvironmentObject var model: ResultModel
    @EnvironmentObject var store: VideoStore
    @State private var inputs: [String: String] = [:]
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
            .onAppear { inputs = video.playerNames ?? [:] }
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
            }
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
        do {
            try await APIClient.shared.data("/videos/\(video.id)/players", method: "PUT", json: body)
            if video.source == "device" && DeviceRefinish.shared.has(video.id) {
                note = "已保存，这台手机正在用新名字重画卡片。"
                await store.refresh()
                if let v = store.videos.first(where: { $0.id == video.id }) { await DeviceRefinish.shared.run(v, why: "球员名字改了") }
                note = DeviceRefinish.shared.status[video.id]
            } else {
                note = video.source == "device" ? "已保存。卡片上的名字要在分析这段录像的手机上「重跑后处理」才会变。"
                    : "已保存。卡片图片上的名字没有变，想换的话点「处理」里的「重跑后处理」。"
            }
            await store.refresh()
        } catch {
            note = "保存失败：" + error.localizedDescription
        }
    }
}

struct StatsBox: View {
    let mv: JSONValue
    let names: [String: String]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                kpi(Fmt.clock(mv["duration_s"].double ?? 0), "录像时长", "timer")
                kpi(String(mv["rallies"].array.count), "回合", "arrow.triangle.2.circlepath")
                kpi(Fmt.clock(mv["in_play_s"].double ?? 0), "回合内时间", "figure.badminton")
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("跑动")
                GridTable(header: ["球员", "跑动", "平均速度", "最快"], rows: mv["players"].array.map { p in
                    let id = p["id"].string ?? "?"
                    return [
                        names[id] ?? p["name"].string ?? "\(id) 号",
                        p["distance_m"].double.map { "\(Int($0.rounded())) 米" } ?? "—",
                        p["mean_speed_mps"].double.map { String(format: "%.1f 米/秒", $0) } ?? "—",
                        p["max_speed_mps"].double.map { String(format: "%.1f 米/秒", $0) } ?? "—",
                    ]
                })
            }
            .card()
        }
    }

    private func kpi(_ value: String, _ label: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).font(.subheadline).foregroundStyle(Theme.accent)
            Text(value).font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }
}
