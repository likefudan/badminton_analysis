import SwiftUI

/// App 的深色界面：中性的深色底、视频放最上面，彩色只在小面积上出现。
/// 设计稿在 Design 画布「iOS App 界面重新设计」和「App 界面打磨：配色、悬浮栏、「我」页」。
enum Night {
    static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: a)
    }

    // 底色和灰都不带色相。彩色只有三种用处：主按钮（accent）、小面积的强调（tint）、两边球员（near / far），都压低了饱和度。
    static let bg = hex(0x0A0A0B)
    static let surface = hex(0x151517)
    static let surface2 = hex(0x1E1E21)
    static let text = hex(0xF4F4F1)
    /// 比正文暗一点的字（卡片上的说明、没选中的标签）。
    static let soft = hex(0xCFCFCB)
    static let secondary = hex(0x9D9DA2)
    static let dim = hex(0x84848A)
    /// 箭头这类很弱的图标。
    static let faint = hex(0x5F5F65)
    static let muted = hex(0x303034)
    /// 进度条、圆环的底。
    static let track = hex(0x242427)
    static let chip = hex(0x2B2B2F)
    /// 图表里的参考范围（职业选手的区间）。
    static let band = hex(0x3F3F44)
    /// 时间条上没判出胜负的回合。
    static let unjudged = hex(0x48484D)
    /// 示意图里的球场。
    static let court = hex(0x1B2A25)
    /// 主按钮、选中的标签：米白。
    static let accent = hex(0xF1F0EA)
    static let onAccent = hex(0x0E0E0F)
    /// 小面积的强调：文字按钮、圆环、选中的描边。
    static let tint = hex(0xF1F0EA)
    /// 近端一方（一般是你这边）：淡金。
    static let near = hex(0xE2D38C)
    /// 远端一方：雾蓝。
    static let far = hex(0x8FA9C8)
    /// 压在 near / far 色块上的字。
    static let onSide = hex(0x0E0E0F)
    static let red = hex(0xE08E80)
    static let green = hex(0x86C7A8)
    static let line = Color.white.opacity(0.08)
    static let outline = Color.white.opacity(0.16)

    /// 启动参数 `-legacyBars 1`：在新系统的模拟器上看 iOS 26 之前的样子（悬浮栏用半透明材质，不用系统玻璃）。
    static let legacyBars = UserDefaults.standard.bool(forKey: "legacyBars")

    /// 数字用圆体、等宽数字。
    static func num(_ size: CGFloat) -> NightFont { .ui(size: size, weight: .bold, design: .rounded).monospacedDigit() }
    /// 画在 Canvas 里的数字：图有多大就是多大，不跟系统字号变。
    static func canvasNum(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded).monospacedDigit() }

    static func side(_ s: String?) -> Color { s == "far" ? far : near }
}

/// 跟着系统「文字大小」变的字体：标准大小时就是写的这个字号。写法和 `.system(size:)` 一样，用 `.ui(size:)`。
struct NightFont {
    var size: CGFloat
    var weight: Font.Weight = .regular
    var design: Font.Design = .default
    var digits = false

    static func ui(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> NightFont {
        NightFont(size: size, weight: weight, design: design)
    }

    func monospacedDigit() -> NightFont { var f = self; f.digits = true; return f }
}

private struct NightFontModifier: ViewModifier {
    let font: NightFont
    @ScaledMetric private var size: CGFloat

    init(_ font: NightFont) {
        self.font = font
        // 大字本来就够大，放大得慢一点
        _size = ScaledMetric(wrappedValue: font.size, relativeTo: font.size >= 28 ? .largeTitle : font.size >= 20 ? .title2 : .body)
    }

    func body(content: Content) -> some View {
        let f = Font.system(size: size, weight: font.weight, design: font.design)
        content.font(font.digits ? f.monospacedDigit() : f)
    }
}

extension View {
    func font(_ f: NightFont) -> some View { modifier(NightFontModifier(f)) }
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

/// 主要按钮：米白胶囊。
struct NightPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 56
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(size: 17, weight: .bold))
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
            .font(.ui(size: 14, weight: .semibold))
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
    var unit: LocalizedStringKey? = nil
    let label: LocalizedStringKey
    var size: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(Night.num(size)).foregroundStyle(Night.text)
                if let unit { Text(unit).font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.ui(size: 13)).foregroundStyle(Night.secondary)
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
    let title: Text
    var sub: String? = nil
    var color: Color = Night.text
    var trailing: () -> Trailing

