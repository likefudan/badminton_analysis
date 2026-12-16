import AVFoundation
import SwiftUI

/// One recording's result files, read from the job folder on this phone like the website's renderDetail: movement.json (overview),
/// technique.json (逐拍分析), points.json + rally labels (回合和得失分), plus result videos.
@MainActor
final class ResultModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case overview, strokes, cards, review
        var id: String { rawValue }
    }

    let videoId: String
    @Published var tab: Tab = .overview
    @Published var movement: JSONValue?
    @Published var technique: JSONValue?
    @Published var points: JSONValue? { didSet { builtTable = nil } }
    /// cut.json: which rallies the rally videos were cut from (results made before it existed have none).
    @Published var cut: JSONValue?
    @Published var rallyLabels: [String: String] = [:] { didSet { builtTable = nil } }   // frame → near | far | none
    /// Rally starts and ends set by hand (shown at once; worked into the results by 「更新统计」), and those taken back since.
    @Published var rallyEdits: [RallyEdit] = [] { didSet { builtTable = nil } }
    private var undoneEdits: [RallyEdit] = [] { didSet { builtTable = nil } }
    /// strokes.json: the hits (their times are drawn on the 调整起止 page).
    @Published var strokes: JSONValue? { didSet { builtTable = nil } }
    @Published var report: String?
    @Published var answers: String?
    @Published var ai: AIInfo?
    @Published var message: String?
    /// 点时间跳到视频时加一，结果页滚回顶部的播放器。
    @Published var seekTick = 0
    private var loadedKey = ""
    private var reviewKey = ""
    private var players: [String: AVPlayer] = [:]
    private let jobs = DeviceJobs.shared

    init(videoId: String) { self.videoId = videoId }

    /// Names: typed on the result page > baked into the results (「球员 1」).
    /// The rallies and points with the calls and hand-set spans of this phone.
    /// Kept until one of them changes: the pages read it on every redraw (each line of progress while the statistics are worked out again).
    var table: RallyTable? {
        if builtTable == nil { builtTable = points.map { RallyTable(doc: $0, labels: rallyLabels, edits: rallyEdits, undone: undoneEdits, hitTimes: hitTimes) } }
        return builtTable
    }
    private var builtTable: RallyTable?

    /// Rallies whose call does not match who served next (the winner of a point serves the next one).
    func serveClashes(_ t: RallyTable) -> [RallyTable.ServeClash] {
        let hits = (strokes?["strokes"].array ?? []).compactMap { h in h["time_s"].double.map { ($0, h["side"].string) } }
        return t.serveClashes(servers: t.servers(hits: hits, fps: points?["fps"].double ?? 30))
    }

    /// Every hit's time (s).
    var hitTimes: [Double] { (strokes?["strokes"].array ?? []).compactMap { $0["time_s"].double } }

    /// Saves a rally's start and end and shows it at once; the statistics follow with 「更新统计」.
    func saveEdit(_ edit: RallyEdit) {
        jobs.setRallyEdit(videoId, edit)
        readEdits()
    }

    /// Who won a rally (near | far | none | let), by its last hit's frame and, for a span set by hand, with the span too.
    /// nil takes the call back (the program's own again).
    func setWinner(_ r: RallyTable.Row, _ winner: String?) {
        let frame = r.labelFrame ?? r.lastFrame
        rallyLabels[String(frame)] = winner
        jobs.setRallyWinner(videoId, frame: frame, winner: winner)
        if let eid = r.editId, let i = rallyEdits.firstIndex(where: { $0.id == eid }) {
            rallyEdits[i].winner = winner
            jobs.setRallyEditWinner(videoId, editId: eid, winner: winner)
        }
    }

    func undoEdit(_ id: String) {
        jobs.removeRallyEdit(videoId, editId: id)
        readEdits()
    }

    private func readEdits() {
        rallyEdits = jobs.job(videoId)?.rallyEdits ?? []
        undoneEdits = jobs.job(videoId)?.undoneEdits ?? []
    }

    func names(_ v: Video) -> [String: String] {
        var n: [String: String] = [:]
        for p in movement?["players"].array ?? [] {
            if let id = p["id"].string, let name = p["name"].string, !name.isEmpty { n[id] = L10n.name(name) }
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
            async let ct = json(v, "cut.json")
            async let sk = json(v, "strokes.json")
            let oldCut = cut
            (movement, technique, points, cut, strokes) = await (mv, tq, pt, ct, sk)
            // the rally videos were cut again (after rally starts and ends changed): new players for the new files
            if oldCut != nil, oldCut != cut {
                for n in ["rallies.mp4", "longest.mp4"] { players[n]?.pause(); players[n] = nil }
            }
            rallyLabels = jobs.job(v.id)?.rallyWinners ?? [:]
            readEdits()
        }
        await loadReview(v)
    }

    /// The account's AI report quota (only when signed in; the report is optional).
    func loadQuota() async { ai = try? await APIClient.shared.get(AIInfo.self, "/app/review") }

    private func json(_ v: Video, _ name: String) async -> JSONValue? {
        guard v.has(name), let u = jobs.resultURL(v.id, name), let d = try? Data(contentsOf: u) else { return nil }
        return JSONValue.parse(d)
    }

    func loadReview(_ v: Video, force: Bool = false) async {
        let md = v.result("review.md"), qa = v.result("review.qa.md")
        let key = "\(md?.size ?? -1)|\(qa?.size ?? -1)"
        if key == reviewKey && !force { return }
        reviewKey = key
        func text(_ name: String) async -> String? {
            guard let u = jobs.resultURL(v.id, name), let d = try? Data(contentsOf: u) else { return nil }
            return String(data: d, encoding: .utf8)
        }
        report = md != nil ? await text("review.md") : nil
        answers = qa != nil ? await text("review.qa.md") : nil
    }

    // MARK: result videos

    func player(_ v: Video, _ name: String) -> AVPlayer {
        if let p = players[name] { return p }
        let p = jobs.resultURL(v.id, name).map { AVPlayer(url: $0) } ?? AVPlayer()
        players[name] = p
        return p
    }

    func pauseAll() { players.values.forEach { $0.pause() } }

    /// A new main video (full.mp4 made from the original picked again): drop the players so the page makes new ones.
    func resetPlayers() { pauseAll(); players = [:] }

    /// 「点时间跳到视频」：从 1.5 秒前开始放顶部的视频。
    func seek(_ v: Video, _ t: Double) { playMain(v, at: t - 1.5) }
}

/// AI 报告 is written with the names at the time (「球员 1」 or old names): swap in today's names, like the website.
enum NameSwap {
    private static let zh = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]

    static func apply(_ text: String, _ v: Video) -> String {
        let now = v.playerNames ?? [:], was = v.playerNamesWas ?? [:]
        var pats: [(String, String, Int)] = []
        for (id, name) in now {
            pats.append(("球员\\s?\(NSRegularExpression.escapedPattern(for: id))(?!\\d)", name, 99))
            // the report written in English or Traditional Chinese calls them Player N / 球員 N
            pats.append(("(?:Player|球員)\\s?\(NSRegularExpression.escapedPattern(for: id))(?!\\d)", name, 99))
            if let n = Int(id), zh.indices.contains(n) { pats.append(("球员\(zh[n])(?![一二三四五六七八九十])", name, 99)) }
            for old in was[id] ?? [] where !old.isEmpty && old != name && old.range(of: "^(?:球员|球員|Player)\\s?\\d+$", options: .regularExpression) == nil {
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
