import SwiftUI

/// 跑位分析: the movement and positioning cards (PNG from the Mac), tap to zoom.
struct CardsTab: View {
    let video: Video
    @EnvironmentObject var model: ResultModel

    var body: some View {
        let names = model.names(video)
        let cards = video.results.compactMap { r -> (ResultFile, String)? in
            if let m = r.name.firstMatch(of: #/^movement\.(.+)\.png$/#) {
                let id = String(m.1)
                return (r, "跑动卡片 · " + (names[id] ?? "\(id) 号"))
            }
            if let m = r.name.firstMatch(of: #/^positioning\.(near|far)\.png$/#) {
                return (r, "站位卡片 · " + (m.1 == "near" ? "近端" : "远端"))
            }
            return nil
        }
        // Same order as the website: movement cards first, then positioning.
        let sorted = cards.filter { $0.0.name.hasPrefix("movement.") } + cards.filter { $0.0.name.hasPrefix("positioning.") }
        if sorted.isEmpty {
            WaitingNote(video: video)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(sorted, id: \.0.name) { r, title in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(title).font(.headline)
                        ZoomableResultImage(videoId: video.id, name: r.name, size: r.size)
                    }
                    .card(padding: 12)
                }
                Text("点图片可以放大").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