    /// title: a literal is looked up in the string catalog; sub is shown as given (localize it at the call).
    init(icon: String? = nil, title: LocalizedStringKey, sub: String? = nil, color: Color = Night.text, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.icon = icon; self.title = Text(title); self.sub = sub; self.color = color; self.trailing = trailing
    }
    /// A title that is not text of the app (a name, a file name): shown as it is.
    @_disfavoredOverload
    init(icon: String? = nil, title: String, sub: String? = nil, color: Color = Night.text, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.icon = icon; self.title = Text(verbatim: title); self.sub = sub; self.color = color; self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon).font(.ui(size: 17)).foregroundStyle(color == Night.text ? Night.secondary : color).frame(width: 26)
            }
            VStack(alignment: .leading, spacing: 2) {
                title.font(.ui(size: 16, weight: .semibold)).foregroundStyle(color)
                if let sub, !sub.isEmpty { Text(sub).font(.ui(size: 13)).foregroundStyle(Night.secondary).lineLimit(2) }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}

extension NightRow where Trailing == NightChevron {
    init(icon: String? = nil, title: LocalizedStringKey, sub: String? = nil, color: Color = Night.text) {
        self.init(icon: icon, title: title, sub: sub, color: color) { NightChevron() }
    }
    @_disfavoredOverload
    init(icon: String? = nil, title: String, sub: String? = nil, color: Color = Night.text) {
        self.init(icon: icon, title: title, sub: sub, color: color) { NightChevron() }
    }
}

struct NightChevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.faint)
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
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.secondary)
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

    /// 一份一份地读（文件不小，首页一打开好几段一起读会抢）。不占主线程。
    private actor Reader {
        func read(points: URL?, movement: URL?, labels: [String: String], edits: [RallyEdit]) -> Info {
            func doc(_ u: URL?) -> JSONValue? { u.flatMap { try? Data(contentsOf: $0) }.flatMap { JSONValue.parse($0) } }
            var out = Info()
            if let pts = doc(points) {
                let t = RallyTable(doc: pts, labels: labels, edits: edits)
                out = Info(near: t.sides["near"] ?? 0, far: t.sides["far"] ?? 0, judged: t.judged, total: t.total,
                           longest: t.rows.filter { !$0.deadBall }.map(\.hits).max() ?? 0, hasPoints: t.total > 0)
            } else if let mv = doc(movement) {
                out.total = mv["rallies"].array.count
            }
            return out
        }
    }
    private static let reader = Reader()

    func load(_ v: Video) async {
        let jobs = DeviceJobs.shared
        let labels = jobs.job(v.id)?.rallyWinners ?? [:]
        let edits = jobs.job(v.id)?.rallyEdits ?? []
        let key = ["points.json", "movement.json"].map { "\(v.result($0)?.size ?? -1)" }.joined(separator: "|") + "|\(labels.hashValue)|\(edits.map(\.id))"
        if keys[v.id] == key { return }
        keys[v.id] = key
        func url(_ name: String) -> URL? { v.has(name) ? jobs.resultURL(v.id, name) : nil }
        let out = await Self.reader.read(points: url("points.json"), movement: url("movement.json"), labels: labels, edits: edits)
        if keys[v.id] == key { info[v.id] = out }   // 读的时候又改了判分，以后一次读的为准
    }
}

// MARK: 悬浮的栏

extension View {
    /// 悬浮栏和悬浮按钮的底：iOS 26 起是系统的玻璃，更早的系统用半透明材质。
    @ViewBuilder
    func nightGlass<S: Shape>(in shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *), !Night.legacyBars {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else if let tint {
            background(tint, in: shape)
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

/// 导航栏藏起来以后，系统默认就不让从屏幕左边缘往右划返回了。把它垫在那一页后面，划回还能用。
/// 只在不是最底下一页时放行（在最底下一页放行会把导航卡住）。
struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController { Probe() }
    func updateUIViewController(_ vc: UIViewController, context: Context) {}

    private final class Probe: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.delegate = Gate.shared
            navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        }
    }

    private final class Gate: NSObject, UIGestureRecognizerDelegate {
        static let shared = Gate()

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            var r: UIResponder? = gestureRecognizer.view
            while let x = r {
                if let nav = x as? UINavigationController { return nav.viewControllers.count > 1 }
                r = x.next
            }
            return false
        }
    }
}
