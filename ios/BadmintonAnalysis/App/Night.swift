import SwiftUI

/// 「夜场」风格（用户 2026-12-09 选的方向 A）：深色底、视频放最上面、黄色只留给「你这一边」和主要按钮。
/// 设计稿在 Design 画布「iOS App 界面重新设计」。
enum Night {
    static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: a)
    }

    /// 一套颜色。底色和灰都不带色相；彩色只有三种用处：主按钮（accent）、小面积的强调（tint）、两边球员（near / far）。
    struct Palette {
        var bg: UInt32, surface: UInt32, surface2: UInt32, muted: UInt32
        var text: UInt32, soft: UInt32, secondary: UInt32, dim: UInt32, faint: UInt32
        var track: UInt32, band: UInt32, chip: UInt32, unjudged: UInt32, court: UInt32
        var accent: UInt32, onAccent: UInt32, tint: UInt32
        var near: UInt32, far: UInt32, red: UInt32, green: UInt32
    }

    static let palettes: [String: Palette] = [
        // 改之前的颜色，留着对比
        "old": Palette(bg: 0x0B100E, surface: 0x151C19, surface2: 0x1D2622, muted: 0x2F3B36,
                       text: 0xF2F5F3, soft: 0xC9D3CE, secondary: 0x9BA8A1, dim: 0x7E8B85, faint: 0x5E6B65,
                       track: 0x232D29, band: 0x3D4A44, chip: 0x2A3530, unjudged: 0x46534D, court: 0x10342A,
                       accent: 0xFFD23F, onAccent: 0x1A1708, tint: 0xFFD23F,
                       near: 0xFFD23F, far: 0x7CC4FF, red: 0xFF8A7A, green: 0x4CD6A0),
        // A 黑白：主按钮米白，彩色只留给两边球员
        "a": Palette(bg: 0x0A0A0B, surface: 0x151517, surface2: 0x1E1E21, muted: 0x303034,
                     text: 0xF4F4F1, soft: 0xCFCFCB, secondary: 0x9D9DA2, dim: 0x84848A, faint: 0x5F5F65,
                     track: 0x242427, band: 0x3F3F44, chip: 0x2B2B2F, unjudged: 0x48484D, court: 0x1B2A25,
                     accent: 0xF1F0EA, onAccent: 0x0E0E0F, tint: 0xF1F0EA,
                     near: 0xE2D38C, far: 0x8FA9C8, red: 0xE08E80, green: 0x86C7A8),
        // B 奶黄：还是黄，淡一档，面积小一些
        "b": Palette(bg: 0x0B0B0C, surface: 0x161617, surface2: 0x1F1F21, muted: 0x313134,
                     text: 0xF4F3EE, soft: 0xD0CFC9, secondary: 0x9E9DA0, dim: 0x858488, faint: 0x605F63,
                     track: 0x252527, band: 0x403F43, chip: 0x2C2C2E, unjudged: 0x49484C, court: 0x1F2A22,
                     accent: 0xEBDD92, onAccent: 0x16140A, tint: 0xEBDD92,
                     near: 0xEBDD92, far: 0x93AECB, red: 0xE08E80, green: 0x86C7A8),
        // C 青柠：偏冷的底，淡青柠做强调
        "c": Palette(bg: 0x0A0C0D, surface: 0x14171A, surface2: 0x1C2024, muted: 0x2E3338,
                     text: 0xF2F4F3, soft: 0xCBD0CF, secondary: 0x99A0A3, dim: 0x80878B, faint: 0x5B6165,
                     track: 0x22262A, band: 0x3C4247, chip: 0x292D32, unjudged: 0x454B50, court: 0x18292A,
                     accent: 0xCDE58F, onAccent: 0x0F1408, tint: 0xCDE58F,
                     near: 0xCDE58F, far: 0xA9A6DC, red: 0xE58F86, green: 0x7FCDB4),
    ]

    /// 现在用哪一套。启动参数 `-palette a|b|c|old` 可以换（对比截图用）。
    static let p: Palette = palettes[UserDefaults.standard.string(forKey: "palette") ?? ""] ?? palettes["old"]!

    static let bg = hex(p.bg)
    static let surface = hex(p.surface)
    static let surface2 = hex(p.surface2)
    static let text = hex(p.text)
    /// 比正文暗一点的字（卡片上的说明、没选中的标签）。
    static let soft = hex(p.soft)
    static let secondary = hex(p.secondary)
    static let dim = hex(p.dim)
    /// 箭头这类很弱的图标。
    static let faint = hex(p.faint)
    static let muted = hex(p.muted)
    /// 进度条、圆环的底。
    static let track = hex(p.track)
    static let chip = hex(p.chip)
    /// 图表里的参考范围（职业选手的区间）。
    static let band = hex(p.band)
    /// 时间条上没判出胜负的回合。
    static let unjudged = hex(p.unjudged)
    /// 示意图里的球场。
    static let court = hex(p.court)
    /// 主按钮、选中的标签。
    static let accent = hex(p.accent)
    static let onAccent = hex(p.onAccent)
    /// 小面积的强调：文字按钮、圆环、选中的描边。
    static let tint = hex(p.tint)
    /// 近端一方（一般是你这边）。
    static let near = hex(p.near)
    /// 远端一方。
    static let far = hex(p.far)
    /// 压在 near / far 色块上的字。
    static let onSide = hex(p.onAccent)
    static let red = hex(p.red)
    static let green = hex(p.green)
    static let line = Color.white.opacity(0.08)
    static let outline = Color.white.opacity(0.16)

    /// 数字用圆体、等宽数字。
    static func num(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded).monospacedDigit() }

    static func side(_ s: String?) -> Color { s == "far" ? far : near }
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
            .foregroundStyle(Night.onAccent)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(Night.accent.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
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
    var color: Color = Night.tint

    var body: some View {
        ZStack {
            Circle().stroke(Night.chip, lineWidth: width)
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
        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.faint)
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

// MARK: 悬浮的栏

extension View {
    /// 浮在内容上面的栏：内容从它下面滚过去。iOS 26 起系统会把栏后面的内容边缘变虚。
    @ViewBuilder
    func nightFloatingBar<Bar: View>(edge: VerticalEdge, @ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26.0, *) {
            safeAreaBar(edge: edge, spacing: 0, content: bar)
                .scrollEdgeEffectStyle(.soft, for: edge == .top ? .top : .bottom)
        } else {
            safeAreaInset(edge: edge, spacing: 0, content: bar)
        }
    }

    /// 悬浮栏和悬浮按钮的底：iOS 26 起是系统的玻璃，更早的系统用半透明材质。
    @ViewBuilder
    func nightGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape).overlay(shape.stroke(Night.line, lineWidth: 1))
        }
    }
}

/// 悬浮的圆按钮（返回、更多、头像）。
struct NightGlassCircle<Label: View>: View {
    var size: CGFloat = 48
    let action: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(Night.text)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .nightGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
    }
}

/// 导航栏藏起来以后，从屏幕左边缘往右划还能返回。
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
