import SwiftUI

/// 「夜场」风格（用户 2026-12-09 选的方向 A）：深色底、视频放最上面、黄色只留给「你这一边」和主要按钮。
/// 设计稿在 Design 画布「iOS App 界面重新设计」。
enum Night {
    static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: a)
    }

    static let bg = hex(0x0B100E)
    static let surface = hex(0x151C19)
    static let surface2 = hex(0x1D2622)
    static let text = hex(0xF2F5F3)
    static let secondary = hex(0x9BA8A1)
    static let dim = hex(0x7E8B85)
    static let muted = hex(0x2F3B36)
    static let yellow = hex(0xFFD23F)
    static let onYellow = hex(0x1A1708)
    /// 远端一方。
    static let blue = hex(0x7CC4FF)
    static let red = hex(0xFF8A7A)
    static let green = hex(0x4CD6A0)
    static let line = Color.white.opacity(0.08)
    static let outline = Color.white.opacity(0.16)

    /// 数字用圆体、等宽数字。
    static func num(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded).monospacedDigit() }

    static func side(_ s: String?) -> Color { s == "far" ? blue : yellow }
}

/// 深色卡片。
struct NightCard: ViewModifier {
    var padding: CGFloat = 16
    var radius: CGFloat = 24
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Night.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

extension View {
    func nightCard(padding: CGFloat = 16, radius: CGFloat = 24) -> some View { modifier(NightCard(padding: padding, radius: radius)) }
}

/// 主要按钮：黄色胶囊。
struct NightPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 56
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(Night.onYellow)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(Night.yellow.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
    }
}

/// 次要按钮：描边胶囊。
struct NightOutlineButtonStyle: ButtonStyle {
    var color: Color = Night.text
    var height: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 14)
            .frame(minHeight: height)
            .background(Color.white.opacity(configuration.isPressed ? 0.08 : 0), in: Capsule())
            .overlay(Capsule().stroke(Night.outline, lineWidth: 1))
    }
}

/// 一个大数字加一行说明。
struct NightStat: View {
    let value: String
    var unit: String = ""
    let label: String
    var size: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(Night.num(size)).foregroundStyle(Night.text)
                if !unit.isEmpty { Text(unit).font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.system(size: 12)).foregroundStyle(Night.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 圆环进度。
struct NightRing: View {
    let progress: Double
    var size: CGFloat = 34
    var width: CGFloat = 4
    var color: Color = Night.yellow

    var body: some View {
        ZStack {
            Circle().stroke(Night.hex(0x2A3530), lineWidth: width)
            Circle().trim(from: 0, to: max(0.02, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("进度 \(Int(progress * 100))%")
    }
}

/// 菜单和「我」里的一行：图标、标题、一行说明，右边是箭头或者别的东西。
struct NightRow<Trailing: View>: View {
    var icon: String? = nil
    let title: String
    var sub: String? = nil
    var color: Color = Night.text
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon).font(.system(size: 17)).foregroundStyle(color == Night.text ? Night.secondary : color).frame(width: 26)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(color)
                if let sub, !sub.isEmpty { Text(sub).font(.system(size: 13)).foregroundStyle(Night.secondary).lineLimit(2) }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}

extension NightRow where Trailing == NightChevron {
    init(icon: String? = nil, title: String, sub: String? = nil, color: Color = Night.text) {
        self.init(icon: icon, title: title, sub: sub, color: color) { NightChevron() }
    }
}

struct NightChevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.hex(0x5E6B65))
    }
}

/// 几行放在一张卡片里，行和行之间一条细线。
struct NightGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content()) { rows in
                ForEach(rows) { row in
                    row
                    if row.id != rows.last?.id { Rectangle().fill(Night.line).frame(height: 1).padding(.leading, 16) }
                }
            }
        }
        .background(Night.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// 一组的小标题。
struct NightSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
    }
}

/// 一场比赛的几个数字（比分、回合数、最长回合），首页和结果页都用。
@MainActor
final class MatchSummary: ObservableObject {
    struct Info: Equatable {
        var near = 0, far = 0
        var judged = 0, total = 0
        var longest = 0
        var hasPoints = false
    }

    @Published var info: [String: Info] = [:]
    private var keys: [String: String] = [:]

    func load(_ v: Video) async {
        let jobs = DeviceJobs.shared
        let labels = jobs.job(v.id)?.rallyWinners ?? [:]
        let key = ["points.json", "movement.json"].map { "\(v.result($0)?.size ?? -1)" }.joined(separator: "|") + "|\(labels.hashValue)"
        if keys[v.id] == key { return }
        keys[v.id] = key
        func doc(_ name: String) -> JSONValue? {
            guard v.has(name), let u = jobs.resultURL(v.id, name), let d = try? Data(contentsOf: u) else { return nil }
            return JSONValue.parse(d)
        }
        var out = Info()
        if let pts = doc("points.json") {
            let t = RallyTable(doc: pts, labels: labels)
            out = Info(near: t.sides["near"] ?? 0, far: t.sides["far"] ?? 0, judged: t.judged, total: t.total,
                       longest: t.rows.filter { !$0.deadBall }.map(\.hits).max() ?? 0, hasPoints: t.total > 0)
        } else if let mv = doc("movement.json") {
            out.total = mv["rallies"].array.count
        }
        info[v.id] = out
    }
}
