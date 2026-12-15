import SwiftUI

// 会收起来的玻璃栏：往下看内容时让开，往回划一点就回来。首页的主按钮、结果页底部的标签栏和顶上滑进来的标题都用这里的。

// MARK: 跟着滚动收起

/// 往下滚了一段就收起，往回滚一点、或者回到最上面就展开。两头的回弹不算。
private struct CollapseOnScroll: ViewModifier {
    @Binding var collapsed: Bool
    /// 不用 @State 存数字：每滚一点都会变，存成状态会让整页跟着重画。
    private final class Track { var turn: CGFloat = 0; var phase = ScrollPhase.idle }
    @State private var track = Track()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private struct Place: Equatable { var y: CGFloat; var end: CGFloat }

    func body(content: Content) -> some View {
        content.onScrollGeometryChange(for: Place.self) { g in
            Place(y: g.contentOffset.y + g.contentInsets.top,
                  end: g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom - g.bounds.height)
        } action: { _, new in
            // 开着旁白时不收：收起来的按钮念不到
            let y = min(new.y, new.end)  // 滚到底再回弹的那一段不算往回滚
            if y < 40 || voiceOver { track.turn = max(0, y); set(false); return }
            // 换标签、点标题回顶部时是程序在滚，栏不跟着动
            guard track.phase == .interacting || track.phase == .decelerating else { track.turn = y; return }
            if collapsed {
                track.turn = max(track.turn, y)
                // 只有手指往回划才展开：滚到底以后自己弹回来的不算
                if track.phase != .interacting { track.turn = y } else if track.turn - y > 24 { track.turn = y; set(false) }
            } else {
                track.turn = min(track.turn, y)
                if y - track.turn > 48 { track.turn = y; set(true) }
            }
        }
        .onScrollPhaseChange { _, phase in track.phase = phase }
    }

    private func set(_ on: Bool) {
        guard collapsed != on else { return }
        withAnimation(.smooth(duration: 0.35)) { collapsed = on }
    }
}

extension View {
    func collapsesOnScroll(_ collapsed: Binding<Bool>) -> some View { modifier(CollapseOnScroll(collapsed: collapsed)) }

    /// 浮在最下面的玻璃栏。不用系统的边缘虚化：虚化会先把栏后面的内容糊暗，玻璃就没有东西可以透、可以折射了。
    @ViewBuilder
    func nightGlassBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26.0, *), !Night.legacyBars {
            safeAreaInset(edge: .bottom, spacing: 0) {
                bar().background(alignment: .bottom) {
                    // 很淡的一层渐变，栏上的字压在亮的内容上也看得清，又不把内容盖没
                    LinearGradient(colors: [Night.bg.opacity(0), Night.bg.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
                }
            }
            .scrollEdgeEffectHidden(true, for: .bottom)
        } else {
            safeAreaInset(edge: .bottom, spacing: 0, content: bar)
        }
    }

    /// 页面自己的大标题滚出去以后，顶上滑进来一条小标题。一开始滚，状态栏后面就垫一层渐变，时间和内容不叠在一起。
    func nightTopTitle<Title: View>(shown: Bool, @ViewBuilder _ title: @escaping () -> Title) -> some View {
        modifier(NightTopTitle(shown: shown, title: title))
    }
}

private struct NightTopTitle<Title: View>: ViewModifier {
    let shown: Bool
    @ViewBuilder let title: () -> Title
    @State private var scrolled = false
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 6 } action: { _, on in scrolled = on }
            .modifier(NoTopEdgeEffect())
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    Color.clear.frame(height: shown ? 52 : 8)
                        .background(alignment: .top) {
                            LinearGradient(stops: [.init(color: Night.bg.opacity(0.98), location: 0), .init(color: Night.bg.opacity(0.92), location: 0.6), .init(color: Night.bg.opacity(0), location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                                .ignoresSafeArea(edges: .top)
                        }
                        .opacity(scrolled ? 1 : 0)
                        .allowsHitTesting(false)
                    if shown {
                        title().transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.smooth(duration: 0.35), value: shown)
                .animation(.smooth(duration: 0.25), value: scrolled)
            }
    }
}

/// 顶上自己垫了渐变，系统的边缘虚化就不要了（两层叠在一起会发糊）。
private struct NoTopEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.scrollEdgeEffectHidden(true, for: .top) } else { content }
    }
}

/// 几块玻璃放在一个容器里，靠近时会融在一起，变形时是同一块玻璃在变。
struct NightGlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *), !Night.legacyBars {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

// MARK: 底部标签栏

/// 结果页底部的玻璃栏：返回、标签、更多。按住标签左右拖，选中的那块玻璃跟着手指走，松手停在哪个就切到哪个。
/// 收起时只剩返回和当前标签，点一下当前标签就展开。
struct NightTabBar<ID: Hashable>: View {
    struct Item { var id: ID; var label: String; var icon: String }

