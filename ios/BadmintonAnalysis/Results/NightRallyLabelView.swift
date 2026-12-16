import AVKit
import SwiftUI

/// 补标回合：一次只看一个没判出谁赢的回合，自动播它的最后几秒，点「近端赢」或「远端赢」就存下并跳到下一个。
/// 都看完了显示全部回合的列表，点哪个都能改；和发球对不上的（赢的一方下一回合没发球）排在前面、标出来。
struct NightRallyLabelView: View {
    let video: Video
    @EnvironmentObject var model: ResultModel
    @Environment(\.dismiss) private var dismiss
    /// 正在看的回合（用最后一拍的帧号认）。
    @State private var at: Int?
    /// 这次跳过的回合。
    @State private var skipped: Set<Int> = []
    @State private var error: String?
    @State private var started = false
    @State private var stopper: Any?
    @State private var stopperOwner: AVPlayer?
    @State private var editing: RallyEditStart?
    @State private var marks = 0        // 判了几次，每次震一下
    @State private var skips = 0

    private var table: RallyTable? { model.table }
    private var fps: Double { model.points?["fps"].double ?? 30 }

    private func judged(_ r: RallyTable.Row) -> Bool {
        r.deadBall || r.isLet || (r.winnerSide != nil && RallyTable.counted.contains(r.confidence ?? ""))
    }

    /// 还要标的：程序没判出来、也不是程序认定的死球。
    private func todo(_ t: RallyTable) -> [RallyTable.Row] {
        t.rows.filter { !judged($0) && !($0.programDead && $0.labelFrame == nil) }
    }

