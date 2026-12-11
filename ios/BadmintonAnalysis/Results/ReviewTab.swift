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
    // 不是 private：排版在 NightReviewTab.swift 里，用同一份状态和同一套请求
    /// 请求在 ReviewRunner 里跑，不跟着这个页面走：等的时候切到别的标签再回来，还看得到「正在写」和结果。
    @ObservedObject var runner = ReviewRunner.shared
    @State var question = ""
    @State var showLogin = false
    @State var copied: String?
    @State var shared: String?
    /// 超级管理员选的模型（id）；空着就是用网站设置里的默认模型。别的账号拿不到模型列表，这个值不起作用。
    @AppStorage("reviewModel") var pickedModel = ""
    /// 同意过把统计摘要经服务器转给第三方 AI（App Store 审核规则 5.1.2(i)：发给第三方 AI 之前要说清楚并取得明确同意）。
    /// 记在这台手机上；退出登录或删除账号时清掉（AppState.signedOut），换个账号要重新同意。
    @AppStorage(AIConsent.key) var aiConsent = false
    @State var showConsent = DemoData.arg("-demoSheet") == "consent"
    /// 等同意的那个请求：外层 nil 是没有，里层 nil 是写报告，有字是追问。
    @State var pendingRun: String?? = nil

    /// 选的模型还在服务器发来的列表里才交上去；不在（换了列表、换了账号）就不交，服务器用默认的。
    var chosenModel: AIInfo.Model? { model.ai?.models?.first { $0.id == pickedModel } }

    var body: some View {
        night
        .sheet(isPresented: $showLogin) { LoginSheet() }
        .alert("把统计摘要发给第三方 AI？", isPresented: $showConsent) {
            Button("同意并发送") {
                aiConsent = true
                if let q = pendingRun { runner.start(video.id, question: q, model: chosenModel?.id) }
                pendingRun = nil
            }
            Button("不发送", role: .cancel) { pendingRun = nil }
        } message: {
            Text(AIConsent.text)
        }
        .task(id: app.isSignedIn) { if app.isSignedIn { await model.loadQuota() } else { model.ai = nil } }
        // 刚打开这一页、和每写完一次：从文件里重新读报告和追问（写的时候这一页可能不在）
        .task(id: runner.finished) {
            model.report = text("review.md")
            model.answers = text("review.qa.md")
        }
        .onChange(of: runner.finished) { if app.isSignedIn { Task { await model.loadQuota() } } }   // 这个月还剩几次
    }

    /// 这段录像正在写的那个请求（报告或追问）。
    var running: ReviewRunner.Run? { runner.running[video.id] }
    var busy: Bool { running != nil }
    var error: String? { runner.errors[video.id] }

    var canMake: Bool { video.has("review.request.json") }

    /// The coach report's prompt: every player's short report draft and how to reword it (CoachPrompt).
    /// Recordings without movement results fall back to the old one (system prompt and statistics summary).
    func prompt() async -> String? {
        await jobs.refinishIfNeeded(video.id)
        if let p = CoachPrompt.text({ jobs.resultURL(video.id, $0) }) { return p }
        guard let u = jobs.resultURL(video.id, "review.request.json"), let d = try? Data(contentsOf: u), let r = JSONValue.parse(d),
              let user = r["user"].string, !user.isEmpty else { return nil }
        return [r["system"].string ?? "", user].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func run(question: String?) {
        guard aiConsent else {   // 第一次：先说清楚发什么、发给谁，同意了才发
            pendingRun = .some(question)
            showConsent = true
            return
        }
        runner.start(video.id, question: question, model: chosenModel?.id)
    }

    private func text(_ name: String) -> String? {
        jobs.resultURL(video.id, name).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}

/// 在 App 里生成 AI 报告前的说明和同意：发什么、发给谁。和隐私政策（cloud/public/privacy.html）、ios/APPSTORE.md 要一致；
/// 服务器换了模型提供方（cloud/src/index.ts 的 PROVIDERS）这里也要改。
enum AIConsent {
    static let key = "aiShareConsent"
    /// AI 模型由谁提供（服务器可能用其中任何一家）。
    static var providers: String { String(localized: "Microsoft Azure 或 Anthropic") }
    static var text: String { String(localized: "生成 AI 报告和回答追问时，App 把这场比赛的统计摘要和报告草稿（文字，里面有录像的标题）、你填的球员名字和你的提问发给我们的服务器，服务器再转给第三方 AI 模型服务（\(providers)）来写。录像不会发送；我们的服务器不保存这些内容，只记用量。") }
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
