import SwiftUI

/// 分析页上的性能小面板：最近 10 秒的速度和曲线、发热等级、CPU、内存、各模型单次耗时和开头比。
/// 数字来自 PerfMonitor，每秒一次。iOS 不给 GPU、神经引擎的占用率和温度度数，
/// 所以用「同一个模型比开头慢了多少」来看是哪块芯片被限速。
struct NightPerfPanel: View {
    let jobId: String
    @ObservedObject private var monitor = PerfMonitor.shared

    private var s: PerfMonitor.State { monitor.state }
    /// 这段录像现在正在逐帧分析，有速度可看。
    private var live: Bool { s.jobId == jobId && s.recentFps != nil }
    /// 比开头慢了两成以上。
    private var slow: Bool {
        guard let r = s.recentFps, let b = s.startFps else { return false }
        return r < b * 0.8
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if live {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("最近 10 秒").font(.ui(size: 12)).foregroundStyle(Night.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(num(s.recentFps)).font(Night.num(32)).foregroundStyle(slow ? Night.red : Night.text)
                            Text("帧/秒").font(.ui(size: 13)).foregroundStyle(Night.secondary)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("全程平均 \(num(s.averageFps))")
                        Text("开头 \(num(s.startFps))")
                    }
                    .font(.ui(size: 12).monospacedDigit()).foregroundStyle(Night.secondary)
                }
                .accessibilityElement(children: .combine)

                if s.points.count > 1 { chart }
            } else {
                Text("速度和各模型的耗时，到「逐帧找人和球」这一步才有。").font(.ui(size: 13)).foregroundStyle(Night.secondary)
            }

            HStack(spacing: 8) {
                tile("发热", Self.thermalName(s.thermal), String(localized: "第 \(s.thermal.rawValue + 1) 档 / 共 4 档"), color: Self.thermalColor(s.thermal))
                tile("CPU（本 App）", s.cpuCores.map { String(localized: "\(String(format: "%.1f", $0)) 核") } ?? "—",
                     String(localized: "共 \(ProcessInfo.processInfo.activeProcessorCount) 核") + (s.cpuWatts.map { String(localized: " · \(String(format: "%.1f", $0)) 瓦") } ?? ""))
                tile("内存", s.memoryMB.map(Self.size) ?? "—", s.availableMB.map { String(localized: "还可用 \(Self.size($0))") } ?? " ")
            }

            if s.thermal == .critical {
                Text("手机过热了，分析会停一停等它降温。").font(.ui(size: 13)).foregroundStyle(Night.red)
            }

