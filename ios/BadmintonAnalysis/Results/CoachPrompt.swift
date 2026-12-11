import AnalysisKit
import Foundation

/// 教练报告的提示词：每位球员一份短报告草稿（程序从统计数字里选出一个优点、最多两个改进点，
/// 各配一条训练），加上让 AI 改写得更自然的要求。「复制提示词」复制的就是它。
/// 新分析的结果里有 coach.json；以前分析的录像没有，就用已有的结果文件现算（和 Mac 上逐字相同）。
enum CoachPrompt {
    /// resultURL: the recording's result file of that short name (movement.json, …), if it exists.
    static func text(_ resultURL: @escaping (String) -> URL?) -> String? {
        CoachReport.promptAll(load: loader(resultURL), lang: language)
    }

    /// The coach report's language: the app's (coach.json, written by the analysis, is in Simplified Chinese;
    /// in English or Traditional Chinese the reports are worked out again from the result files).
    static var language: CoachLanguage { CoachLanguage(rawValue: L10n.lang) ?? .zhHans }

    /// What the server needs to write the short reports (`coach` of POST /app/review): every player's
    /// name, draft, and the numbers and times the draft may contain, so the server can check the model's
    /// wording against them and fall back to the draft.
    static func players(_ resultURL: @escaping (String) -> URL?) -> [[String: Any]]? {
        guard let reports = CoachReport.document(load: loader(resultURL), lang: language)?["reports"]?.array, !reports.isEmpty else { return nil }
        return reports.map { r in
            ["name": r["name"]?.string ?? "", "draft": r["text"]?.string ?? "",
             "times": (r["allowed"]?["times"]?.array ?? []).compactMap(\.string),
             "values": (r["allowed"]?["values"]?.array ?? []).compactMap(\.double)]
        }
    }

    private static func loader(_ resultURL: @escaping (String) -> URL?) -> (String) -> JSON? {
        { name in
            guard let u = resultURL(name), let d = try? Data(contentsOf: u) else { return nil }
            return try? JSON.parse(String(decoding: d, as: UTF8.self))
        }
    }
}
