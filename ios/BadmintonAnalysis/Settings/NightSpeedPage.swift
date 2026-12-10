import SwiftUI
import UIKit

/// 「测速」（给所有人用）：让手机连续跑两分钟分析模型，记下速度（Pace.benchFps），
/// 「新分析」就能在还没分析满 2000 帧时也估出每段要多久。
/// 开发者页里的「测速」是更细的版本（逐个模型、解码），也会写同一个速度。
@MainActor
final class SpeedTest: ObservableObject {
    static let shared = SpeedTest()
    static let seconds = 120.0

    @Published private(set) var running = false
    @Published private(set) var elapsed = 0.0
    @Published private(set) var fps: Double?
    @Published private(set) var error: String?

    static var testedAt: Date? {
        get { let t = UserDefaults.standard.double(forKey: "paceBenchDate"); return t > 0 ? Date(timeIntervalSince1970: t) : nil }
        set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: "paceBenchDate") }
    }

    func start() {
        guard !running else { return }
        running = true
        elapsed = 0
        fps = nil
        error = nil
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do { try await ModelStore.shared.ensureReady() } catch {
                self.error = String(localized: "分析模型没下载成：\(error.localizedDescription)")
                self.finish()
                return
            }
            let models = ModelCatalog.all()
            let r = await Task.detached(priority: .userInitiated) {
                SustainedBench.run(models: models, best: [:], seconds: Self.seconds) { p in
                    Task { @MainActor in
                        self.elapsed = p.seconds
                        self.fps = p.slices.last?.fps
                    }
                }
            }.value
            if let e = r.error {
                self.error = e
            } else if r.tenMinuteClipMinutes > 0 {
                let f = 36000 / (r.tenMinuteClipMinutes * 60)   // 最后一分钟的速度（已经热起来）
                self.fps = f
                Pace.benchFps = f
                Self.testedAt = Date()
            }
            self.finish()
        }
    }

    private func finish() {
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

struct NightSpeedPage: View {
    @ObservedObject private var test = SpeedTest.shared
    @ObservedObject private var models = ModelStore.shared
    @EnvironmentObject var jobs: DeviceJobs

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 16) {
                    ZStack {
                        NightRing(progress: test.running ? test.elapsed / SpeedTest.seconds : (Pace.benchFps == nil ? 0 : 1),
                                  size: 168, width: 12, color: test.running ? Night.tint : Night.dim)
                        VStack(spacing: 2) {
                            Text(headline).font(Night.num(40)).foregroundStyle(Night.text).lineLimit(1).minimumScaleFactor(0.6)
                            Text(subline).font(.system(size: 13)).foregroundStyle(Night.secondary)
                        }
                        .padding(.horizontal, 20)
                    }
                    .frame(width: 168, height: 168)
                    Text(caption).font(.system(size: 14)).foregroundStyle(Night.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)

                if let e = test.error {
                    Label(e, systemImage: "exclamationmark.triangle").font(.system(size: 14)).foregroundStyle(Night.red)
                }

                Button(buttonTitle) { test.start() }
                    .buttonStyle(NightPrimaryButtonStyle())
                    .disabled(test.running || jobs.hasActive)
                    .opacity(test.running || jobs.hasActive ? 0.4 : 1)
                if jobs.hasActive && !test.running {
                    Text("有录像正在分析，等它分析完再测，不然两边会互相拖慢。")
                        .font(.system(size: 13)).foregroundStyle(Night.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    line("speedometer", "测什么", "让手机连续跑两分钟分析用的模型，按最后一分钟（手机已经热起来）的速度，估出分析一段录像大约要多久。")
                    line("thermometer.medium", "测的时候", "手机会发热，屏幕会一直亮着，别切到别的 App。")
                    line("clock", "以后", "这台手机分析满 2000 帧以后，「新分析」改用实际分析的速度来估，比测速更准。")
                }
                .nightCard(padding: 16, radius: 20)
            }
            .padding(16)
        }
        .background(Night.bg.ignoresSafeArea())
        .navigationTitle("测速")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var headline: String {
        if test.running { return test.fps.map { String(format: "%.0f", $0) } ?? "\(Int(test.elapsed))″" }
        return (test.fps ?? Pace.benchFps).map { String(format: "%.0f", $0) } ?? "—"
    }

    private var subline: String {
        if test.running { return test.fps == nil ? String(localized: "开始测…") : String(localized: "帧/秒") }
        return (test.fps ?? Pace.benchFps) == nil ? String(localized: "还没测过") : String(localized: "帧/秒")
    }

    private var caption: String {
        if test.running {
            if !models.isReady || models.phase == .downloading { return String(localized: "先下载分析模型…") }
            return String(localized: "还要 \(max(0, Int(SpeedTest.seconds - test.elapsed))) 秒")
        }
        guard let f = Pace.benchFps else { return String(localized: "测一次大约两分钟") }
        let minutes = Int((36000 / f / Pace.framesShare / 60).rounded())
        var s = String(localized: "10 分钟 1080p 60 帧的录像，大约要分析 \(minutes) 分钟")
        if let t = SpeedTest.testedAt { s += String(localized: "\n\(Fmt.short(t)) 测的") }
        return s
    }

    private var buttonTitle: String {
        if test.running { return String(localized: "正在测…") }
        if !models.isReady { return String(localized: "下载分析模型并测速") }
        return Pace.benchFps == nil ? String(localized: "开始测速") : String(localized: "再测一次")
    }

    private func line(_ icon: String, _ title: LocalizedStringKey, _ sub: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Night.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.text)
                Text(sub).font(.system(size: 13)).foregroundStyle(Night.secondary)
            }
        }
    }
}
