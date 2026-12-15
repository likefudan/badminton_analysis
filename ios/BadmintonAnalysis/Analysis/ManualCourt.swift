import AnalysisKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Court calibration by hand, for when the automatic one finds no court (the Mac's
/// `badminton calibrate` with clicks): the job pauses, the person drags the markers onto the
/// line crossings of a picture of the recording, and the analysis goes on with that court.
///
/// Files in the job's folder: court.manual.png (the median picture the automatic calibration
/// looked at, players walked away), court.guess.json (where its best near miss put the markers),
/// court.manual.txt (one line for the timing note once the court is placed).
enum ManualCourt {
    static func frameURL(_ dir: URL) -> URL { dir.appendingPathComponent("court.manual.png") }
    static func guessURL(_ dir: URL) -> URL { dir.appendingPathComponent("court.guess.json") }
    static func noteURL(_ dir: URL) -> URL { dir.appendingPathComponent("court.manual.txt") }

    /// Keeps what ManualCourtView needs.
    static func prepare(dir: URL, _ need: ManualCourtNeeded) throws {
        guard let img = cgImage(need.frame), let png = pngData(img) else { throw AnalysisError("存不下标定用的画面") }
        try png.write(to: frameURL(dir))
        let pts = need.guess.map(ManualCal.guess) ?? []
        let doc: [String: Any] = ["time_s": need.timeS, "points": pts.map { [$0.0, $0.1.x, $0.1.y] }]
        try JSONSerialization.data(withJSONObject: doc).write(to: guessURL(dir))
    }

    static func frame(_ dir: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(frameURL(dir) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func guess(_ dir: URL) -> [(String, Point)] {
        guard let d = try? Data(contentsOf: guessURL(dir)),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let a = o["points"] as? [[Any]] else { return [] }
        return a.compactMap { p in
            guard p.count == 3, let n = p[0] as? String, let x = (p[1] as? NSNumber)?.doubleValue,
                  let y = (p[2] as? NSNumber)?.doubleValue else { return nil }
            return (n, Point(x, y))
        }
    }

    static func note(dir: URL) -> String? { try? String(contentsOf: noteURL(dir), encoding: .utf8) }

    /// The court from these points (lens estimated from the picture, like `calibrate --lens auto`),
    /// written where DeviceAnalysis looks for it: <stem>.court.json and its preview <stem>.court.png.
    @discardableResult
    static func save(dir: URL, stem: String, points: [(String, Point)]) throws -> CourtCalibration {
        guard let img = frame(dir) else { throw AnalysisError("找不到标定用的画面") }
        let bgr = byteImage(img)
        let ordered = Court.markers.compactMap { m in points.first { $0.0 == m.0 } }
        let calib = try ManualCal.calibrate(bgr, points: ordered)
        try Data(calib.jsonValue().serialized(indent: 2).utf8).write(to: dir.appendingPathComponent("\(stem).court.json"))
        if let pic = CourtAutoCalibration.preview(bgr, calib), let png = pngData(pic) {
            try png.write(to: dir.appendingPathComponent("\(stem).court.png"))
        }
        var line = "手动标定，\(ordered.count) 个点，平均误差 \(String(format: "%.1f", calib.reprojectionErrorPx)) 像素"
        if let l = calib.lens { line += String(format: "，镜头 k1=%.4f", l.k1) }
        try line.write(to: noteURL(dir), atomically: true, encoding: .utf8)
        return calib
    }

    static func cgImage(_ img: ByteImage) -> CGImage? {
        let w = img.width, h = img.height
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            rgba[4 * i] = img.data[3 * i + 2]; rgba[4 * i + 1] = img.data[3 * i + 1]; rgba[4 * i + 2] = img.data[3 * i]
        }
        return rgba.withUnsafeMutableBytes { buf -> CGImage? in
            CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
    }

    /// BGR pixels of a picture (exact for the PNGs written by `prepare`).
    static func byteImage(_ img: CGImage) -> ByteImage {
        let w = img.width, h = img.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var out = ByteImage(width: w, height: h, channels: 3)
        for i in 0..<(w * h) {
            out.data[3 * i] = rgba[4 * i + 2]; out.data[3 * i + 1] = rgba[4 * i + 1]; out.data[3 * i + 2] = rgba[4 * i]
        }
        return out
    }
}

/// Drag the court's markers onto the picture. A touch in an empty place puts the marker being asked
/// for there; a touch near a placed marker moves it finely (a third of the finger's way). A
/// magnified view shows where the marker sits while it moves.
struct ManualCourtView: View {
    let dir: URL
    let stem: String
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var image: CGImage?
    @State private var points: [String: CGPoint] = [:]   // picture pixels
    @State private var order: [String] = []               // in the order they were placed
    @State private var skipped: Set<String> = []
    @State private var dragging: String?
    @State private var dragStart: CGPoint = .zero
    @State private var saving = false
    @State private var saved = false
    @State private var error: String?

    private static let names = Court.markers.map(\.0)

    private var current: String? { Self.names.first { points[$0] == nil && !skipped.contains($0) } }

    /// The court the points give (without the lens: that is fitted when saving), for drawing the lines.
    private var fit: CourtCalibration? {
        guard points.count >= 4, let img = image else { return nil }
        let pts = Self.names.compactMap { n in points[n].map { (n, Point(Double($0.x), Double($0.y))) } }
        return try? CourtCalibration(imagePoints: pts, frameSize: (img.width, img.height))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let img = image {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            picture(img).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            prompt
                        }
                        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 16)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .safeAreaInset(edge: .bottom, spacing: 0) { buttons }
                } else {
                    ContentUnavailableView("找不到标定用的画面", systemImage: "photo", description: Text("请删除这次分析，重新选录像。"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Night.bg.ignoresSafeArea())
            .navigationTitle("手动标定球场")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(!order.isEmpty)   // 拖点的时候别把整页划掉
        .sensoryFeedback(trigger: dragging) { old, new in new != nil ? .impact(weight: .light) : old != nil ? .selection : nil }
        .sensoryFeedback(.success, trigger: saved)
        .task { load() }
    }

    private func load() {
        image = ManualCourt.frame(dir)
        for (n, p) in ManualCourt.guess(dir) { points[n] = CGPoint(x: p.x, y: p.y); order.append(n) }
    }

    private func picture(_ img: CGImage) -> some View {
        let W = CGFloat(img.width), H = CGFloat(img.height)
        return GeometryReader { geo in
            let s = min(geo.size.width / W, geo.size.height / H)
            let ox = (geo.size.width - W * s) / 2, oy = (geo.size.height - H * s) / 2
            let toView = { (p: CGPoint) in CGPoint(x: ox + p.x * s, y: oy + p.y * s) }
            let toPic = { (v: CGPoint) in CGPoint(x: min(max((v.x - ox) / s, 0), W - 1), y: min(max((v.y - oy) / s, 0), H - 1)) }
            ZStack(alignment: .topLeading) {
                Image(decorative: img, scale: 1).resizable().frame(width: W * s, height: H * s).offset(x: ox, y: oy)
                Canvas { ctx, _ in
                    if let c = fit {
                        var path = Path()
                        for (a, b) in Court.lines() {
                            let p = c.toImage(a), q = c.toImage(b)
                            path.move(to: toView(CGPoint(x: p.x, y: p.y))); path.addLine(to: toView(CGPoint(x: q.x, y: q.y)))
                        }
                        ctx.stroke(path, with: .color(.green.opacity(0.8)), lineWidth: 1)
                    }
                    for (k, n) in Self.names.enumerated() {
                        guard let p = points[n] else { continue }
                        let v = toView(p)
                        let r: CGFloat = n == dragging ? 9 : 6
                        ctx.stroke(Path(ellipseIn: CGRect(x: v.x - r, y: v.y - r, width: 2 * r, height: 2 * r)),
                                   with: .color(n == dragging ? .yellow : .red), lineWidth: 2)
                        ctx.draw(Text("\(k + 1)").font(.caption2.bold()).foregroundColor(.yellow), at: CGPoint(x: v.x + 10, y: v.y - 10))
                    }
                }
                .allowsHitTesting(false)
                if let n = dragging, let p = points[n] {
                    loupe(img, at: p)
                        .offset(x: toView(p).x < geo.size.width / 2 ? geo.size.width - 128 : 8, y: 8)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if dragging == nil {
                        let near = points.min { hypot(toView($0.value).x - g.startLocation.x, toView($0.value).y - g.startLocation.y)
                            < hypot(toView($1.value).x - g.startLocation.x, toView($1.value).y - g.startLocation.y) }
                        if let near, hypot(toView(near.value).x - g.startLocation.x, toView(near.value).y - g.startLocation.y) < 28 {
                            dragging = near.key
                            dragStart = near.value
                        } else if let n = current {
                            dragging = n
                            dragStart = toPic(g.startLocation)
                            points[n] = dragStart
                            order.append(n)
                        } else { return }
                    }
                    guard let n = dragging else { return }
                    // a new marker follows the finger; one already placed moves a third as far, for precision
                    let gain: CGFloat = order.last == n && dragStart == toPic(g.startLocation) ? 1 : 1.0 / 3
                    let v = toView(dragStart)
                    points[n] = toPic(CGPoint(x: v.x + g.translation.width * gain, y: v.y + g.translation.height * gain))
                }
                .onEnded { _ in dragging = nil })
        }
        .aspectRatio(W / H, contentMode: .fit)
    }

    /// 4x of the picture around `p`, with a cross on it.
    private func loupe(_ img: CGImage, at p: CGPoint) -> some View {
        let size: CGFloat = 120, zoom: CGFloat = 4 / UIScreen.main.scale * 2
        return ZStack {
            Image(decorative: img, scale: 1).resizable()
                .frame(width: CGFloat(img.width) * zoom, height: CGFloat(img.height) * zoom)
                .offset(x: (CGFloat(img.width) / 2 - p.x) * zoom, y: (CGFloat(img.height) / 2 - p.y) * zoom)
                .frame(width: size, height: size).clipped()
            Path { $0.move(to: CGPoint(x: size / 2, y: 0)); $0.addLine(to: CGPoint(x: size / 2, y: size))
                $0.move(to: CGPoint(x: 0, y: size / 2)); $0.addLine(to: CGPoint(x: size, y: size / 2)) }
                .stroke(.yellow, lineWidth: 1)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(.white, lineWidth: 2))
        .allowsHitTesting(false)
    }

    /// 现在要点哪个点，和已经点的准不准。
    private var prompt: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let n = current {
                HStack(alignment: .center, spacing: 12) {
                    Text("\(Self.names.firstIndex(of: n)! + 1)").font(Night.num(16)).foregroundStyle(Night.onAccent)
                        .frame(minWidth: 32, minHeight: 32).background(Night.accent, in: Circle())
                    Text(Self.heading(L10n.term(ManualCal.labels[n] ?? n))).font(.ui(size: 20, weight: .bold)).foregroundStyle(Night.text)
                }
                .accessibilityElement(children: .combine)
                Text("看不到这个点就「跳过」。至少 4 个点，6 个以上远端更准。按住已经放好的点可以慢慢挪，放大镜里黄十字对准白线交叉处。")
                    .font(.ui(size: 14)).foregroundStyle(Night.secondary)
            } else {
                Text("所有点都问完了，检查绿线是否压在白线上，然后点「完成」。").font(.ui(size: 17, weight: .bold)).foregroundStyle(Night.text)
            }
            if let c = fit {
                let off = ManualCal.suspect(c).flatMap { $0.1 < c.reprojectionErrorPx / 2 && c.reprojectionErrorPx > 3 ? $0.0 : nil }
                let sure = points.count > 4   // 只有 4 个点时误差总是 0，说明不了准不准
                Label {
                    Text(String(localized: "\(points.count) 个点，平均误差 \(String(format: "%.1f", c.reprojectionErrorPx)) 像素")
                         + (off.map { String(localized: "，「\(L10n.term(ManualCal.labels[$0] ?? $0))」可能点偏了") } ?? ""))
                } icon: {
                    Image(systemName: off != nil ? "exclamationmark.triangle.fill" : sure ? "checkmark.circle.fill" : "circle.dashed")
                }
                .font(.ui(size: 14, weight: .semibold)).foregroundStyle(off != nil ? Night.red : sure ? Night.green : Night.secondary)
            }
            if let e = error { Text(e).font(.ui(size: 14)).foregroundStyle(Night.red) }
        }
        .nightCard(padding: 16, radius: 20)
    }

    /// 英文的点名是小写的（别处夹在句子里用），单独做标题时首字母大写。
    private static func heading(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    private var buttons: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                small("跳过", off: current == nil) { if let n = current { skipped.insert(n) } }
                small("撤销", off: order.isEmpty && skipped.isEmpty) {
                    if let n = order.popLast() { points[n] = nil } else if let s = Self.names.last(where: skipped.contains) { skipped.remove(s) }
                }
                small("全部清掉", color: Night.red, off: points.isEmpty && skipped.isEmpty) { points = [:]; order = []; skipped = [] }
            }
            Button(saving ? "保存中…" : "完成") { Task { await save() } }
                .buttonStyle(NightPrimaryButtonStyle(height: 52))
                .opacity(points.count < 4 || saving ? 0.4 : 1).disabled(points.count < 4 || saving)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
        .background { Night.bg.ignoresSafeArea(edges: .bottom) }
    }

    private func small(_ title: LocalizedStringKey, color: Color = Night.text, off: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.ui(size: 15, weight: .semibold)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 48)
                .background(Night.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .opacity(off ? 0.4 : 1)
        }
        .buttonStyle(.plain).disabled(off)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let pts = Self.names.compactMap { n in points[n].map { (n, Point(Double($0.x), Double($0.y))) } }
        let dir = dir, stem = stem
        do {
            try await Task.detached(priority: .userInitiated) { try ManualCourt.save(dir: dir, stem: stem, points: pts) }.value
            saved = true
            onDone()
            dismiss()
        } catch {
            self.error = String(localized: "算不出球场：\(error.localizedDescription)")
        }
    }
}
