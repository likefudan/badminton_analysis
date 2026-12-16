import AVFoundation
import AVKit
import SwiftUI

/// Which rally the 调整起止 page opens on (or a gap where a rally was missed).
struct RallyEditStart: Identifiable, Hashable {
    var id: String { "\(editId ?? "-")|\(startS)|\(endS)" }
    var n: Int?                 // 第几个回合; nil: a rally the program did not find
    var startS: Double
    var endS: Double
    var programStartS: Double?
    var programEndS: Double?
    var editId: String?
    var winner: String?
    var lastFrame: Int?

    init(row r: RallyTable.Row) {
        n = r.n > 0 ? r.n : nil
        startS = r.startS
        endS = r.endS
        programStartS = r.programFound ? r.programStartS : nil
        programEndS = r.programFound ? r.programEndS : nil
        editId = r.editId
        winner = r.labelWinner
        lastFrame = r.raw.isNull ? nil : r.lastFrame
    }

    /// A rally the program missed, around `at` and between the rallies on either side.
    /// In a short gap the span still fits between the two rallies (else saving it would move the next rally instead).
    init(missedAt at: Double, after lo: Double, before hi: Double) {
        let a = min(max(lo + 0.2, at - 3), max(lo, hi - 1.2)), b = min(hi - 0.2, max(a + 2, at + 7))
        startS = a
        endS = min(max(a + 1, b), max(hi, a + 1))
    }
}

/// The result page's timeline when the main video is the whole recording (full.mp4): a thin bar over the whole
/// recording (the white box is the part shown below) and a minute around the playhead where every rally is drawn
/// from its start to its end, gaps left dark. Tap a rally to jump to its start; drag left or right to move through
/// the video; under it, the rally the playhead is in with 调整起止, or 这里漏了一个回合 between rallies.
struct FullTimeline: View {
    struct Span: Equatable {
        var row: Int            // index in the table's rows
        var n: Int
        var hits: Int
        var start: Double
        var end: Double
        var color: Color
        var edited: Bool
    }

    let spans: [Span]
    let player: AVPlayer
    let fallbackDuration: Double
    let adjust: (Int) -> Void                       // row index
    let missed: (Double, Double, Double) -> Void    // at, after, before

    @StateObject private var clock = PlayerClock()
    @State private var drag: Double?
    @State private var dragFrom: Double?
    @State private var wasPlaying = false
    @State private var scrub = Scrubber()

    static let window = 60.0
    private let zoomH: CGFloat = 56

    private var duration: Double { max(1, clock.duration > 0 ? clock.duration : fallbackDuration) }
    private var now: Double { min(duration, max(0, drag ?? clock.time)) }

    /// The minute shown below: around the playhead, inside the recording.
    private var shown: (Double, Double) {
        let w = min(Self.window, duration)
        let a = min(max(0, now - w / 2), duration - w)
        return (a, a + w)
    }

    /// The rally the playhead is in (a little before its start counts too).
    private var current: Int? { spans.firstIndex { $0.start - 0.3 <= now && now <= $0.end + 0.05 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            overview
            zoom
            HStack {
                Text(Fmt.clock(shown.0))
                Spacer()
                Text("前后一分钟 · 深色是不在回合里")
                Spacer()
                Text(Fmt.clock(shown.1))
            }
            .font(.ui(size: 12).monospacedDigit()).foregroundStyle(Night.dim).lineLimit(1).minimumScaleFactor(0.8)
            status.padding(.top, 6)
        }
        .sensoryFeedback(trigger: current) { _, new in drag == nil || new == nil ? nil : .selection }   // dragging into a rally
        .onAppear { clock.attach(player) }
        .onChange(of: ObjectIdentifier(player)) { _, _ in clock.attach(player) }
    }

    // MARK: the two bars