    var body: some View {
        Group {
            if let t = table {
                let rest = todo(t)
                if let r = t.rows.first(where: { $0.lastFrame == at }) {
                    ScrollView { page(t, r, left: rest.count).padding(.bottom, 24) }
                        .safeAreaInset(edge: .bottom, spacing: 0) { judge(t, r) }
                } else if started {
                    done(t)
                } else {
                    ProgressView().tint(Night.secondary)
                }
            } else {
                ProgressView().tint(Night.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Night.bg.ignoresSafeArea())
        .navigationTitle("谁赢了这一分")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.impact(weight: .medium), trigger: marks)
        .sensoryFeedback(.selection, trigger: skips)
        .sensoryFeedback(trigger: at) { old, new in old != nil && new == nil && marks > 0 ? .success : nil }   // 这一轮标完了
        .task(id: model.points == nil) {
            if !started, let t = table { started = true; go(next(t, after: nil)) }
        }
        .onDisappear { clearStopper(); model.pauseAll() }
        .navigationDestination(item: $editing) { start in
            RallyEditView(video: video, start: start).environmentObject(model)
        }
    }

    private func page(_ t: RallyTable, _ r: RallyTable.Row, left: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let name = model.mainVideo(video) {
                VideoPlayer(player: model.player(video, name))
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .background(Color.black)
                    .overlay(alignment: .bottomTrailing) {
                        Button { replay(r) } label: {
                            Image(systemName: "arrow.counterclockwise").font(.ui(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                                .frame(width: 44, height: 44).background(Night.bg.opacity(0.72), in: Circle())
                        }
                        .padding(8)
                        .accessibilityLabel("再看一遍")
                    }
            }
            RallyStrip(table: t, height: 22, legend: false, current: r.lastFrame) { go($0.lastFrame) }
                .padding(.horizontal, 16).padding(.top, 12)
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "回合 \(r.n) · \(Fmt.clock(r.startS)) 开始") + (left > 0 ? String(localized: " · 还剩 \(left) 个没判") : ""))
                    .font(.ui(size: 13)).foregroundStyle(Night.secondary)
                Text(headline(t, r)).font(.ui(size: 24, weight: .bold)).foregroundStyle(Night.text)
                Text(why(r)).font(.ui(size: 14)).foregroundStyle(Night.secondary)
                if let c = model.serveClashes(t).first(where: { $0.rally == r.lastFrame }) {
                    Label(clashText(c), systemImage: "exclamationmark.triangle.fill")
                        .font(.ui(size: 14, weight: .semibold)).foregroundStyle(Night.red).padding(.top, 4)
                }
            }
            .padding(.horizontal, 16).padding(.top, 22)
            if full {
                adjustCard(t, r).padding(.horizontal, 16).padding(.top, 22)
                HStack(spacing: 12) {
                    plain("从头放这个回合", weight: .regular) { playWhole(r) }
                    plain("这里漏了一个回合", weight: .regular) { missedAfter(t, r) }
                }
                .padding(.horizontal, 16).padding(.top, 12)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(Night.red).padding(.horizontal, 16).padding(.top, 12) }
        }
    }

    /// 底部固定的一块：谁赢、无效回合、不算、跳过，拇指够得到，一路点下去不用挪手。
    private func judge(_ t: RallyTable, _ r: RallyTable.Row) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                winner(t, r, "near", "近端赢", Night.near)
                winner(t, r, "far", "远端赢", Night.far)
            }
            HStack(spacing: 12) {
                // 无效回合：要重发球的回合，照样算回合，但不计分；再点一下取消
                plain(r.isLet ? "已标无效回合" : "无效回合", on: r.isLet) {
                    if r.isLet { marks += 1; model.setWinner(r, nil) } else { Task { await label(t, r, "let") } }
                }
                plain(r.labelWinner == "none" ? "已标不是回合" : "不是回合", on: r.labelWinner == "none") { Task { await label(t, r, "none") } }
                if todo(t).contains(where: { $0.lastFrame == r.lastFrame }) {
                    plain("跳过") { skips += 1; skipped.insert(r.lastFrame); go(next(t, after: r.lastFrame)) }
                } else {
                    plain("全部回合") { go(nil) }
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 6)
        .background {
            Night.bg.overlay(alignment: .top) { Rectangle().fill(Night.line).frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    /// 看完了：比分，和发球对不上的回合，再是全部回合（点一个就能改）。
    private func done(_ t: RallyTable) -> some View {
        let clashes = model.serveClashes(t)
        let real = t.rows.filter { !$0.deadBall }
        let flagged = Set(clashes.map(\.rally))
        return VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    Image(systemName: clashes.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.ui(size: 44)).foregroundStyle(clashes.isEmpty ? Night.green : Night.red).padding(.top, 20)
                    Text(todo(t).isEmpty ? "都标完了" : "这一轮看完了").font(.ui(size: 24, weight: .bold)).foregroundStyle(Night.text)
                    HStack(spacing: 0) {
                        Text("\(t.sides["near"] ?? 0)").foregroundStyle(Night.near)
                        Text(" : ").foregroundStyle(Night.dim)
                        Text("\(t.sides["far"] ?? 0)").foregroundStyle(Night.far)
                    }
                    .font(Night.num(44))
                    Text(String(localized: "\(t.total) 个回合里判出 \(t.judged) 个") + (t.lets == 0 ? "" : String(localized: "，其中 \(t.lets) 个是无效回合"))
                         + (todo(t).isEmpty ? "" : String(localized: "，还有 \(todo(t).count) 个跳过了")))
                        .font(.ui(size: 14)).foregroundStyle(Night.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(clashes.isEmpty ? LocalizedStringKey("和发球都对得上") : LocalizedStringKey("有 \(clashes.count) 个回合和发球对不上"))
                            .font(.ui(size: 16, weight: .bold)).foregroundStyle(clashes.isEmpty ? Night.text : Night.red)
                        Text("赢了一分的一方，下一回合由他们发球。对不上的排在最前面，值得再看一眼：可能是标错了，也常常是程序把发球方认反了；隔了 1 分钟以上的（可能换了场地）不比，无效回合跳过不比。")
                            .font(.ui(size: 13)).foregroundStyle(Night.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Night.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    VStack(spacing: 8) {
                        Text("点一个回合可以看录像、改输赢").font(.ui(size: 13)).foregroundStyle(Night.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(real.filter { flagged.contains($0.lastFrame) } + real.filter { !flagged.contains($0.lastFrame) }, id: \.lastFrame) { r in
                            rallyRow(r, clashes.first { $0.rally == r.lastFrame })
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            VStack(spacing: 10) {
                RefinishBar(id: video.id)
                if !todo(t).isEmpty {
                    Button("再看一遍跳过的") { skipped = []; go(next(t, after: nil)) }.buttonStyle(NightOutlineButtonStyle(height: 52))
                }
                Button("完成") { dismiss() }.buttonStyle(NightPrimaryButtonStyle())
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity)
    }

    /// 列表里的一个回合：第几个、几分几秒、几拍、标的谁赢；对不上发球的写出来。
    private func rallyRow(_ r: RallyTable.Row, _ clash: RallyTable.ServeClash?) -> some View {
        let w = RallyTable.counted.contains(r.confidence ?? "") ? r.winnerSide : nil
        return Button { go(r.lastFrame) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text("\(r.n)").font(Night.num(17)).foregroundStyle(Night.text).frame(minWidth: 28, alignment: .leading)
                    Text(String(localized: "\(Fmt.clock(r.startS)) · \(r.hits) 拍")).font(.ui(size: 14)).foregroundStyle(Night.secondary)
                    Spacer(minLength: 4)
                    Text(r.isLet ? String(localized: "无效回合") : w.map { $0 == "far" ? String(localized: "远端赢") : String(localized: "近端赢") } ?? String(localized: "没判"))
                        .font(.ui(size: 13, weight: .bold)).foregroundStyle(w == nil ? Night.secondary : Night.onSide)
                        .padding(.horizontal, 10).frame(minHeight: 28)
                        .background(w.map { Night.side($0) } ?? Night.unjudged, in: Capsule())
                        .overlay { if r.isLet { Capsule().stroke(Night.dim, lineWidth: 1) } }
                    Image(systemName: "chevron.right").font(.ui(size: 12, weight: .semibold)).foregroundStyle(Night.dim)
                }
                if let clash {
                    Label(clashText(clash), systemImage: "exclamationmark.triangle.fill")
                        .font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Night.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { if clash != nil { RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Night.red, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func clashText(_ c: RallyTable.ServeClash) -> String {
        c.won == "far" ? String(localized: "可能标错了：标的是远端赢，但下一回合（第 \(c.nextN) 个）看起来是近端发球")
            : String(localized: "可能标错了：标的是近端赢，但下一回合（第 \(c.nextN) 个）看起来是远端发球")
    }

    private func winner(_ t: RallyTable, _ r: RallyTable.Row, _ side: String, _ title: LocalizedStringKey, _ color: Color) -> some View {
        let on = r.labelWinner == side
        let names = t.players.filter { $0.side == side }.map { model.names(video)[$0.id] ?? L10n.player($0.id) }
        return Button { Task { await label(t, r, side) } } label: {
            VStack(spacing: 2) {
                Text(title).font(.ui(size: 18, weight: .bold)).foregroundStyle(on ? Night.onSide : color)
                if !names.isEmpty {
                    Text(L10n.list(names)).font(.ui(size: 13)).foregroundStyle(on ? Night.onSide.opacity(0.8) : Night.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 76)
            .background(on ? color : Color.clear, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(color, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The main video is the whole recording: a rally's start and end can be set here too.
    private var full: Bool { model.mainVideo(video) == DeviceJobs.fullName }

    private func adjustCard(_ t: RallyTable, _ r: RallyTable.Row) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(r.editId == nil ? LocalizedStringKey("开头或结尾切得不对？") : LocalizedStringKey("开始和结束是你调过的")).font(.ui(size: 15, weight: .bold)).foregroundStyle(Night.text)
                Text("漏了发球、结束太早，或者其实是两个回合").font(.ui(size: 13)).foregroundStyle(Night.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Button("调整起止") { clearStopper(); model.pauseAll(); editing = RallyEditStart(row: r) }
                .font(.ui(size: 14, weight: .bold)).foregroundStyle(Night.onAccent)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(Night.accent, in: Capsule())
        }
        .padding(14)
        .background(Night.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// The whole rally, from its start to 1 s after its end.
    private func playWhole(_ r: RallyTable.Row) {
        guard let name = model.mainVideo(video) else { return }
        let p = model.player(video, name)
        clearStopper()
        stopper = p.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: r.endS + 1, preferredTimescale: 600))], queue: .main) { [weak p] in p?.pause() }
        stopperOwner = p
        p.seek(to: CMTime(seconds: max(0, r.startS - 0.5), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        p.play()
    }

    /// A rally the program missed after this one: between its end and the next rally's start.
    private func missedAfter(_ t: RallyTable, _ r: RallyTable.Row) {
        clearStopper()
        model.pauseAll()
        let real = t.rows.filter { !$0.deadBall }
        let hi = real.first { $0.startS >= r.endS + 0.01 }?.startS ?? (r.endS + 30)
        editing = RallyEditStart(missedAt: r.endS + 4, after: r.endS, before: hi)
    }

    private func plain(_ title: LocalizedStringKey, weight: Font.Weight = .semibold, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.ui(size: 15, weight: weight)).foregroundStyle(on ? Night.onAccent : Night.text)
                .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(on ? Night.accent : Night.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func headline(_ t: RallyTable, _ r: RallyTable.Row) -> String {
        guard let id = r.lastPlayer else { return String(localized: "\(r.hits) 拍") }
        let who = model.names(video)[id] ?? L10n.player(id)
        return r.lastNeedsReview || r.lastType.isEmpty ? String(localized: "\(r.hits) 拍，最后一拍是\(who)打的")
            : String(localized: "\(r.hits) 拍，最后一拍是\(who)的\(L10n.term(r.lastType))")
    }

    private func why(_ r: RallyTable.Row) -> String {
        if let name = model.mainVideo(video), !model.inMainVideo(name, Double(r.lastFrame) / max(1, fps)) {
            return name == "longest.mp4" ? String(localized: "回合精简版没有剪成，现在只有最长几个回合的集锦，里面没有这个回合，放不出来。")
                : String(localized: "这段回合视频是旧办法剪的，里面没有这个回合，放不出来。重新分析这段录像后就有了。")
        }
        if r.isLet { return String(localized: "你标成了无效回合（要重发球）：照样算一个回合，击球也都算，但不计分。") }
        if r.labelFrame != nil || r.confidence == "manual" { return String(localized: "这个回合你标过了，可以改。") }
        if r.winnerSide != nil, RallyTable.counted.contains(r.confidence ?? "") { return String(localized: "程序看到了捡球，判了这个结果，已经算进比分；不对可以改。") }
        if r.winnerSide != nil { return String(localized: "程序猜了一个结果，但把握不大，所以没算进比分。") }
        return String(localized: "程序没看到有人捡球，所以没判。")
    }

    // MARK: moving and playing

    /// 下一个要标的回合：先找这个回合后面的，没有再从头找。
    private func next(_ t: RallyTable, after: Int?) -> Int? {
        let rest = todo(t).filter { !skipped.contains($0.lastFrame) && $0.lastFrame != after }
        if let a = after, let r = rest.first(where: { $0.lastFrame > a }) { return r.lastFrame }
        return rest.first?.lastFrame
    }

    private func go(_ frame: Int?) {
        at = frame
        error = nil
        guard let frame, let r = table?.rows.first(where: { $0.lastFrame == frame }) else { clearStopper(); model.pauseAll(); return }
        // a rally the video does not hold is not played: it would show some other rally
        if let name = model.mainVideo(video), !model.inMainVideo(name, Double(r.lastFrame) / max(1, fps)) { clearStopper(); model.pauseAll(); return }
        replay(r)
    }

    /// 播这个回合的最后 4 秒，到最后一拍后 2 秒停下；手调过起止的回合放到调好的结束后 1 秒。
    private func replay(_ r: RallyTable.Row) {
        guard let name = model.mainVideo(video) else { return }
        let p = model.player(video, name)
        // the last hit inside the rally's start and end (set by hand and not worked in yet, the row's last hit is the old one)
        let end = model.hitTimes.filter { r.startS <= $0 && $0 <= r.endS }.max()
            ?? min(max(Double(r.lastFrame) / max(1, fps), r.startS), r.endS)
        // an end set by hand may be well past the last hit found (hits the program missed): play on to it
        let until = r.editId != nil ? max(end + 2, r.endS + 1) : end + 2
        clearStopper()
        let stop = CMTime(seconds: model.videoTime(name, until), preferredTimescale: 600)
        stopper = p.addBoundaryTimeObserver(forTimes: [NSValue(time: stop)], queue: .main) { [weak p] in p?.pause() }
        stopperOwner = p
        p.seek(to: CMTime(seconds: model.videoTime(name, max(r.startS, end - 4)), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        p.play()
    }

    private func clearStopper() {
        if let s = stopper, let p = stopperOwner { p.removeTimeObserver(s) }
        stopper = nil
        stopperOwner = nil
    }

    /// 存在这台手机上；点「更新统计」时（或者生成 AI 报告前）再重算统计。
    private func label(_ t: RallyTable, _ r: RallyTable.Row, _ winner: String) async {
        marks += 1
        model.setWinner(r, winner)
        error = nil
        if let t2 = table { go(next(t2, after: r.lastFrame)) }
    }
}