    let items: [Item]
    let selection: ID
    @Binding var collapsed: Bool
    let select: (ID) -> Void
    let back: () -> Void
    let more: () -> Void

    @State private var drag: CGFloat?
    @State private var ticks = 0
    @Environment(\.accessibilityReduceMotion) private var still

    private var index: Int { items.firstIndex { $0.id == selection } ?? 0 }
    private let height: CGFloat = 56

    var body: some View {
        NightGlassGroup {
            HStack(spacing: 8) {
                NightGlassCircle(size: collapsed ? 48 : height, action: back) {
                    Image(systemName: "chevron.left").font(.ui(size: 18, weight: .semibold))
                }
                .accessibilityLabel("返回")
                tabs
                if collapsed {
                    Spacer(minLength: 0)
                } else {
                    NightGlassCircle(size: height, action: more) {
                        Image(systemName: "ellipsis").font(.ui(size: 18, weight: .semibold))
                    }
                    .accessibilityLabel("更多：改标题、球员名字、存视频、重新分析、删除")
                    .transition(still ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        // 高度不跟着收起变：变了会改滚动的边距，内容会跳
        .frame(height: height)
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
        .dynamicTypeSize(...DynamicTypeSize.large)   // 和系统的标签栏一样不放大，按住会在屏幕中间放大显示
        .sensoryFeedback(.selection, trigger: ticks)
        .sensoryFeedback(.selection, trigger: selection)
    }

    private var tabs: some View {
        ZStack {
            if collapsed {
                Button { withAnimation(.smooth(duration: 0.35)) { collapsed = false } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: items[index].icon).font(.ui(size: 16, weight: .semibold))
                        Text(items[index].label).font(.ui(size: 15, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundStyle(Night.text)
                    .padding(.horizontal, 18).frame(height: 48)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityHint("展开标签栏")
                .transition(.opacity)
            } else {
                GeometryReader { g in strip(g.size.width) }
                    .frame(height: height)
                    .transition(.opacity)
            }
        }
        .nightGlass(in: Capsule(), interactive: true)
    }

    /// 四个标签和垫在选中标签后面的亮块。
    private func strip(_ width: CGFloat) -> some View {
        let inset: CGFloat = 4
        let slot = (width - inset * 2) / CGFloat(items.count)
        let half = slot / 2
        let x = drag.map { min(max($0, inset + half), width - inset - half) } ?? (inset + half + slot * CGFloat(index))
        let over = min(max(Int((x - inset) / slot), 0), items.count - 1)
        return ZStack(alignment: .topLeading) {
            NightLens(lifted: drag != nil)
                .frame(width: slot, height: height - inset * 2)
                .position(x: x, y: height / 2)
            HStack(spacing: 0) {
                ForEach(items.indices, id: \.self) { i in
                    let on = over == i
                    VStack(spacing: 3) {
                        Image(systemName: items[i].icon).font(.ui(size: 17, weight: on ? .semibold : .regular)).frame(height: 20)
                        Text(items[i].label).font(.ui(size: 11, weight: on ? .semibold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(on ? Night.text : Night.soft)
                    .frame(width: slot, height: height)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(items[i].label)
                    .accessibilityShowsLargeContentViewer { Label(items[i].label, systemImage: items[i].icon) }
                    .accessibilityAddTraits(index == i ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { select(items[i].id) }
                }
            }
            .padding(.horizontal, inset)
        }
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    // 轻点时亮块滑过去；拖起来以后贴着手指走
                    let moved = abs(v.translation.width) > 4
                    withAnimation(moved && drag != nil ? .interactiveSpring(duration: 0.15) : .snappy(duration: 0.25)) { drag = v.location.x }
                    let now = min(max(Int((v.location.x - inset) / slot), 0), items.count - 1)
                    if moved && now != over { ticks += 1 }
                }
                .onEnded { v in
                    let to = min(max(Int((v.location.x - inset) / slot), 0), items.count - 1)
                    withAnimation(.snappy(duration: 0.3)) { drag = nil; select(items[to].id) }
                }
        )
    }
}

/// 选中标签的亮块：平时是一层淡白，按住时浮起来变成一块放大的透明玻璃。
private struct NightLens: View {
    let lifted: Bool

    var body: some View {
        ZStack {
            Capsule().fill(Color.white.opacity(lifted ? 0.06 : 0.16))
            if lifted, #available(iOS 26.0, *), !Night.legacyBars {
                Capsule().fill(Color.clear).glassEffect(.clear.interactive(), in: Capsule()).transition(.opacity)
            }
        }
        .scaleEffect(lifted ? 1.14 : 1)
        .animation(.snappy(duration: 0.25), value: lifted)
    }
}
