import AVKit
import PhotosUI
import SwiftUI

/// 「新分析」：从相册选录像（可以一次选几段，按顺序排队），选单打还是双打，开始。
/// 选好后每段先拷进 App，显示预览、时长、分辨率、帧率，可以当场起名字；
/// 这台手机测过速或者已经分析过至少 2000 帧时，还显示大约要多久（Pace）。
/// 录像在这台手机上分析，不上传。
struct NightAnalyzeSheet: View {
    @EnvironmentObject var jobs: DeviceJobs
    @ObservedObject private var models = ModelStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [PhotosPickerItem] = []
    @State private var clips: [Pending] = []
    @State private var playing: UUID?
    @State private var mode = UserDefaults.standard.string(forKey: "uploadMode") ?? "doubles"
    @State private var error: String?
    @FocusState private var naming: UUID?

    /// 一段选好的录像：先从相册拷出来（loading），再读出时长、分辨率、帧率和一张封面。
    struct Pending: Identifiable {
        let id = UUID()
        var key: String               // 相册里的哪一段（重选时认出没变的）
        var url: URL?
        var filename = ""
        var title = ""
        var meta: [String: Double] = [:]
        var cover: UIImage?
        var error: String?
        var loading: Bool { url == nil && error == nil }
        var frames: Double? {
            guard let d = meta["duration"], let f = meta["fps"], d > 0, f > 0 else { return nil }
            return (d * f).rounded()
        }
    }

