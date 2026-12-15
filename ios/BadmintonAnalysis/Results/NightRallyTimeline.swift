import AVFoundation
import SwiftUI

/// 跟着播放器走的时钟：现在放到第几秒、视频多长。
final class PlayerClock: ObservableObject {
    @Published var time = 0.0
    @Published var duration = 0.0
    private var token: Any?
    private weak var player: AVPlayer?

    func attach(_ p: AVPlayer) {
        guard player !== p else { return }
        detach()
        player = p
        token = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self, weak p] t in
            guard let self else { return }
            if t.seconds.isFinite { self.time = t.seconds }
            if let d = p?.currentItem?.duration.seconds, d.isFinite, d > 0, d != self.duration { self.duration = d }
        }
    }

    func detach() {
        if let token, let player { player.removeTimeObserver(token) }
        token = nil
        player = nil
    }

    deinit { detach() }
}

/// 结果页顶部视频下面的时间条：横向是视频的时间，一格一个回合（从它开头到下一个回合开头，
/// 颜色是谁赢了），一根竖线标出现在放到哪里。点一格跳到那个回合的开头，按住左右拖可以拖到
/// 任意位置（回合切得不准的时候用）。正在放的那个回合高一截、有白边。
struct RallyTimeline: View {
    struct Span: Equatable {
        var n: Int          // 第几个回合
        var hits: Int
        var start: Double   // 这一格从视频的第几秒开始（回合开始前 1 秒），到下一格开始为止
        var color: Color
    }

    let spans: [Span]
    let player: AVPlayer
    /// 视频还没读出时长时先用这个（按回合时间算的）。
    let fallbackDuration: Double

    @StateObject private var clock = PlayerClock()
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var drag: Double?        // 正在拖：竖线在第几秒
    @State private var wasPlaying = false

    private let barHeight: CGFloat = 28
    private let touchHeight: CGFloat = 48

    private var duration: Double { max(1, clock.duration > 0 ? clock.duration : fallbackDuration) }
    private var now: Double { min(duration, max(0, drag ?? clock.time)) }

    /// 竖线所在的那一格。
    private var current: Int? { spans.lastIndex { $0.start <= now + 0.05 } ?? (spans.isEmpty ? nil : 0) }

