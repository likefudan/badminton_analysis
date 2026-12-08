import AVKit
import SwiftUI

/// 逐拍分析: technique.json compared with pro references, with each noted stroke's pictures
/// (shot.<frame>.jpg) and slow-motion clip (shot.<frame>.mp4). Port of the website's techniqueCard.
struct StrokesTab: View {
    let video: Video
    @EnvironmentObject var model: ResultModel

    static let labels: [String: (String, String, Int)] = [
        "contact_height": ("击球点", "", 2), "stance": ("步幅", "", 2), "knee_deg": ("膝角", "°", 0),
        "trunk_lean": ("前倾", "°", 0), "disguise": ("像杀球", "", 2),
    ]

    var body: some View {
        let doc = model.technique ?? .null
        let strokes = doc["strokes"].array.filter { $0["ok"].truthy }
        if strokes.isEmpty {
            if video.has("movement.json") {
                Text("这段录像没有逐拍分析：要找到击球、认出类型有把握的拍才有。").font(.subheadline).foregroundStyle(.secondary).card()
            } else { WaitingNote(video: video) }
        } else {
            content(doc, strokes)
        }
    }

    private func content(_ doc: JSONValue, _ strokes: [JSONValue]) -> some View {
        let noted = doc["noted_metrics"].array.compactMap(\.string)
        let keys = (noted.isEmpty ? ["contact_height", "stance", "knee_deg", "trunk_lean", "disguise"] : noted).filter { Self.labels[$0] != nil }
        let ref = doc["reference_summary"]
        let names = model.names(video)
        var order: [String] = []
        var byPlayer: [String: [JSONValue]] = [:]
        for r in strokes {
            let pid = r["player_id"].string ?? "?"
            if byPlayer[pid] == nil { order.append(pid) }
            byPlayer[pid, default: []].append(r)
        }
        let skipped = doc["strokes"].array.count - strokes.count
        return VStack(alignment: .leading, spacing: 14) {
            SectionTitle("击球动作（和职业比）")
            ForEach(order, id: \.self) { pid in
                let rs = byPlayer[pid] ?? []
                let who = names[pid] ?? rs.first?["player_name"].string ?? "\(pid) 号"
                VStack(alignment: .leading, spacing: 12) {
                Text("\(who) · \(rs.count) 拍").font(.headline)
                let rows = tableRows(rs, keys: keys, ref: ref)
                if !rows.isEmpty {
                    GridTable(header: ["类型", "指标", "你", "职业", "偏离"], rows: rows) { r, c in c == 4 && !rows[r][4].isEmpty }
                }
                let notedStrokes = rs.filter { !$0["notes"].array.isEmpty }
                if !notedStrokes.isEmpty {
                    Text("有提示的 \(notedStrokes.count) 拍（点时间跳到视频，点图片慢放）").font(.footnote).foregroundStyle(.secondary)
                    ForEach(notedStrokes.indices, id: \.self) { i in
                        Divider()
                        StrokeNote(video: video, stroke: notedStrokes[i])
                    }
                }
                }
                .card()
            }
            Text("只看近端球员，比的是中位数。击球点 = 手腕高出肩多少，步幅 = 两脚间距，都以躯干长（肩到髋）为单位；像杀球 = 吊球的引拍和自己杀球的差别，1 左右说明看不出来。「偏离」= 低于职业第 10 或高于第 90 百分位的拍数。职业参考：14 场职业单打转播的近端球员。击球类型是模型认的，可能有错"
                 + (skipped > 0 ? "；另有 \(skipped) 拍关节看不清或类型可能判错，没有算" : "") + "。手腕速度、转体、起跳、发力顺序受机位影响大，算了但没列出。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func tableRows(_ rs: [JSONValue], keys: [String], ref: JSONValue) -> [[String]] {
        var groups: [String] = []
        var byGroup: [String: [JSONValue]] = [:]
        for r in rs {
            let g = r["group"].string ?? "?"
            if byGroup[g] == nil { groups.append(g) }
            byGroup[g, default: []].append(r)
        }
        var rows: [[String]] = []
        for g in groups {
            let gs = byGroup[g] ?? []
            var first = true
            for k in keys {
                let vals = gs.compactMap { $0["metrics"][k].double }
                if vals.isEmpty { continue }
                if !ref[g].isNull && ref[g][k].isNull { continue }
                let (label, unit, d) = Self.labels[k]!
                let pro = ref[g][k]["p50"].double
                let off = gs.filter { r in r["percentiles"][k].double.map { $0 <= 10 || $0 >= 90 } ?? false }.count
                let deg = unit == "°" ? "°" : ""
                rows.append([first ? "\(g) \(gs.count)拍" : "", label, Fmt.num(median(vals), d) + deg,
                             pro.map { Fmt.num($0, d) + deg } ?? "—", off > 0 ? "\(off)拍" : ""])
                first = false
            }
        }
        return rows
    }

    private func median(_ xs: [Double]) -> Double? {
        let a = xs.filter(\.isFinite).sorted()
        guard !a.isEmpty else { return nil }
        let m = a.count / 2
        return a.count % 2 == 1 ? a[m] : (a[m - 1] + a[m]) / 2
    }
}

private struct StrokeNote: View {
    let video: Video
    let stroke: JSONValue
    @EnvironmentObject var model: ResultModel
    @State private var playing = false

    var body: some View {
        let frame = stroke["frame"].int ?? -1
        let t = stroke["time_s"].double ?? 0
        let jpg = "shot.\(frame).jpg", mp4 = "shot.\(frame).mp4"
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Button(Fmt.clock(t)) { model.seek(video, t) }.font(.subheadline.monospacedDigit())
                Text("**\(stroke["type"].string ?? "")：**\(stroke["notes"].array.compactMap(\.string).joined(separator: "；"))")
                    .font(.subheadline)
            }
            if video.has(jpg) {
                if playing, video.has(mp4) {
                    LoopingClip(player: model.player(video, mp4))
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .onTapGesture { playing = false }
                } else {
                    RemoteImage(videoId: video.id, name: jpg, size: video.result(jpg)?.size)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .onTapGesture { if video.has(mp4) { playing = true } }
                }
                Text(playing ? "慢放这一拍（点画面回到截图）" : video.has(mp4) ? "引拍 · 击球 · 随挥（点图片慢放）" : "引拍 · 击球 · 随挥")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Muted, looping, 0.4× playback of a stroke clip.
private struct LoopingClip: View {
    let player: AVPlayer
    @State private var observer: NSObjectProtocol?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear {
                player.isMuted = true
                player.seek(to: .zero)
                player.playImmediately(atRate: 0.4)
                observer = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { _ in
                    player.seek(to: .zero)
                    player.playImmediately(atRate: 0.4)
                }
            }
            .onDisappear {
                player.pause()
                if let observer { NotificationCenter.default.removeObserver(observer) }
            }
    }
}