    private var overview: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3).fill(Night.track).frame(height: 10).offset(y: 7)
                ForEach(spans.indices, id: \.self) { i in
                    let s = spans[i]
                    Rectangle().fill(s.color)
                        .frame(width: max(1.5, CGFloat((s.end - s.start) / duration) * w), height: 10)
                        .offset(x: CGFloat(s.start / duration) * w, y: 7)
                }
                let (a, b) = shown
                RoundedRectangle(cornerRadius: 4).stroke(Night.text, lineWidth: 1.5)
                    .frame(width: max(6, CGFloat((b - a) / duration) * w), height: 16)
                    .offset(x: CGFloat(a / duration) * w, y: 4)
            }
            .frame(width: w, height: 24, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if drag == nil { wasPlaying = player.rate > 0; player.pause() }
                let t = Double(min(1, max(0, v.location.x / w))) * duration
                drag = t
                seek(t, exact: false)
            }.onEnded { _ in endDrag() })
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel("整段录像")
        .accessibilityValue(Fmt.clock(now))
    }

    private var zoom: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            let (a, b) = shown
            let x = { (t: Double) in CGFloat((t - a) / (b - a)) * w }
            let cur = current
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(Night.surface).frame(width: w, height: zoomH - 16).offset(y: 8)
                ForEach(spans.indices.filter { spans[$0].end > a && spans[$0].start < b }, id: \.self) { i in
                    let s = spans[i]
                    let on = cur == i
                    let x0 = max(0, x(s.start)), x1 = min(w, x(s.end))
                    let h = on ? zoomH : zoomH - 20
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(s.color)
                        .overlay {
                            if on { RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Night.text, lineWidth: 2) }
                        }
                        .overlay {
                            if x1 - x0 > 22 {
                                Text("\(s.n)").font(.ui(size: 11, weight: .semibold)).foregroundStyle(Night.onSide)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if s.edited && x1 - x0 > 14 {
                                Image(systemName: "pencil").font(.ui(size: 8, weight: .bold)).foregroundStyle(Night.onSide).padding(3)
                            }
                        }
                        .frame(width: max(3, x1 - x0), height: h)
                        .offset(x: x0, y: (zoomH - h) / 2)
                }
                VStack(spacing: 0) {
                    Circle().fill(Color.white).frame(width: 12, height: 12)
                    Capsule().fill(Color.white).frame(width: 3, height: zoomH - 8)
                }
                .frame(width: 16)
                .shadow(color: .black.opacity(0.7), radius: 2)
                .offset(x: x(now) - 8, y: -4)
                .allowsHitTesting(false)
            }
            .frame(width: w, height: zoomH, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { p in
                let t = a + Double(p.x / w) * (b - a)
                if let i = spans.firstIndex(where: { $0.start <= t && t <= $0.end }) { go(spans[i].start - 0.5) } else { go(t) }
            }
            // drag the minute like a film strip: to the left goes on in the video
            .gesture(DragGesture(minimumDistance: 8).onChanged { v in
                if dragFrom == nil { dragFrom = now; wasPlaying = player.rate > 0; player.pause() }
                let t = min(duration, max(0, (dragFrom ?? now) - Double(v.translation.width / w) * (b - a)))
                drag = t
                seek(t, exact: false)
            }.onEnded { _ in endDrag() })
        }
        .frame(height: zoomH)
        .accessibilityElement()
        .accessibilityLabel("回合时间条")
        .accessibilityValue(statusText.0)
        .accessibilityAdjustableAction { dir in step(dir == .increment ? 1 : -1) }
    }

    // MARK: under the bars

    private var statusText: (String, String) {
        if let i = current {
            let s = spans[i]
            return (String(localized: "回合 \(s.n) · \(s.hits) 拍"), String(localized: "\(Fmt.clockTenths(s.start)) 到 \(Fmt.clockTenths(s.end)) · \(Int((s.end - s.start).rounded())) 秒"))
        }
        return (String(localized: "不在回合里"), "\(Fmt.clock(now)) / \(Fmt.clock(duration))")
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusText.0).font(.ui(size: 15, weight: .bold)).foregroundStyle(Night.text).lineLimit(1)
                    Text(statusText.1).font(.ui(size: 13).monospacedDigit()).foregroundStyle(Night.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let i = current {
                    Button("调整起止") { player.pause(); adjust(spans[i].row) }.buttonStyle(NightOutlineButtonStyle())
                } else {
                    Button("这里漏了一个回合") {
                        player.pause()
                        let lo = spans.last { $0.end <= now }?.end ?? 0
                        let hi = spans.first { $0.start >= now }?.start ?? duration
                        missed(now, lo, hi)
                    }
                    .buttonStyle(NightOutlineButtonStyle())
                }
            }
            HStack(spacing: 8) {
                stepButton("‹ 上一个回合", -1)
                stepButton("下一个回合 ›", 1)
            }
        }
    }

    private func stepButton(_ title: LocalizedStringKey, _ d: Int) -> some View {
        Button { step(d) } label: {
            Text(title).font(.ui(size: 13)).foregroundStyle(Night.soft)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Night.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: moving

    private func seek(_ t: Double, exact: Bool) {
        scrub.seek(player, min(duration, max(0, t)), tolerance: exact ? 0 : 0.15)
    }

    private func go(_ t: Double) {
        let to = min(duration, max(0, t))
        clock.time = to
        seek(to, exact: true)
        player.play()
    }

    private func endDrag() {
        guard let t = drag else { return }
        clock.time = t
        seek(t, exact: true)
        drag = nil
        dragFrom = nil
        if wasPlaying { player.play() }
    }

    /// The next or the previous rally (from the playhead).
    private func step(_ d: Int) {
        guard !spans.isEmpty else { return }
        if d > 0 {
            if let s = spans.first(where: { $0.start - 0.5 > now + 0.3 }) { go(s.start - 0.5) }
        } else {
            let before = spans.filter { $0.start - 0.5 < now - 1 }
            let i = current.flatMap { c in now - spans[c].start > 2 ? c : nil }
            if let i { go(spans[i].start - 0.5) } else if before.count >= 2 { go(before[before.count - 2].start - 0.5) }
            else if let s = before.last { go(s.start - 0.5) }
        }
    }
}

extension ResultModel {
    /// The rallies on the whole-recording timeline (dead-ball runs left out).
    func fullSpans(_ table: RallyTable) -> [FullTimeline.Span] {
        table.rows.indices.compactMap { i in
            let r = table.rows[i]
            guard !r.deadBall else { return nil }
            let c = RallyStrip.color(r)
            return .init(row: i, n: r.n, hits: r.hits, start: r.startS, end: max(r.endS, r.startS + 0.3),
                         color: c == Night.muted ? Night.unjudged : c, edited: r.editId != nil)
        }
    }
}

/// 调整起止: a rally's start and end on the whole recording. The two handles on the strip (and 早/晚 0.5 秒) move them;
/// the picture stops where the handle is. The strip is the rally with 10 s either side; the rallies before and after
/// are hatched and the span cannot run into them. Small ticks are the hits found; the dashed line is the program's start.
struct RallyEditView: View {
    let video: Video
    let start: RallyEditStart
    @EnvironmentObject var model: ResultModel
    @Environment(\.dismiss) private var dismiss

    @State private var a = 0.0
    @State private var b = 0.0
    @State private var ready = false
    @State private var player = AVPlayer()
    @State private var showing = "开始"
    @State private var thumbs: [CGImage?] = Array(repeating: nil, count: 8)
    @State private var stopper: Any?
    @State private var grab: (Bool, Double)?       // dragging the start (true) or the end, from this time
    @State private var scrub = Scrubber()
    @State private var holding = false             // counted in DeviceJobs.scrubbing (no rally videos cut meanwhile)
    // Worked out once when the page opens: model.table builds the whole rally table on every read, and the strip
    // is drawn again for every step of a handle (reading them there made dragging crawl).
    @State private var length = 1.0
    @State private var limits = (0.0, 1.0)
    @State private var allHits: [Double] = []
    @State private var nudges = 0
    @State private var saved = false

    private let stripH: CGFloat = 56
    private let minLen = 1.0

    private func loadedDuration() -> Double {
        let d = player.currentItem?.duration.seconds ?? 0
        return d.isFinite && d > 0 ? d : (video.meta?["duration"].double ?? model.movement?["duration_s"].double ?? max(b + 10, 1))
    }

    /// Where the span may go: from the end of the rally before to the start of the one after, at least
    /// `RallyTable.minGapS` from each. A rally that overlaps this one is before or after it by its middle.
    private func findLimits() -> (Double, Double) {
        func isThis(_ r: RallyTable.Row) -> Bool {
            if let id = start.editId { return r.editId == id }
            return abs(r.startS - start.startS) < 0.01 && abs(r.endS - start.endS) < 0.01
        }
        let rows = (model.table?.rows ?? []).filter { !$0.deadBall && !isThis($0) }
        let mid = (start.startS + start.endS) / 2
        let lo = rows.filter { ($0.startS + $0.endS) / 2 < mid }.map { $0.endS + RallyTable.minGapS }.max() ?? 0
        let hi = rows.filter { ($0.startS + $0.endS) / 2 >= mid }.map { $0.startS - RallyTable.minGapS }.min() ?? length
        return (lo, max(lo + minLen, hi))
    }

    /// The part of the recording on the strip.
    private var window: (Double, Double) {
        let (lo, hi) = limits
        return (max(0, min(start.startS, a) - 10, lo - 3), min(length, max(start.endS, b) + 10, hi + 3))
    }

    private var hitsIn: Int { allHits.filter { $0 >= a && $0 <= b }.count }
    /// A handle is against the rally next to it, or against the other handle.
    private var stopped: Bool { ready && (a <= limits.0 + 0.001 || b >= limits.1 - 0.001 || b - a <= minLen + 0.001) }
    private var changed: Bool { abs(a - start.startS) > 0.01 || abs(b - start.endS) > 0.01 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VideoPlayer(player: player)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .background(Color.black)
                    .overlay(alignment: .topLeading) {
                        Text(showing == "开始" ? LocalizedStringKey("画面：开始 \(Fmt.clockTenths(a))") : LocalizedStringKey("画面：结束 \(Fmt.clockTenths(b))"))
                            .font(.ui(size: 13)).foregroundStyle(Night.soft)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Night.bg.opacity(0.72), in: Capsule())
                            .padding(10)
                            .allowsHitTesting(false)
                    }
                if ready {
                    strip.padding(.horizontal, 16).padding(.top, 16)
                    HStack {
                        Text(Fmt.clock(window.0))
                        Spacer()
                        Text("虚线：程序原来的开始").opacity(start.programStartS == nil ? 0 : 1)
                        Spacer()
                        Text(Fmt.clock(window.1))
                    }
                    .font(.ui(size: 12).monospacedDigit()).foregroundStyle(Night.dim).padding(.horizontal, 16).padding(.top, 6)
                    HStack(spacing: 10) {
                        endCard("开始", value: a, program: start.programStartS, isStart: true)
                        endCard("结束", value: b, program: start.programEndS, isStart: false)
                    }
                    .padding(.horizontal, 16).padding(.top, 16)
                    HStack(spacing: 10) {
                        Button { play(from: a, to: b) } label: { Text("从开始放").frame(maxWidth: .infinity) }
                            .buttonStyle(NightOutlineButtonStyle(height: 48))
                        Button { play(from: max(a, b - 3), to: b + 1) } label: { Text("放结束前 3 秒").frame(maxWidth: .infinity) }
                            .buttonStyle(NightOutlineButtonStyle(height: 48))
                    }
                    .padding(.horizontal, 16).padding(.top, 12)
                    Text(note).font(.ui(size: 13)).foregroundStyle(Night.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.top, 14)
                    if start.editId != nil {
                        wide("还原成程序切的", Night.text) {
                            if let id = start.editId { model.undoEdit(id) }
                            dismiss()
                        }
                        .padding(.horizontal, 16).padding(.top, 12)
                    }
                    if start.lastFrame != nil {
                        wide("这一段不是回合", Night.red) {
                            if let r = model.table?.rows.first(where: { ($0.editId != nil && $0.editId == start.editId) || $0.lastFrame == start.lastFrame }) {
                                model.setWinner(r, "none")
                            }
                            dismiss()
                        }
                        .padding(.horizontal, 16).padding(.top, 10)
                    }
                }
            }
            .padding(.bottom, 30)
        }
        .background(Night.bg.ignoresSafeArea())
        .navigationTitle(start.n.map { String(localized: "调整回合 \($0)") } ?? String(localized: "加一个回合"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        // a tick for every hit a handle passes, a knock where it cannot go further
        .sensoryFeedback(trigger: hitsIn) { _, _ in grab == nil ? nil : .selection }
        .sensoryFeedback(trigger: stopped) { _, now in now && grab != nil ? .impact(weight: .medium) : nil }
        .sensoryFeedback(.impact(weight: .light), trigger: nudges)
        .sensoryFeedback(.success, trigger: saved)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }.fontWeight(.bold).disabled(!(changed || start.editId == nil && start.lastFrame == nil))
            }
        }
        .task {
            guard !ready else { return }
            model.pauseAll()
            a = start.startS
            b = start.endS
            if let u = DeviceJobs.shared.resultURL(video.id, DeviceJobs.fullName) {
                let p = AVPlayer(url: u)
                p.isMuted = false
                player = p
                _ = try? await p.currentItem?.asset.load(.duration)
            }
            length = loadedDuration()
            limits = findLimits()
            // a span saved before the gap was kept (or a rally next to it that moved since) is pulled back inside
            a = min(max(a, limits.0), limits.1 - minLen)
            b = max(min(b, limits.1), a + minLen)
            allHits = model.hitTimes
            ready = true
            show(a, "开始")
            await loadThumbs()
        }
        .onAppear { if !holding { holding = true; DeviceJobs.scrubbing.withLock { $0 += 1 } } }
        .onDisappear {
            clearStopper(); player.pause()
            if holding { holding = false; DeviceJobs.scrubbing.withLock { $0 -= 1 } }
        }
    }

    private var note: String {
        var s = String(localized: "拖两边的把手，或点「早/晚 0.5 秒」，画面停在把手的位置。下面的小竖线是认到的击球，这一段里有 \(hitsIn) 拍。")
        s += hitsIn == 0 ? String(localized: "这一段里没认到击球，保存后会记下来当标注，但统计里没有这个回合。") : String(localized: "保存只是先记下来，可以接着调别的回合；都调完了点「更新统计」一起重算。")
        return s
    }

    // MARK: the strip

    private var strip: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            let (w0, w1) = window
            let span = max(0.1, w1 - w0)
            let x = { (t: Double) in CGFloat((t - w0) / span) * w }
            let t = { (px: CGFloat) in w0 + Double(px / w) * span }
            let (lo, hi) = limits
            let hits = allHits.filter { $0 >= w0 && $0 <= w1 }
            ZStack(alignment: .topLeading) {
                HStack(spacing: 2) {
                    ForEach(thumbs.indices, id: \.self) { i in
                        Group {
                            if let img = thumbs[i] { Image(decorative: img, scale: 1).resizable().scaledToFill() } else { Night.court }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    }
                }
                .frame(width: w, height: stripH).clipShape(RoundedRectangle(cornerRadius: 8)).offset(y: 12)
                // outside the span: darker; the rallies on either side: hatched
                Rectangle().fill(Color.black.opacity(0.55)).frame(width: max(0, x(a)), height: stripH).offset(y: 12)
                Rectangle().fill(Color.black.opacity(0.55)).frame(width: max(0, w - x(b)), height: stripH).offset(x: x(b), y: 12)
                if lo > w0 { Hatch().frame(width: x(lo), height: stripH).offset(y: 12) }
                if hi < w1 { Hatch().frame(width: w - x(hi), height: stripH).offset(x: x(hi), y: 12) }
                Rectangle().stroke(Night.far, lineWidth: 2).frame(width: max(2, x(b) - x(a)), height: stripH).offset(x: x(a), y: 12)
                ForEach(hits.indices, id: \.self) { i in
                    let h = hits[i]
                    Capsule().fill(h >= a && h <= b ? Night.text : Night.faint).frame(width: 2, height: 10).offset(x: x(h) - 1, y: stripH + 16)
                }
                if let p = start.programStartS, p >= w0 {
                    Path { d in d.move(to: CGPoint(x: x(p), y: 2)); d.addLine(to: CGPoint(x: x(p), y: stripH + 22)) }
                        .stroke(Night.text, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                        .shadow(color: .black, radius: 1)
                        .allowsHitTesting(false)
                }
                handle(leading: true).offset(x: x(a) - 22, y: 6)
                    .gesture(DragGesture(coordinateSpace: .named("strip")).onChanged { v in
                        if grab == nil { grab = (true, a) }
                        a = min(b - minLen, max(lo, t(v.location.x)))
                        show(a, "开始", exact: false)
                    }.onEnded { _ in grab = nil; show(a, "开始") })
                    .accessibilityLabel("开始把手")
                handle(leading: false).offset(x: x(b) - 6, y: 6)
                    .gesture(DragGesture(coordinateSpace: .named("strip")).onChanged { v in
                        if grab == nil { grab = (false, b) }
                        b = max(a + minLen, min(hi, t(v.location.x)))
                        show(b, "结束", exact: false)
                    }.onEnded { _ in grab = nil; show(b, "结束") })
                    .accessibilityLabel("结束把手")
            }
            .frame(width: w, height: stripH + 30, alignment: .topLeading)
            .coordinateSpace(name: "strip")
        }
        .frame(height: stripH + 30)
    }

    /// A handle 28 points wide for the finger, drawn 16 wide.
    private func handle(leading: Bool) -> some View {
        ZStack {
            UnevenRoundedRectangle(topLeadingRadius: leading ? 6 : 0, bottomLeadingRadius: leading ? 6 : 0,
                                   bottomTrailingRadius: leading ? 0 : 6, topTrailingRadius: leading ? 0 : 6)
                .fill(Night.far).frame(width: 16, height: stripH + 12)
            Capsule().fill(Night.onSide).frame(width: 3, height: 22)
        }
        .frame(width: 28, height: stripH + 12)
        .contentShape(Rectangle())
    }

    private func endCard(_ title: LocalizedStringKey, value: Double, program: Double?, isStart: Bool) -> some View {
        let d = program.map { value - $0 }
        let delta: String = {
            guard let d else { return String(localized: "程序没找到这个回合") }
            if abs(d) < 0.05 { return String(localized: "和程序一样") }
            let v = String(format: "%.1f", abs(d))
            return d < 0 ? String(localized: "提前 \(v) 秒") : String(localized: "推后 \(v) 秒")
        }()
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.ui(size: 13)).foregroundStyle(Night.secondary)
            Text(Fmt.clockTenths(value)).font(Night.num(24)).foregroundStyle(Night.text)
            Text(delta).font(.ui(size: 13)).foregroundStyle(d.map { abs($0) < 0.05 } ?? true ? Night.dim : Night.far)
            HStack(spacing: 6) {
                nudge("早 0.5 秒") { move(isStart, -0.5) }
                nudge("晚 0.5 秒") { move(isStart, 0.5) }
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .nightCard(padding: 12, radius: 18)
    }

    private func nudge(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.ui(size: 14)).foregroundStyle(Night.text).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Night.chip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func wide(_ title: LocalizedStringKey, _ color: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.ui(size: 14, weight: .semibold)).foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Night.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: actions

    private func move(_ isStart: Bool, _ d: Double) {
        nudges += 1
        let (lo, hi) = limits
        if isStart { a = min(b - minLen, max(lo, a + d)); show(a, "开始") } else { b = max(a + minLen, min(hi, b + d)); show(b, "结束") }
    }

    private func show(_ t: Double, _ which: String, exact: Bool = true) {
        clearStopper()
        if showing != which { showing = which }
        if player.rate != 0 { player.pause() }
        scrub.seek(player, max(0, t), tolerance: exact ? 0 : 0.1)
    }

    private func play(from: Double, to: Double) {
        clearStopper()
        let p = player
        stopper = p.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: to, preferredTimescale: 600))], queue: .main) { [weak p] in p?.pause() }
        scrub.seek(p, max(0, from), tolerance: 0) { p.play() }
    }

    private func clearStopper() {
        if let s = stopper { player.removeTimeObserver(s) }
        stopper = nil
    }

    private func save() {
        let e = RallyEdit(id: start.editId ?? UUID().uuidString, startS: (a * 100).rounded() / 100, endS: (b * 100).rounded() / 100,
                          programStartS: start.programStartS, programEndS: start.programEndS,
                          winner: start.winner)
        model.saveEdit(e)
        saved = true
        dismiss()
    }

    /// Eight pictures across the strip (from full.mp4).
    private func loadThumbs() async {
        guard let asset = player.currentItem?.asset else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.maximumSize = CGSize(width: 200, height: 112)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let (w0, w1) = window
        for i in 0..<thumbs.count {
            let t = w0 + (Double(i) + 0.5) / Double(thumbs.count) * (w1 - w0)
            if let img = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image { thumbs[i] = img }
        }
    }
}