    private var loading: Bool { clips.contains(where: \.loading) }
    private var ready: [Pending] { clips.filter { $0.url != nil } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if clips.isEmpty { picker } else { clipList }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("打的是").font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.secondary)
                        HStack(spacing: 12) {
                            modeCard("doubles", "双打", "person.2.fill", "每边两个人")
                            modeCard("singles", "单打", "person.fill", "每边一个人")
                        }
                    }
                    facts
                    if !models.isReady { modelCard }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 14)).foregroundStyle(Night.red)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { start }
            .background(Night.bg.ignoresSafeArea())
            .navigationTitle("新分析")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { discardAll(); dismiss() } }
                ToolbarItem(placement: .keyboard) { HStack { Spacer(); Button("完成") { naming = nil } } }
            }
            .task { if !models.isReady { await models.check() } }
            .task { await demoPick() }
            .onChange(of: picked) { _, items in Task { await load(items) } }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: 选录像

    private var picker: some View {
        PhotosPicker(selection: $picked, maxSelectionCount: 20, selectionBehavior: .ordered, matching: .videos, preferredItemEncoding: .current) {
            VStack(spacing: 10) {
                Image(systemName: "video.badge.plus").font(.system(size: 34)).foregroundStyle(Night.tint)
                Text("从相册选录像").font(.system(size: 19, weight: .bold)).foregroundStyle(Night.text)
                Text("可以一次选几段，按选的顺序一段一段分析").font(.system(size: 14)).foregroundStyle(Night.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 168)
            .background(Night.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Night.outline, style: StrokeStyle(lineWidth: 1.5, dash: [6, 6]))
            }
        }
    }

    private var clipList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(clips.count > 1 ? "\(clips.count) 段录像，按这个顺序分析" : "录像")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.secondary)
                Spacer()
                PhotosPicker(selection: $picked, maxSelectionCount: 20, selectionBehavior: .ordered, matching: .videos, preferredItemEncoding: .current) {
                    Text("重选").font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.tint)
                }
                .disabled(loading)
            }
            ForEach($clips) { $clip in clipCard($clip) }
        }
    }

    private func clipCard(_ clip: Binding<Pending>) -> some View {
        let c = clip.wrappedValue
        return VStack(alignment: .leading, spacing: 12) {
            preview(c)
            if c.url != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("名字").font(.system(size: 12, weight: .semibold)).foregroundStyle(Night.dim)
                    TextField("", text: clip.title, prompt: Text(namePrompt(c)).foregroundStyle(Night.faint))
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(Night.text)
                        .submitLabel(.done)
                        .focused($naming, equals: c.id)
                        .padding(.horizontal, 12).frame(height: 44)
                        .background(Night.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(naming == c.id ? Night.tint.opacity(0.6) : Color.clear, lineWidth: 1)
                        }
                        .accessibilityLabel("给这段录像起名字")
                }
                facts(c)
            } else if let e = c.error {
                Label(e, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(Night.red)
            }
        }
        .nightCard(padding: 12, radius: 22)
    }

    /// 封面 + 播放：同一时间只播一段。
    @ViewBuilder
    private func preview(_ c: Pending) -> some View {
        let ratio = c.meta["width"].flatMap { w in c.meta["height"].map { h in h > 0 ? w / h : 16 / 9 } } ?? 16 / 9
        ZStack {
            if playing == c.id, let url = c.url {
                InlinePlayer(url: url)
            } else {
                if let img = c.cover {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Night.surface2
                }
                if c.loading {
                    VStack(spacing: 8) {
                        ProgressView().tint(Night.secondary)
                        Text("从相册取原片…").font(.system(size: 13)).foregroundStyle(Night.secondary)
                    }
                } else if c.url != nil {
                    Button { naming = nil; playing = c.id } label: {
                        Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(Night.text)
                            .frame(width: 52, height: 52).nightGlass(in: Circle())
                    }
                    .accessibilityLabel("播放预览")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(min(max(ratio, 0.5), 2.4), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button { remove(c.id) } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Night.text)
                    .frame(width: 30, height: 30).nightGlass(in: Circle())
            }
            .padding(8)
            .accessibilityLabel("不分析这段")
        }
        .overlay(alignment: .bottomLeading) {
            if let d = c.meta["duration"], playing != c.id {
                Text(Fmt.clock(d)).font(Night.num(13)).foregroundStyle(Night.text)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(8)
            }
        }
    }

    private func namePrompt(_ c: Pending) -> String {
        if let ms = c.meta["lastModified"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.setLocalizedDateFormatFromTemplate("MMMd E HH:mm")
            return f.string(from: Date(timeIntervalSince1970: ms / 1000))
        }
        return (c.filename as NSString).deletingPathExtension
    }

    /// 时长、分辨率、帧率、大约要多久。
    private func facts(_ c: Pending) -> some View {
        let est = c.frames.flatMap { Pace.estimate(frames: $0, height: c.meta["height"]) }
        return HStack(spacing: 0) {
            fact(c.meta["duration"].map { Fmt.clock($0) } ?? "—", "时长")
            divider
            fact(resolution(c), "分辨率")
            divider
            fact(c.meta["fps"].map { "\(Int($0.rounded()))" } ?? "—", "帧/秒")
            if let est {
                divider
                fact("约 " + short(est.seconds), est.source == .benchmark ? "预计（按测速）" : "预计处理", strong: true)
            }
        }
        .padding(.vertical, 2)
    }

    private var divider: some View { Rectangle().fill(Night.line).frame(width: 1, height: 28) }

    private func fact(_ value: String, _ label: String, strong: Bool = false) -> some View {
        VStack(spacing: 2) {
            Text(value).font(Night.num(16)).foregroundStyle(strong ? Night.tint : Night.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.system(size: 11)).foregroundStyle(Night.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func resolution(_ c: Pending) -> String {
        guard let w = c.meta["width"], let h = c.meta["height"] else { return "—" }
        let short = min(w, h)
        if short >= 2100 { return "4K" }
        if short >= 1400 { return "\(Int(short))p" }
        return "\(Int(short))p"
    }

    /// 约 25 分钟 / 约 1 小时 10 分
    private func short(_ s: Double) -> String {
        let m = max(1, Int((s / 60).rounded()))
        if m < 60 { return "\(m) 分钟" }
        return m % 60 == 0 ? "\(m / 60) 小时" : "\(m / 60) 小时 \(m % 60) 分"
    }

    private func modeCard(_ value: String, _ title: String, _ icon: String, _ sub: String) -> some View {
        let on = mode == value
        return Button { mode = value } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon).font(.system(size: 20)).foregroundStyle(on ? Night.tint : Night.secondary)
                    Spacer()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 20)).foregroundStyle(on ? Night.tint : Night.muted)
                }
                Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(Night.text)
                Text(sub).font(.system(size: 13)).foregroundStyle(Night.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Night.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(on ? Night.tint : Color.clear, lineWidth: 2) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 14) {
            if Pace.analysedFrames < Pace.minFrames && Pace.benchFps == nil {
                fact("clock", "10 分钟的 4K60 录像大约要 30 分钟",
                     "手机会发热，这是正常的。这台手机分析满 2000 帧（或者在「我 › 开发者 › 测速」里测过）以后，选好录像就能看到每段大约要多久。")
            } else {
                fact("clock", "预计时间按这台手机以前的速度估", "手机发热会变慢，实际可能更久一些。")
            }
            fact("lock.iphone", "可以锁屏或切到别的 App", "锁屏上能看到进度。被系统停下的话，回到 App 或者充电时会从停下的地方接着分析。")
            fact("iphone", "录像和结果只留在这台 iPhone 里", "不用登录，也不上传。")
        }
        .nightCard(padding: 16, radius: 20)
    }

    private func fact(_ icon: String, _ title: String, _ sub: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Night.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.text)
                Text(sub).font(.system(size: 13)).foregroundStyle(Night.secondary)
            }
        }
    }

    /// App 里不带分析模型：第一次分析时下载（ModelStore），不用登录。
    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("第一次要先下载分析模型").font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.text)
            switch models.phase {
            case .downloading, .installing:
                ProgressView(value: models.fraction).tint(Night.tint)
                Text(models.phase == .installing ? "在手机上准备模型…" : "已下载 \(models.received / 1_048_576)/\(models.total / 1_048_576) MB")
                    .font(.system(size: 13)).foregroundStyle(Night.secondary)
            case .failed(let message):
                Text(message).font(.system(size: 13)).foregroundStyle(Night.red)
            default:
                EmptyView()
            }
            Text("\(models.pendingBytes.map { $0 > 0 ? "约 \(max(1, $0 / 1_048_576)) MB" : "约 200 MB" } ?? "约 200 MB")，建议连 Wi‑Fi。点「开始分析」后自动下载，下完就开始；断了会接着下，以后不用再下。")
                .font(.system(size: 13)).foregroundStyle(Night.secondary)
        }
        .nightCard(padding: 16, radius: 20)
    }

    private var start: some View {
        let n = ready.count
        let ests = ready.compactMap { c in c.frames.flatMap { Pace.estimate(frames: $0, height: c.meta["height"]) } }
        return VStack(spacing: 8) {
            if loading {
                HStack(spacing: 8) { ProgressView().tint(Night.secondary); Text("从相册取原片…").font(.system(size: 14)).foregroundStyle(Night.secondary) }
            } else if n > 1, ests.count == n {
                Text("\(n) 段一共约 \(short(ests.map(\.seconds).reduce(0, +)))").font(.system(size: 14)).foregroundStyle(Night.secondary)
            }
            Button(n > 1 ? "开始分析这 \(n) 段" : "开始分析") { begin() }
                .buttonStyle(NightPrimaryButtonStyle())
                .disabled(n == 0 || loading)
                .opacity(n == 0 || loading ? 0.4 : 1)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .background(Night.bg)
    }

    // MARK: 拷原片、读信息

    /// 选了（或重选了）：没变的留着，新的从相册拷出来，去掉的删掉拷贝。
    private func load(_ items: [PhotosPickerItem]) async {
        error = nil
        playing = nil
        let keys = items.enumerated().map { i, item in item.itemIdentifier ?? "h\(item.hashValue)" }
        var next: [Pending] = []
        for k in keys { next.append(clips.first { $0.key == k } ?? Pending(key: k)) }
        for old in clips where !keys.contains(old.key) { discard(old) }
        clips = next
        for (item, k) in zip(items, keys) {
            guard let i = clips.firstIndex(where: { $0.key == k }), clips[i].loading else { continue }
            do {
                guard let movie = try await item.loadTransferable(type: OriginalMovie.self) else { throw CocoaError(.fileReadUnknown) }
                await fill(k, url: movie.url, filename: movie.filename)
            } catch {
                if let i = clips.firstIndex(where: { $0.key == k }) { clips[i].error = "取不出来：\(error.localizedDescription)" }
            }
        }
    }

    private func fill(_ key: String, url: URL, filename: String) async {
        let meta = await Clips.probe(url)
        let cover = await Self.cover(url, at: (meta["duration"] ?? 0) * 0.1)
        guard let i = clips.firstIndex(where: { $0.key == key }) else { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()); return }
        clips[i].url = url
        clips[i].filename = filename
        clips[i].meta = meta
        clips[i].cover = cover
    }

    private static func cover(_ url: URL, at seconds: Double) async -> UIImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 960, height: 960)
        guard let img = try? await g.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image else { return nil }
        return UIImage(cgImage: img)
    }

    private func remove(_ id: UUID) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        if playing == id { playing = nil }
        let c = clips.remove(at: i)
        discard(c)
        if let j = picked.indices.first(where: { j in (picked[j].itemIdentifier ?? "h\(picked[j].hashValue)") == c.key }) {
            // 不触发 load：clips 已经改好了
            var p = picked
            p.remove(at: j)
            picked = p
        }
    }

    /// OriginalMovie 把每段拷在自己的临时文件夹里。
    private func discard(_ c: Pending) {
        guard let url = c.url, DemoData.dir == nil || url.path.hasPrefix(FileManager.default.temporaryDirectory.path) else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func discardAll() { clips.forEach(discard) }

    private func begin() {
        UserDefaults.standard.set(mode, forKey: "uploadMode")
        let list = ready.map { PickedClip(url: $0.url!, filename: $0.filename, title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard !list.isEmpty else { return }
        clips = []   // 拷贝交给 DeviceJobs，关掉时不删
        dismiss()
        Task { await jobs.add(list, mode: mode) }
    }

    /// 截图用（Debug）：`-demoPick /a.mov,/b.mov` 当作已经从相册选了这几段（直接读，不拷）。
    private func demoPick() async {
        guard let list = DemoData.arg("-demoPick"), clips.isEmpty else { return }
        let urls = list.split(separator: ",").map { URL(fileURLWithPath: String($0)) }
        clips = urls.map { Pending(key: $0.path) }
        for u in urls { await fill(u.path, url: u, filename: u.lastPathComponent) }
        if let name = DemoData.arg("-demoName"), !clips.isEmpty { clips[0].title = name }
    }
}

/// 卡片里的小播放器：点了才建，静音自动播。
private struct InlinePlayer: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear {
                let p = AVPlayer(url: url)
                p.isMuted = true
                p.play()
                player = p
            }
            .onDisappear { player?.pause(); player = nil }
    }
}
