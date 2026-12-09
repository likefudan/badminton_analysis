import AVFoundation
import SwiftUI

/// One video's result files, loaded like the website's renderDetail: movement.json (overview),
/// technique.json (逐拍分析), points.json + rally labels (回合和得失分), plus result videos.
@MainActor
final class ResultModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case overview, strokes, cards, review, videos, process
        var id: String { rawValue }
        var label: String {
            switch self {
            case .overview: return "数据概览"
            case .strokes: return "逐拍分析"
            case .cards: return "跑位分析"
            case .review: return "AI 报告"
            case .videos: return "视频"
            case .process: return "处理"
            }
        }
    }

    let videoId: String
    @Published var tab: Tab = .overview
    @Published var movement: JSONValue?
    @Published var technique: JSONValue?
    @Published var points: JSONValue?
    @Published var rallyLabels: [String: String] = [:]   // frame → near | far | none
    @Published var report: String?
    @Published var answers: String?
    @Published var ai: AIInfo?
    @Published var message: String?
    /// 夜场风格：每次「跳到视频」加一，结果页滚回顶部的播放器。
    @Published var seekTick = 0
    private var loadedKey = ""
    private var reviewKey = ""
    private var players: [String: AVPlayer] = [:]
    private let api = APIClient.shared

    init(videoId: String) { self.videoId = videoId }

    /// Names: typed on the website/app > baked into the Mac's results (「球员 1」).
    func names(_ v: Video) -> [String: String] {
        var n: [String: String] = [:]
        for p in movement?["players"].array ?? [] {
            if let id = p["id"].string, let name = p["name"].string, !name.isEmpty { n[id] = name }
        }
        for (k, val) in v.playerNames ?? [:] { n[k] = val }
        return n
    }

    func bakedNames() -> [String: String] {
        var n: [String: String] = [:]
        for p in movement?["players"].array ?? [] {
            if let id = p["id"].string, let name = p["name"].string, !name.isEmpty { n[id] = name }
        }
        return n
    }

    func load(_ v: Video, canEdit: Bool) async {
        let key = v.results.filter { !$0.name.hasPrefix("review.") }.map { "\($0.name):\($0.size ?? 0)" }.joined(separator: "|")
        if key != loadedKey {
            loadedKey = key
            async let mv = json(v, "movement.json")
            async let tq = json(v, "technique.json")
            async let pt = json(v, "points.json")
            (movement, technique, points) = await (mv, tq, pt)
            if points != nil, let l = try? await api.get(JSONValue.self, "/videos/\(v.id)/rally-labels") {
                rallyLabels = l["labels"].object.compactMapValues { $0["winner"].string }
            }
        }
        await loadReview(v)
        if canEdit, ai == nil { ai = try? await api.get(AIInfo.self, "/ai") }
    }

    private func json(_ v: Video, _ name: String) async -> JSONValue? {
        guard v.has(name), let d = try? await api.resultData(v.id, name) else { return nil }
        return JSONValue.parse(d)
    }

    func loadReview(_ v: Video, force: Bool = false) async {
        let md = v.result("review.md"), qa = v.result("review.qa.md")
        let key = "\(md?.size ?? -1)|\(qa?.size ?? -1)"
        if key == reviewKey && !force { return }
        reviewKey = key
        func text(_ name: String) async -> String? {
            guard let d = try? await api.resultData(v.id, name) else { return nil }
            return String(data: d, encoding: .utf8)
        }
        report = md != nil ? await text("review.md") : nil
        answers = qa != nil ? await text("review.qa.md") : nil
    }

    // MARK: result videos

    func player(_ v: Video, _ name: String) -> AVPlayer {
        if let p = players[name] { return p }
        let asset = DemoData.resultFile(v.id, name).map { AVURLAsset(url: $0) }
            ?? AVURLAsset(url: api.resultURL(v.id, name), options: ["AVURLAssetHTTPHeaderFieldsKey": api.authHeaders])
        let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        players[name] = p
        return p
    }

    func pauseAll() { players.values.forEach { $0.pause() } }

    /// 「点时间跳到视频」: open the 视频 tab and play the track+skeleton video from 1.5 s earlier.
    func seek(_ v: Video, _ t: Double) {
        guard let name = ["combined.mp4", "skeleton.mp4"].first(where: v.has) ?? v.results.first(where: { $0.name.hasSuffix(".mp4") && !$0.name.hasPrefix("shot.") })?.name else { return }
        if Theme.isNight { seekTick += 1 } else { tab = .videos }
        let p = player(v, name)
        p.seek(to: CMTime(seconds: max(0, t - 1.5), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        p.play()
    }
}

/// AI 报告 is written with the names at the time (「球员 1」 or old names): swap in today's names, like the website.
enum NameSwap {
    private static let zh = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]

    static func apply(_ text: String, _ v: Video) -> String {
        let now = v.playerNames ?? [:], was = v.playerNamesWas ?? [:]
        var pats: [(String, String, Int)] = []
        for (id, name) in now {
            pats.append(("球员\\s?\(NSRegularExpression.escapedPattern(for: id))(?!\\d)", name, 99))
            if let n = Int(id), zh.indices.contains(n) { pats.append(("球员\(zh[n])(?![一二三四五六七八九十])", name, 99)) }
            for old in was[id] ?? [] where !old.isEmpty && old != name && old.range(of: "^球员\\s?\\d+$", options: .regularExpression) == nil {
                pats.append((NSRegularExpression.escapedPattern(for: old), name, old.count))
            }
        }
        guard !pats.isEmpty else { return text }
        pats.sort { $0.2 > $1.2 }
        guard let re = try? NSRegularExpression(pattern: pats.map { "(\($0.0))" }.joined(separator: "|")) else { return text }
        let ns = text as NSString
        var out = ""
        var at = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            let i = (1...pats.count).first { m.range(at: $0).location != NSNotFound }
            out += i.map { pats[$0 - 1].1 } ?? ns.substring(with: m.range)
            at = m.range.location + m.range.length
        }
        return out + ns.substring(from: at)
    }
}
