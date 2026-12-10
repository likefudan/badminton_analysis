import SwiftUI

/// AI 报告: optional. Without an account the person can copy the prompt (system prompt + statistics summary)
/// and ask their own AI. Writing it inside the app is a beta feature: it needs an account the owner switched it on for (it costs model tokens). The report (review.md) and the follow-up
/// answers (review.qa.md) are kept in the recording's folder on this phone. To write one, the app sends
/// only the text summary of the statistics (review.request.json's `user`, which carries the player names)
/// and, for a follow-up, the question to `POST /app/review`; the server keeps neither (privacy policy).
struct ReviewTab: View {
    let video: Video
    let edit: Bool
    @EnvironmentObject var model: ResultModel
    @EnvironmentObject var app: AppState
    @EnvironmentObject var jobs: DeviceJobs
    // 不是 private：夜场风格的排版在 NightReviewTab.swift 里，用同一份状态和同一套请求
    @State var busy = false
    @State var error: String?
    @State var question = ""
    @State var showLogin = false
    @State var copied: String?
    @State var shared: String?

    var body: some View {
        Group {
            if Theme.isNight { night } else { classic }
        }
        .sheet(isPresented: $showLogin) { LoginSheet() }
        .task(id: app.isSignedIn) { if app.isSignedIn { await model.loadQuota() } else { model.ai = nil } }
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let r = model.report, !r.isEmpty {
                Label("AI 报告只根据程序算出的统计数字写，不看视频", systemImage: "sparkles")
                    .font(.caption).foregroundStyle(.secondary)
                SectionTitle("AI 报告")
                MarkdownView(text: NameSwap.apply(r, video))
            }
            if let a = model.answers, !a.isEmpty {
                SectionTitle("追问")
                MarkdownView(text: NameSwap.apply(a, video))
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if busy { HStack { ProgressView(); Text("正在请大模型写，大约需要一分钟…") }.font(.footnote) }
            else if !canMake {
                if model.report == nil { Text("这段录像没有可以写报告的统计摘要。").font(.subheadline).foregroundStyle(.secondary) }
            } else {
                if !app.isSignedIn {
                    signInNote
                } else if model.ai?.approved == false {
                    Text("在 App 里生成 AI 报告是测试功能，你的账号还没有开通，要管理员单独开。可以先用下面的「复制提示词」，拿去问你自己常用的 AI。")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else if model.ai?.available == false {
                    Text("服务器暂时出不了 AI 报告。").font(.subheadline).foregroundStyle(.secondary)
                } else if model.ai != nil {
                    controls
                }
                Divider()
                ownAI
            }
        }
        .card()
    }

    var canMake: Bool { video.has("review.request.json") }

    private var signInNote: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("在 App 里生成（测试功能）").font(.subheadline.weight(.semibold))
            Text("要登录（Apple 或 Google），并且要管理员给你的账号开通。生成时 App 只把这场比赛的统计摘要（文字）、你填的球员名字和你的提问发给服务器，录像和其他结果不出手机；服务器不保存摘要和报告，只记你这个月用了几次。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("登录") { showLogin = true }.buttonStyle(.soft)
        }
    }

    /// No account needed: the same prompt the server would use, for the person's own AI.
    private var ownAI: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("用你自己的 AI").font(.subheadline.weight(.semibold))
            Text("不用登录：把提示词（写点评的要求 + 这场比赛的统计摘要，只有文字）复制出来，粘贴到你常用的 AI 里，它会按同样的格式写点评，也可以接着追问。")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("复制提示词") {
                    Task {
                        guard let p = await prompt() else { copied = "这段录像没有可以写报告的统计摘要"; return }
                        UIPasteboard.general.string = p
                        copied = "已复制（\(p.count) 字），粘贴到你的 AI 里就行"
                    }
                }
                .buttonStyle(.soft)
                if let shared { ShareLink("分享…", item: shared).buttonStyle(.soft) }
            }
            if let copied { Text(copied).font(.footnote).foregroundStyle(.secondary) }
        }
        .task(id: video.result("review.request.json")?.size) { shared = await prompt() }
    }

    /// The coach report's prompt: every player's short report draft and how to reword it (CoachPrompt).
    /// Recordings without movement results fall back to the old one (system prompt and statistics summary).
    func prompt() async -> String? {
        await jobs.refinishIfNeeded(video.id)
        if let p = CoachPrompt.text({ jobs.resultURL(video.id, $0) }) { return p }
        guard let u = jobs.resultURL(video.id, "review.request.json"), let d = try? Data(contentsOf: u), let r = JSONValue.parse(d),
              let user = r["user"].string, !user.isEmpty else { return nil }
        return [r["system"].string ?? "", user].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    @ViewBuilder
    private var controls: some View {
        if model.report == nil {
            Text("这段录像还没有 AI 报告。它只根据统计数字写，不看视频。").font(.subheadline).foregroundStyle(.secondary)
        }
        if let q = model.ai?.quota {
            Text("这个月你还能生成 \(max(0, q.reports.limit - q.reports.used)) 次报告、追问 \(max(0, q.asks.limit - q.asks.used)) 次。")
                .font(.footnote).foregroundStyle(.secondary)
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
                    Task { await run(question: q) }
                }
                .buttonStyle(.soft)
            }
            Button(model.report != nil ? "重新生成报告" : "生成 AI 报告") { Task { await run(question: nil) } }
                .buttonStyle(.soft)
        }
    }

    private struct Answer: Decodable {
        var text: String
        var note: String?
        var quota: AIInfo.Quota?
    }

    func run(question: String?) async {
        busy = true
        error = nil
        defer { busy = false }
        await jobs.refinishIfNeeded(video.id)   // names and rally winners set since: into the summary first
        guard let u = jobs.resultURL(video.id, "review.request.json"), let d = try? Data(contentsOf: u),
              let summary = JSONValue.parse(d)?["user"].string, !summary.isEmpty else {
            error = "这段录像没有可以写报告的统计摘要"
            return
        }
        var body: [String: Any] = ["summary": summary]
        if let question { body["question"] = question }
        do {
            var r = APIClient.shared.request("/app/review", method: "POST", json: body)
            r.timeoutInterval = 600
            let answer = try JSONDecoder().decode(Answer.self, from: try await APIClient.shared.send(r))
            if let question {
                let earlier = model.answers ?? ""
                let oneLine = question.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                let text = answer.text.replacingOccurrences(of: #"(?m)^## "#, with: "### ", options: .regularExpression)
                jobs.writeResult(video.id, "review.qa.md", text: "\(earlier)## 问：\(oneLine)\n\n\(text)\n\n")
            } else {
                jobs.writeResult(video.id, "review.md", text: answer.text + (answer.note.map { "\n\n> \($0)\n" } ?? "\n"))
                jobs.writeResult(video.id, "review.qa.md", text: nil)   // the answers followed the old report
            }
            if var info = model.ai { info.quota = answer.quota; model.ai = info }
        } catch {
            self.error = "AI 报告没有成功：" + error.localizedDescription
        }
        // read the files again
        model.report = text("review.md")
        model.answers = text("review.qa.md")
    }

    private func text(_ name: String) -> String? {
        jobs.resultURL(video.id, name).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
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
