import SwiftUI

/// 几个老控件（卡片、小按钮）还在用的颜色，现在都指到夜场的配色（Night）上。
enum Theme {
    static var accent: Color { Night.yellow }
    static var card: Color { Night.surface }
    static let radius: CGFloat = 18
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
