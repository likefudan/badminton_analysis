import AnalysisKit
import Foundation

/// 教练报告的提示词：每位球员一份短报告草稿（程序从统计数字里选出一个优点、最多两个改进点，
/// 各配一条训练），加上让 AI 改写得更自然的要求。「复制提示词」复制的就是它。
/// 新分析的结果里有 coach.json；以前分析的录像没有，就用已有的结果文件现算（和 Mac 上逐字相同）。
enum CoachPrompt {
    /// resultURL: the recording's result file of that short name (movement.json, …), if it exists.
    static func text(_ resultURL: (String) -> URL?) -> String? {
        func load(_ name: String) -> JSON? {
            guard let u = resultURL(name), let d = try? Data(contentsOf: u) else { return nil }
            return try? JSON.parse(String(decoding: d, as: UTF8.self))
        }
        return CoachReport.promptAll(load: load)
    }
}
