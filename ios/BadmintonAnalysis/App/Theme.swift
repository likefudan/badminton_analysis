import SwiftUI

/// Colours and shared styles, from the logo: court green #0B6B4F and shuttle yellow #FFD23F.
enum Theme {
    /// 界面风格：court = 球场绿（品牌色、大封面卡片）；native = 苹果原生（系统蓝、分组列表）。设置里切换，两种都保留（用户 2026-12-08 定的）。
    /// night = 夜场（用户 2026-12-09 选的新方向，默认）：深色、视频优先。另外两种先留着，等夜场各页做完再去掉。
    enum Style: String { case night, court, native }
    static var style: Style { Style(rawValue: UserDefaults.standard.string(forKey: "uiStyle") ?? "") ?? .night }
    static var isCourt: Bool { style == .court }
    static var isNight: Bool { style == .night }

    static let green = Color(red: 0x0B / 255, green: 0x6B / 255, blue: 0x4F / 255)
    static let yellow = Color(red: 0xFF / 255, green: 0xD2 / 255, blue: 0x3F / 255)
    /// Accent that also reads on dark backgrounds (AccentColor asset: brand green, lighter in dark mode).
    static var accent: Color { isNight ? Night.yellow : isCourt ? Color.accentColor : Color.blue }
    /// Filled buttons and selected chips.
    static var primary: Color { isNight ? Night.yellow : isCourt ? green : Color.blue }
    /// Text on a filled button.
    static var onPrimary: Color { isNight ? Night.onYellow : .white }
    static var page: Color { isNight ? Night.bg : Color(.systemGroupedBackground) }
    static var card: Color { isNight ? Night.surface : Color(.secondarySystemGroupedBackground) }
    static let radius: CGFloat = 18

    static let heroGradient = LinearGradient(colors: [green, Color(red: 0.03, green: 0.33, blue: 0.25)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// A rounded card on the grouped page background.
struct CardStyle: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardStyle(padding: padding)) }
}

/// Status pill: tinted background, coloured text.
struct Pill: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Big filled button in brand green.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Theme.onPrimary)
            .background(Theme.primary.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Secondary button: tinted, rounded.
struct SoftButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .foregroundStyle(color)
            .background(color.opacity(configuration.isPressed ? 0.22 : 0.12), in: Capsule())
    }
}

extension ButtonStyle where Self == SoftButtonStyle {
    static var soft: SoftButtonStyle { SoftButtonStyle() }
    static func soft(_ color: Color) -> SoftButtonStyle { SoftButtonStyle(color: color) }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}