    /// 第 i 格的起止（秒）：第一格从 0 开始，最后一格到视频结束。
    private func range(_ i: Int) -> (Double, Double) {
        let a = i == 0 ? 0 : min(duration, spans[i].start)
        let b = i + 1 < spans.count ? min(duration, spans[i + 1].start) : duration
        return (a, max(a, b))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                let w = max(1, g.size.width)
                let cur = current
                ZStack(alignment: .topLeading) {
                    ForEach(spans.indices, id: \.self) { i in
                        let (a, b) = range(i)
                        let x = CGFloat(a / duration) * w
                        let cw = max(2, CGFloat((b - a) / duration) * w - 1.5)
                        let on = cur == i
                        let h = on ? barHeight + 8 : barHeight - 4
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(spans[i].color)
                            .overlay { if on { RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(Night.text, lineWidth: 2) } }
                            .frame(width: cw, height: h)
                            .offset(x: min(x, w - cw), y: (touchHeight - h) / 2)
                    }
                    playhead.offset(x: CGFloat(now / duration) * w - 8)
                }
                .frame(width: w, height: touchHeight, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { p in tap(x: p.x, width: w) }
                .gesture(HorizontalPan(changed: { x in scrub(x: x, width: w) }, ended: { x in endScrub(x: x, width: w) }))
            }
            .frame(height: touchHeight)
            .accessibilityElement()
            .accessibilityLabel("回合时间条")
            .accessibilityValue(status.0.isEmpty ? status.1 : status.0 + (L10n.lang == "en" ? ", " : "，") + status.1)
            .accessibilityAdjustableAction { dir in step(dir == .increment ? 1 : -1) }

            // 字大或者英文时一行放不下，图例放到下一行（按设置定，不按当前这行有多长，免得放着放着页面一跳一跳）
            let wide = L10n.lang == "en" || typeSize > .xLarge
            HStack(spacing: 8) {
                Text(status.0).font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1)
                Text(status.1).font(.ui(size: 13).monospacedDigit()).foregroundStyle(Night.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if !wide { legend }
            }
            .font(.ui(size: 13)).foregroundStyle(Night.secondary)
            if wide { HStack(spacing: 12) { legend }.font(.ui(size: 13)).foregroundStyle(Night.secondary) }
        }
        // 拖着经过一个回合，轻轻震一下
        .sensoryFeedback(trigger: current) { _, _ in drag == nil ? nil : .selection }
        .onAppear { clock.attach(player) }
        .onChange(of: ObjectIdentifier(player)) { _, _ in clock.attach(player) }
    }

    /// 竖线：上面一个小圆头，方便看出能拖。
    private var playhead: some View {
        VStack(spacing: 0) {
            Circle().fill(Color.white).frame(width: 12, height: 12)
            Capsule().fill(Color.white).frame(width: 3, height: touchHeight - 12)
        }
        .frame(width: 16)
        .shadow(color: .black.opacity(0.7), radius: 2)
        .scaleEffect(drag == nil ? 1 : 1.12, anchor: .bottom)
        .allowsHitTesting(false)
    }

    /// 左边那行字：竖线在哪个回合、现在几分几秒。
    private var status: (String, String) {
        let at = "\(Fmt.clock(now)) / \(Fmt.clock(duration))"
        guard let i = current else { return ("", at) }
        return (String(localized: "回合 \(spans[i].n) · \(spans[i].hits) 拍"), at)
    }

    @ViewBuilder private var legend: some View {
        dot(Night.near, "近端赢")
        dot(Night.far, "远端赢")
    }

    private func dot(_ c: Color, _ t: LocalizedStringKey) -> some View {
        HStack(spacing: 5) { Circle().fill(c).frame(width: 8, height: 8); Text(t).fixedSize() }
    }

    private func seek(_ t: Double, exact: Bool) {
        let tol = exact ? CMTime.zero : CMTime(seconds: 0.15, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: min(duration, max(0, t)), preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
    }

    /// 点一下：跳到点中的那一格的开头，开始放。
    private func tap(x: CGFloat, width w: CGFloat) {
        let t = Double(min(1, max(0, x / w))) * duration
        let hit = spans.lastIndex { $0.start <= t } ?? 0
        let to = spans.isEmpty ? t : range(hit).0
        clock.time = to
        seek(to, exact: true)
        player.play()
    }

    /// 左右拖：竖线跟着手指走，画面跟着换；拖的时候先停住，松手后原来在放就接着放。
    private func scrub(x: CGFloat, width w: CGFloat) {
        if drag == nil {
            wasPlaying = player.rate > 0
            player.pause()
        }
        let t = Double(min(1, max(0, x / w))) * duration
        drag = t
        seek(t, exact: false)
    }

    private func endScrub(x: CGFloat, width w: CGFloat) {
        guard let t = drag else { return }
        clock.time = t
        seek(t, exact: true)
        drag = nil
        if wasPlaying { player.play() }
    }

    /// 旁白：往前或往后跳一个回合。
    private func step(_ d: Int) {
        guard !spans.isEmpty else { return }
        let j = min(spans.count - 1, max(0, (current ?? 0) + d))
        clock.time = range(j).0
        seek(range(j).0, exact: true)
    }
}

extension ResultModel {
    /// 时间条上的格子：每个回合在顶部视频里的起止。
    func timelineSpans(_ table: RallyTable, video name: String) -> [RallyTimeline.Span] {
        table.rows.filter { !$0.deadBall }.map { r in
            let c = RallyStrip.color(r)
            return .init(n: r.n, hits: r.hits, start: videoTime(name, r.startS - 1), color: c == Night.muted ? Night.unjudged : c)
        }
    }

    /// 顶部视频大约多长（视频自己的时长读出来之前用）。
    func mainDuration(_ name: String) -> Double {
        if let c = cutClips(name) { return c.reduce(0) { $0 + $1.durationS } }
        return movement?["duration_s"].double ?? 0
    }
}

/// 只认左右方向的拖动；上下划的时候不接，留给页面滚动。
private struct HorizontalPan: UIGestureRecognizerRepresentable {
    var changed: (CGFloat) -> Void   // 手指在这个视图里的 x
    var ended: (CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.maximumNumberOfTouches = 1
        g.delegate = context.coordinator
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let x = context.converter.localLocation.x
        switch g.state {
        case .began, .changed: changed(x)
        case .ended, .cancelled, .failed: ended(x)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let p = g as? UIPanGestureRecognizer else { return true }
            let v = p.velocity(in: p.view)
            return abs(v.x) > abs(v.y)
        }

        /// 页面的滚动手势等这个手势先判断完（上下划时这个手势马上放弃，页面照常滚）。
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }
    }
}
