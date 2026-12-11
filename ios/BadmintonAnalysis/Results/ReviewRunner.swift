import Foundation

/// 写 AI 报告和追问的请求。不放在页面里：请求要一分钟左右，等的时候切到别的标签或者退出这段录像，
/// 「AI 教练」页面就没了，页面里的状态（正在写、出错了）跟着丢，回来像是没点过一样。
/// 放在这里，请求一直跑完，结果写进录像的文件夹；页面回来时照这里的状态显示。
/// App 被切到后台太久、被系统停下的话，请求还是会断，回来看到的是出错的提示。
@MainActor
final class ReviewRunner: ObservableObject {
    static let shared = ReviewRunner()

    struct Run: Equatable { var question: String? }   // 没有 question 就是写报告

    /// 哪段录像正在写（一段录像同时只有一个请求）。
    @Published private(set) var running: [String: Run] = [:]
    /// 上一次没成功的原因；再点一次时清掉。
    @Published private(set) var errors: [String: String] = [:]
    /// 每做完一个请求（成功或失败）加一：页面看到它变了就重新读文件和这个月的次数。
    @Published private(set) var finished = 0

    private struct Answer: Decodable {
        var text: String
        var note: String?
    }

    func start(_ id: String, question: String?, model: String?) {
        guard running[id] == nil else { return }
        running[id] = Run(question: question)
        errors[id] = nil
        Task {
            if let e = await send(id, question: question, model: model) { errors[id] = e }
            running[id] = nil
            finished += 1
        }
    }

    /// 出错时返回给人看的原因。
    private func send(_ id: String, question: String?, model: String?) async -> String? {
        let jobs = DeviceJobs.shared
        await jobs.refinishIfNeeded(id)   // names and rally winners set since: into the summary first
        func text(_ name: String) -> String? { jobs.resultURL(id, name).flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
        guard let u = jobs.resultURL(id, "review.request.json"), let d = try? Data(contentsOf: u),
              let summary = JSONValue.parse(d)?["user"].string, !summary.isEmpty else {
            return String(localized: "这段录像没有可以写报告的统计摘要")
        }
        var body: [String: Any] = ["summary": summary]
        // the language the report and answers are written in (the server tells the model); zh-Hans when left out
        if L10n.lang != "zh-Hans" { body["lang"] = L10n.lang }
        if let question { body["question"] = question }
        // the short report for each player: the server has the model reword these drafts and checks its numbers
        else if let coach = CoachPrompt.players({ jobs.resultURL(id, $0) }) { body["coach"] = coach }
        if let model { body["model"] = model }
        do {
            var r = APIClient.shared.request("/app/review", method: "POST", json: body)
            r.timeoutInterval = 600
            let answer = try JSONDecoder().decode(Answer.self, from: try await APIClient.shared.send(r))
            if let question {
                let earlier = text("review.qa.md") ?? ""
                let oneLine = question.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                let t = answer.text.replacingOccurrences(of: #"(?m)^## "#, with: "### ", options: .regularExpression)
                jobs.writeResult(id, "review.qa.md", text: "\(earlier)## \(String(localized: "问：\(oneLine)"))\n\n\(t)\n\n")
            } else {
                jobs.writeResult(id, "review.md", text: answer.text + (answer.note.map { "\n\n> \($0)\n" } ?? "\n"))
                jobs.writeResult(id, "review.qa.md", text: nil)   // the answers followed the old report
            }
            return nil
        } catch {
            return String(localized: "AI 报告没有成功：\(error.localizedDescription)")
        }
    }
}
