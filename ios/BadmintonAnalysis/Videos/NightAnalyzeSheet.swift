import PhotosUI
import SwiftUI

/// 夜场风格的「新分析」：从相册选录像（可以一次选几段，按顺序排队），选单打还是双打，开始。
/// 录像拷进 App、在这台手机上分析，不上传（和 AnalyzeSheet 做的事一样，只是换了样子）。
struct NightAnalyzeSheet: View {
    @EnvironmentObject var jobs: DeviceJobs
    @ObservedObject private var models = ModelStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [PhotosPickerItem] = []
    @State private var mode = UserDefaults.standard.string(forKey: "uploadMode") ?? "doubles"
    @State private var busy: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    picker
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
            .safeAreaInset(edge: .bottom) { start }
            .background(Night.bg.ignoresSafeArea())
            .navigationTitle("新分析")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Night.bg, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy != nil) }
            }
            .task { if !models.isReady { await models.check() } }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(busy != nil)
    }

    private var picker: some View {
        PhotosPicker(selection: $picked, maxSelectionCount: 20, selectionBehavior: .ordered, matching: .videos, preferredItemEncoding: .current) {
            VStack(spacing: 10) {
                Image(systemName: picked.isEmpty ? "video.badge.plus" : "checkmark.circle.fill")
                    .font(.system(size: 34)).foregroundStyle(Night.yellow)
                Text(picked.isEmpty ? "从相册选录像" : "选好了 \(picked.count) 段")
                    .font(.system(size: 19, weight: .bold)).foregroundStyle(Night.text)
                Text(picked.isEmpty ? "可以一次选几段，按选的顺序一段一段分析" : "点这里重选")
                    .font(.system(size: 14)).foregroundStyle(Night.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 168)
            .background(Night.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(picked.isEmpty ? Night.outline : Night.yellow, style: StrokeStyle(lineWidth: 1.5, dash: picked.isEmpty ? [6, 6] : []))
            }
        }
        .disabled(busy != nil)
    }

    private func modeCard(_ value: String, _ title: String, _ icon: String, _ sub: String) -> some View {
        let on = mode == value
        return Button { mode = value } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon).font(.system(size: 20)).foregroundStyle(on ? Night.yellow : Night.secondary)
                    Spacer()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 20)).foregroundStyle(on ? Night.yellow : Night.muted)
                }
                Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(Night.text)
                Text(sub).font(.system(size: 13)).foregroundStyle(Night.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Night.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(on ? Night.yellow : Color.clear, lineWidth: 2) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 14) {
            fact("clock", "10 分钟的 4K60 录像大约要 30 分钟", "手机会发热，这是正常的。")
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
                ProgressView(value: models.fraction).tint(Night.yellow)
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
        VStack(spacing: 8) {
            if let busy {
                HStack(spacing: 8) { ProgressView().tint(Night.secondary); Text(busy).font(.system(size: 14)).foregroundStyle(Night.secondary) }
            }
            Button(picked.count > 1 ? "开始分析这 \(picked.count) 段" : "开始分析") { Task { await begin() } }
                .buttonStyle(NightPrimaryButtonStyle())
                .disabled(picked.isEmpty || busy != nil)
                .opacity(picked.isEmpty || busy != nil ? 0.4 : 1)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .background(Night.bg)
    }

    private func begin() async {
        UserDefaults.standard.set(mode, forKey: "uploadMode")
        error = nil
        var clips: [PickedClip] = []
        for (i, item) in picked.enumerated() {
            busy = "从相册取原片 \(i + 1)/\(picked.count)…"
            do {
                guard let movie = try await item.loadTransferable(type: OriginalMovie.self) else { continue }
                clips.append(.init(url: movie.url, filename: movie.filename, title: ""))
            } catch {
                self.error = "第 \(i + 1) 段取不出来：\(error.localizedDescription)"
            }
        }
        busy = nil
        guard !clips.isEmpty else { return }
        dismiss()
        await jobs.add(clips, mode: mode)
    }
}
