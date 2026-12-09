import PhotosUI
import SwiftUI

/// 「在手机上重新分析」 a recording analysed on a phone: singles / doubles and the analysis region
/// (只看这里 / 抹掉这里, the website's region editor) change what each frame looks at, so the
/// recording is picked again from the photo library and analysed from the start. The old results stay
/// on the website until the new ones go up; player names and rally winners set there stay.
struct RedoSheet: View {
    let video: Video
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.dismiss) private var dismiss
    @State private var mode = "doubles"
    @State private var keep: [[CGPoint]] = []      // normalised 0..1
    @State private var drop: [[CGPoint]] = []
    @State private var drawing: [CGPoint] = []
    @State private var drawingKeep = true
    @State private var picture: UIImage?
    @State private var picked: PhotosPickerItem?
    @State private var busy: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("打法") {
                    Picker("打法", selection: $mode) {
                        Text("双打").tag("doubles")
                        Text("单打").tag("singles")
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    regionEditor
                } header: {
                    Text("分析区域（可以不画）")
                } footer: {
                    Text("「只看这里」：脚不在圈里的人、圈外的球都不算；「抹掉这里」：把旁边场地、观众这些地方去掉。在图上一点一点点出多边形，再点「封口」。")
                }
                Section {
                    PhotosPicker(selection: $picked, matching: .videos, preferredItemEncoding: .current) {
                        Label(picked == nil ? "从相册选这段录像（\(video.filename)）" : "已选，点这里重选", systemImage: "video")
                    }
                } footer: {
                    Text("要选同一段录像。重新分析从头开始，和第一次一样要一段时间；分析完新结果会替换网站上的旧结果，AI 报告会重写，球员名字和手动标的回合胜负留着。")
                }
                if let busy { Section { HStack { ProgressView(); Text(busy) } } }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("在手机上重新分析")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始") { Task { await start() } }.disabled(picked == nil || busy != nil)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        mode = video.isDoubles ? "doubles" : "singles"
        func polys(_ key: String) -> [[CGPoint]] {
            (video.options?["region"][key].array ?? []).map { p in
                p.array.compactMap { q -> CGPoint? in
                    let a = q.array
                    guard a.count == 2, let x = a[0].double, let y = a[1].double else { return nil }
                    return CGPoint(x: x, y: y)
                }
            }
        }
        keep = polys("keep")
        drop = polys("drop")
        if let name = ["frame.jpg", "cover.jpg"].first(where: video.has),
           let d = try? await APIClient.shared.data("/videos/\(video.id)/results/\(name)") {
            picture = UIImage(data: d)
        }
    }

    @ViewBuilder private var regionEditor: some View {
        if let img = picture {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack {
                    Image(uiImage: img).resizable()
                    Canvas { ctx, _ in
                        func path(_ p: [CGPoint], close: Bool) -> Path {
                            var path = Path()
                            for (i, q) in p.enumerated() {
                                let v = CGPoint(x: q.x * w, y: q.y * h)
                                if i == 0 { path.move(to: v) } else { path.addLine(to: v) }
                            }
                            if close { path.closeSubpath() }
                            return path
                        }
                        for p in keep { ctx.fill(path(p, close: true), with: .color(.green.opacity(0.25))); ctx.stroke(path(p, close: true), with: .color(.green), lineWidth: 2) }
                        for p in drop { ctx.fill(path(p, close: true), with: .color(.red.opacity(0.3))); ctx.stroke(path(p, close: true), with: .color(.red), lineWidth: 2) }
                        let c: Color = drawingKeep ? .green : .red
                        ctx.stroke(path(drawing, close: false), with: .color(c), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                        for q in drawing { ctx.fill(Path(ellipseIn: CGRect(x: q.x * w - 4, y: q.y * h - 4, width: 8, height: 8)), with: .color(c)) }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { at in drawing.append(CGPoint(x: min(max(at.x / w, 0), 1), y: min(max(at.y / h, 0), 1))) }
            }
            .aspectRatio(img.size.width / max(img.size.height, 1), contentMode: .fit)
            Picker("画的是", selection: $drawingKeep) {
                Text("只看这里").tag(true)
                Text("抹掉这里").tag(false)
            }
            .pickerStyle(.segmented)
            HStack {
                Button("封口") {
                    if drawingKeep { keep.append(drawing) } else { drop.append(drawing) }
                    drawing = []
                }
                .disabled(drawing.count < 3)
                Button("撤销") {
                    if !drawing.isEmpty { drawing.removeLast() } else if drawingKeep, !keep.isEmpty { keep.removeLast() } else if !drop.isEmpty { drop.removeLast() }
                }
                Spacer()
                Button("全部清掉", role: .destructive) { keep = []; drop = []; drawing = [] }
            }
            .buttonStyle(.bordered)
        } else {
            Text("没有可以画区域的画面").foregroundStyle(.secondary)
        }
    }

    private func start() async {
        guard let item = picked else { return }
        error = nil
        busy = "从相册取原片…"
        defer { busy = nil }
        do {
            guard let movie = try await item.loadTransferable(type: OriginalMovie.self) else { error = "取不出这段录像"; return }
            // the same recording? its length should match what the website knows
            let meta = await UploadManager.probe(movie.url)
            if let want = video.meta?["duration"].double, let got = meta["duration"], want > 0, abs(want - got) > 1.0 {
                try? FileManager.default.removeItem(at: movie.url)
                error = String(format: "选的录像长 %.0f 秒，这段是 %.0f 秒：好像不是同一段", got, want)
                return
            }
            var region: [String: Any]? = nil
            let r = (keep: keep.filter { $0.count >= 3 }, drop: drop.filter { $0.count >= 3 })
            if !r.keep.isEmpty || !r.drop.isEmpty {
                let enc = { (ps: [[CGPoint]]) in ps.map { $0.map { [Double($0.x), Double($0.y)] } } }
                region = ["keep": enc(r.keep), "drop": enc(r.drop)]
            }
            dismiss()
            await jobs.redo(.init(url: movie.url, filename: movie.filename, title: video.displayTitle), video: video, mode: mode, region: region)
        } catch {
            self.error = "取不出这段录像：\(error.localizedDescription)"
        }
    }
}
