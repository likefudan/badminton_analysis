import AVFoundation
import SwiftUI

/// 顶部的视频滚出去以后，右下角的小窗：接着放同一个播放器，边看数据边看回放。
/// 点画面播放或暂停，左上角回到大视频，右上角关掉（往右划也能关）。
struct MiniPlayer: View {
    let player: AVPlayer
    let expand: () -> Void
    let close: () -> Void

    @StateObject private var clock = PlayerClock()
    @State private var playing = false
    @State private var slide: CGFloat = 0
    static let width: CGFloat = 156

    var body: some View {
        PlayerLayerView(player: player)
            .frame(width: Self.width, height: Self.width * 9 / 16)
            .background(Color.black)
            .overlay {
                if !playing {
                    Image(systemName: "play.fill").font(.system(size: 22)).foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { toggle() }
            .accessibilityElement()
            .accessibilityLabel(playing ? "暂停" : "播放")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { toggle() }
            .overlay(alignment: .topLeading) { corner("arrow.up.left.and.arrow.down.right", "回到大视频", expand) }
            .overlay(alignment: .topTrailing) { corner("xmark", "关掉小窗", close) }
            .overlay(alignment: .bottomLeading) {
                Capsule().fill(Night.accent)
                    .frame(width: Self.width * CGFloat(clock.duration > 0 ? min(1, clock.time / clock.duration) : 0), height: 2.5)
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Night.outline, lineWidth: 1).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
            .offset(x: slide)
            .opacity(1 - Double(min(0.6, slide / 260)))
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { slide = max(0, $0.translation.width) }
                    .onEnded { v in
                        if v.predictedEndTranslation.width > 110 { close() } else { withAnimation(.snappy) { slide = 0 } }
                    }
            )
            .onAppear { clock.attach(player) }
            .onChange(of: ObjectIdentifier(player)) { _, _ in clock.attach(player) }
            .onReceive(player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { playing = $0 != .paused }
    }

    private func toggle() {
        if playing { player.pause(); return }
        // 放完了再点：从头放
        if clock.duration > 0, clock.time >= clock.duration - 0.1 { player.seek(to: .zero) }
        player.play()
    }

    private func corner(_ icon: String, _ label: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(.black.opacity(0.5), in: Circle())
                .padding(6).padding(4)      // 看着小，点得到的地方 44 点
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// 只有画面、没有控件的播放层。
private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class Host: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.video.videoGravity = .resizeAspectFill
        v.video.player = player
        return v
    }
    func updateUIView(_ v: Host, context: Context) { if v.video.player !== player { v.video.player = player } }
    static func dismantleUIView(_ v: Host, coordinator: ()) { v.video.player = nil }
}
