import SwiftUI
import UIKit

/// Result pictures, from the recording's folder on this phone (decoded off the main thread, cached in memory).
actor ImageCache {
    static let shared = ImageCache()
    private let memory = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage?, Never>] = [:]

    func image(videoId: String, name: String, size: Int?) async -> UIImage? {
        let key = "\(videoId)/\(name)/\(size ?? 0)" as NSString
        if let hit = memory.object(forKey: key) { return hit }
        if let t = running[key as String] { return await t.value }
        let t = Task<UIImage?, Never> {
            guard let u = await DeviceJobs.shared.resultURL(videoId, name), let d = try? Data(contentsOf: u) else { return nil }
            return UIImage(data: d)?.preparingForDisplay() ?? UIImage(data: d)
        }
        running[key as String] = t
        let img = await t.value
        running[key as String] = nil
        if let img { memory.setObject(img, forKey: key) }
        return img
    }
}

struct RemoteImage: View {
    let videoId: String
    let name: String
    var size: Int? = nil
    var contentMode: ContentMode = .fit
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else if failed {
                Color.secondary.opacity(0.1).overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            } else {
                Color.secondary.opacity(0.1).overlay(ProgressView())
            }
        }
        .task(id: "\(videoId)/\(name)/\(size ?? 0)") {
            image = await ImageCache.shared.image(videoId: videoId, name: name, size: size)
            failed = image == nil
        }
    }
}

/// A card picture that opens full screen with pinch-to-zoom.
struct ZoomableResultImage: View {
    let videoId: String
    let name: String
    var size: Int?
    @State private var open = false

    var body: some View {
        RemoteImage(videoId: videoId, name: name, size: size)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .onTapGesture { open = true }
            .fullScreenCover(isPresented: $open) {
                ZoomView(videoId: videoId, name: name, size: size) { open = false }
            }
    }
}

private struct ZoomView: View {
    let videoId: String
    let name: String
    var size: Int?
    let close: () -> Void
    @State private var scale: CGFloat = 1
    @State private var last: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                RemoteImage(videoId: videoId, name: name, size: size)
                    .frame(width: UIScreen.main.bounds.width * scale)
                    .frame(minHeight: UIScreen.main.bounds.height * 0.8)
            }
            .gesture(MagnificationGesture()
                .onChanged { scale = max(1, min(5, last * $0)) }
                .onEnded { _ in last = scale })
            .onTapGesture(count: 2) { scale = scale > 1 ? 1 : 2.5; last = scale }
            Button(action: close) {
                Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white.opacity(0.8))
            }
            .padding()
        }
    }
}