/// Seeking while a finger drags (Apple's QA1820 "chase" seek): one seek at a time, and when it is done the newest time
/// asked for in the meantime. Seeking at every step instead cancels the seek before it, so the picture hardly moves
/// until the finger stops.
@MainActor
final class Scrubber {
    private var busy = false
    private var want: (CMTime, CMTime, (() -> Void)?)?

    func seek(_ p: AVPlayer, _ t: Double, tolerance: Double, then done: (() -> Void)? = nil) {
        let tol = tolerance > 0 ? CMTime(seconds: tolerance, preferredTimescale: 600) : .zero
        want = (CMTime(seconds: t, preferredTimescale: 600), tol, done)
        if !busy { next(p) }
    }

    private func next(_ p: AVPlayer) {
        guard let (t, tol, done) = want else { busy = false; return }
        want = nil
        busy = true
        p.seek(to: t, toleranceBefore: tol, toleranceAfter: tol) { [weak self, weak p] _ in
            Task { @MainActor in
                done?()
                guard let self, let p else { return }
                self.next(p)
            }
        }
    }
}

/// Diagonal stripes over a rally the span cannot run into.
private struct Hatch: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.black.opacity(0.7)))
            var x = -size.height
            while x < size.width {
                var p = Path()
                p.move(to: CGPoint(x: x, y: size.height))
                p.addLine(to: CGPoint(x: x + size.height, y: 0))
                ctx.stroke(p, with: .color(Night.band.opacity(0.8)), lineWidth: 3)
                x += 9
            }
        }
        .allowsHitTesting(false)
    }
}
