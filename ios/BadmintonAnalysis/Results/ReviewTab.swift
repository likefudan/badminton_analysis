import SwiftUI

/// AI 报告: review.md and follow-up answers (review.qa.md). The owner and 「能用 Mac 分析」 members
/// can generate a report and ask follow-up questions; the model runs on the website backend.
struct ReviewTab: View {
    let video: Video
    let edit: Bool
    @EnvironmentObject var model: ResultModel
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @State private var busy = false
    @State private var error: String?
    @State private var question = ""
    @State private var modelId = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let r = model.report, !r.isEmpty {
                Label("AI 报告只根据程序算出的统计数字写，不看视频", systemImage: "sparkles")
                    .font(.caption).foregroundStyle(.secondary)
                SectionTitle("AI 报告")
                MarkdownView(text: NameSwap.apply(r, video))
                if let u = lastReport { Text(usageLine(u)).font(.caption).foregroundStyle(.secondary) }
            }
            if let a = model.answers, !a.isEmpty {
                SectionTitle("追问")
                MarkdownView(text: NameSwap.apply(a, video))
            }
            let usage = video.ai ?? []
            if usage.count > 1 {
                let total = usage.reduce(0) { $0 + ($1.costUsd ?? 0) }
                Text("这段录像一共调用模型 \(usage.count) 次，合计\(Fmt.cost(total))" + (usage.contains { $0.costUsd == nil } ? "（不含没有单价的）" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            else if busy { HStack { ProgressView(); Text("正在请大模型写，大约需要一分钟…") }.font(.footnote) }
            else if model.report == nil {
                Text(model.ai?.available == false ? "网站还没有配置模型的 API key，暂时出不了 AI 报告。"
                     : edit && canMake ? "这段录像还没有 AI 报告。它只根据统计数字写，不看视频。" : "这段录像还没有 AI 报告。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if edit && canMake && !busy && model.ai?.available != false { controls }
        }
        .card()
    }

    /// The Mac leaves review.request.json when a report can be written.
    private var canMake: Bool { video.has("review.request.json") }
    private var lastReport: AIUsage? { (video.ai ?? []).last { $0.kind == "report" } }

    private func usageLine(_ u: AIUsage) -> String {
        let label = model.ai?.models?.first { $0.id == u.model }?.label ?? u.model ?? ""
        return "\(label) · 输入 \(Fmt.tokens(u.inputTokens ?? 0)) + 输出 \(Fmt.tokens(u.outputTokens ?? 0)) token · \(Fmt.cost(u.costUsd))"
    }

    @ViewBuilder
    private var controls: some View {
        if let q = model.ai?.quota, app.me?.isOwner != true {
            Text("这个月你还能生成 \(max(0, q.reports.limit - q.reports.used)) 次报告、追问 \(max(0, q.asks.limit - q.asks.used)) 次。")
                .font(.footnote).foregroundStyle(.secondary)
        } else if let models = model.ai?.models, models.count > 1 {
            Picker("用哪个模型", selection: $modelId) {
                Text("默认").tag("")
                ForEach(models, id: \.id) { Text($0.label).tag($0.id) }
            }
        }
        if model.report != nil {
            TextField("追问，例如：我下次最该先练哪一项？", text: $question, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
        }
        HStack {
            if model.report != nil {
                Button("追问") {
                    let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !q.isEmpty else { return }
                    question = ""
                    Task { await run("/review/ask", ["question": q]) }
                }
                .buttonStyle(.soft)
            }
            Button(model.report != nil ? "重新生成报告" : "生成 AI 报告") { Task { await run("/review", [:]) } }
                .buttonStyle(.soft)
        }
    }

    private func run(_ path: String, _ body: [String: Any]) async {
        busy = true
        error = nil
        var b = body
        if !modelId.isEmpty { b["model"] = modelId }
        do {
            try await APIClient.shared.data("/videos/\(video.id)\(path)", method: "POST", json: b)
        } catch {
            self.error = "AI 报告没有成功：" + error.localizedDescription
        }
        busy = false
        if app.me?.isOwner != true { model.ai = try? await APIClient.shared.get(AIInfo.self, "/ai") }
        await store.refresh()
        if let v = store.video(video.id) { await model.loadReview(v, force: true) }
    }
}

/// Headings, lists, quotes, bold and inline code; like the website's renderMarkdown.
struct MarkdownView: View {
    let text: String

    enum Block: Hashable {
        case heading(String, Int)
        case item(String, String)   // marker, text
        case quote(String)
        case paragraph(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                switch b {
                case .heading(let t, let level):
                    Text(inline(t)).font(level <= 2 ? .headline : .subheadline.bold()).padding(.top, 4)
                case .item(let marker, let t):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker).foregroundStyle(.secondary)
                        Text(inline(t))
                    }
                case .quote(let t):
                    Text(inline(t)).foregroundStyle(.secondary).padding(.leading, 10)
                        .overlay(alignment: .leading) { Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3) }
                case .paragraph(let t):
                    Text(inline(t))
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    private var blocks: [Block] {
        var out: [Block] = []
        var para: String?
        func flush() { if let p = para { out.append(.paragraph(p)) }; para = nil }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if let m = line.firstMatch(of: #/^(#{1,4})\s+(.*)$/#) {
                flush(); out.append(.heading(String(m.2), m.1.count))
            } else if let m = line.firstMatch(of: #/^(?:[-*]|(\d+)[.、)])\s+(.*)$/#) {
                flush(); out.append(.item(m.1.map { "\($0)." } ?? "•", String(m.2)))
            } else if let m = line.firstMatch(of: #/^>\s?(.*)$/#) {
                flush(); out.append(.quote(String(m.1)))
            } else if raw.first?.isWhitespace == true, case .item(let mk, let t)? = out.last, para == nil {
                out[out.count - 1] = .item(mk, t + " " + line)   // continuation of a list item
            } else {
                para = para.map { $0 + "\n" + line } ?? line
            }
        }
        flush()
        return out
    }
}