            if live, !s.stages.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(s.startFps == nil ? "各模型单次耗时" : "各模型单次耗时（和开头比）").font(.ui(size: 12)).foregroundStyle(Night.secondary)
                    ForEach(s.stages) { st in
                        HStack(spacing: 10) {
                            (Text(st.name).foregroundStyle(Night.text) + Text(" · \(st.chip)").foregroundStyle(Night.dim))
                                .lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            Text(String(format: "%.1f ms", st.ms)).foregroundStyle(Night.text)
                            Text(st.change.map { String(format: "%+.0f%%", $0 * 100) } ?? "—")
                                .foregroundStyle(Self.changeColor(st.change)).frame(width: 46, alignment: .trailing)
                        }
                        .font(.ui(size: 13).monospacedDigit())
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            Text(footer).font(.ui(size: 11)).foregroundStyle(Night.dim)
                .padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(Night.line).frame(height: 1) }
        }
        .nightCard(padding: 16, radius: 20)
    }

    private func num(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "—" }

    private var footer: String {
        var parts = [s.lowPower ? String(localized: "低电量模式 开（会变慢）") : String(localized: "低电量模式 关")]
        if let b = s.battery {
            let pct = Int((b * 100).rounded())
            parts.append(s.charging ? String(localized: "充电中 \(pct)%") : String(localized: "电量 \(pct)%"))
        }
        parts.append(String(localized: "iOS 不提供 GPU、神经引擎占用率和温度度数"))
        return parts.joined(separator: " · ")
    }

    private func tile(_ title: LocalizedStringKey, _ value: String, _ note: String, color: Color = Night.text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.ui(size: 11)).foregroundStyle(Night.secondary)
            Text(value).font(.ui(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(color)
            Text(note).font(.ui(size: 11).monospacedDigit()).foregroundStyle(Night.dim)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(Night.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: 速度曲线，下面一条是发热等级

    private var chart: some View {
        let pts = s.points
        let t1 = pts.last?.t ?? 0, t0 = pts.first?.t ?? 0
        let span = max(t1 - t0, 30)
        // 纵轴从最低速度的一半画起，掉速看得清楚
        let low = (pts.map(\.fps).min() ?? 0) * 0.5
        let top = max((pts.map(\.fps).max() ?? 1) * 1.05, low + 1)
        return VStack(alignment: .leading, spacing: 3) {
            Canvas { ctx, size in
                let bandH: CGFloat = 5, h = size.height - bandH - 4
                func x(_ t: Double) -> CGFloat { size.width * CGFloat(1 - (t1 - t) / span) }
                var line = Path()
                for (i, p) in pts.enumerated() {
                    let pt = CGPoint(x: x(p.t), y: h * CGFloat(1 - (p.fps - low) / (top - low)) + 1)
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                }
                ctx.stroke(line, with: .color(Night.text), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                // 发热等级：同一档连着的画成一段
                var i = 0
                while i < pts.count {
                    var j = i
                    while j + 1 < pts.count, pts[j + 1].thermal == pts[i].thermal { j += 1 }
                    let a = x(pts[i].t), b = j + 1 < pts.count ? x(pts[j + 1].t) : size.width
                    ctx.fill(Path(roundedRect: CGRect(x: a, y: size.height - bandH, width: max(b - a - 1, 1), height: bandH), cornerRadius: 2),
                             with: .color(Self.thermalColor(pts[i].thermal, band: true)))
                    i = j + 1
                }
            }
            .frame(height: 64)
            HStack {
                Text(span < 90 ? "\(Int(span)) 秒前" : "\(Int((span / 60).rounded())) 分钟前")
                Spacer()
                Text("曲线是速度，色条是发热等级")
                Spacer()
                Text("现在")
            }
            .font(.ui(size: 11)).foregroundStyle(Night.dim)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("速度曲线，最近 \(Int((span / 60).rounded())) 分钟")
    }

    static func thermalName(_ t: ProcessInfo.ThermalState) -> String {
        switch t {
        case .nominal: return String(localized: "正常")
        case .fair: return String(localized: "偏热")
        case .serious: return String(localized: "很热")
        case .critical: return String(localized: "过热")
        @unknown default: return String(localized: "—")
        }
    }

    static func thermalColor(_ t: ProcessInfo.ThermalState, band: Bool = false) -> Color {
        switch t {
        case .nominal: return Night.green
        case .fair: return band ? Night.secondary : Night.text
        case .serious: return band ? Night.red.opacity(0.55) : Night.red
        default: return Night.red
        }
    }

    static func changeColor(_ c: Double?) -> Color {
        guard let c else { return Night.dim }
        return c > 0.25 ? Night.red : (c > 0.1 ? Night.text : Night.dim)
    }

    static func size(_ mb: Double) -> String { mb >= 1000 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb) }
}

/// 进度圆环两边的小表盘：一直在那里，没有数据时是一条横线。
struct NightPerfDial: View {
    enum Kind { case speed, thermal, cpu, memory }
    let kind: Kind
    let jobId: String
    @ObservedObject private var monitor = PerfMonitor.shared

    var body: some View {
        let s = monitor.state
        let v = value(s)
        VStack(spacing: 4) {
            ZStack {
                NightRing(progress: v.progress, size: 52, width: 5, color: v.color)
                Text(v.text).font(.ui(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(v.text == "—" ? Night.dim : Night.text)
                    .lineLimit(1).minimumScaleFactor(0.6).frame(width: 38)
            }
            Text(v.label).font(.ui(size: 11)).foregroundStyle(Night.secondary).lineLimit(1)
        }
        .dynamicTypeSize(...DynamicTypeSize.large)   // 圆环大小是定的
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(v.label) \(v.text)")
    }

    private func value(_ s: PerfMonitor.State) -> (text: String, label: String, progress: Double, color: Color) {
        switch kind {
        case .speed:
            guard s.jobId == jobId, let r = s.recentFps else { return ("—", String(localized: "帧/秒"), 0, Night.dim) }
            let share = s.startFps.map { $0 > 0 ? r / $0 : 1 } ?? 1
            return (String(format: r < 10 ? "%.1f" : "%.0f", r), String(localized: "帧/秒"), share, share < 0.8 ? Night.red : Night.green)
        case .thermal:
            return (NightPerfPanel.thermalName(s.thermal), String(localized: "发热"), Double(s.thermal.rawValue + 1) / 4, NightPerfPanel.thermalColor(s.thermal))
        case .cpu:
            guard let c = s.cpuCores else { return ("—", String(localized: "CPU 核"), 0, Night.dim) }
            return (String(format: "%.1f", c), String(localized: "CPU 核"), c / Double(max(ProcessInfo.processInfo.activeProcessorCount, 1)), Night.text)
        case .memory:
            guard let m = s.memoryMB else { return ("—", String(localized: "内存"), 0, Night.dim) }
            let share = s.availableMB.map { m / (m + $0) } ?? 0
            return m >= 1000 ? (String(format: "%.1f", m / 1024), String(localized: "内存 GB"), share, share > 0.8 ? Night.red : Night.text)
                : (String(format: "%.0f", m), String(localized: "内存 MB"), share, share > 0.8 ? Night.red : Night.text)
        }
    }
}
