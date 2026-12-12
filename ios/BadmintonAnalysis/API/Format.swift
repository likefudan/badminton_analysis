import Foundation
import os

/// Number, size and time formats, same wording as the website.
enum Fmt {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        return iso.date(from: s) ?? isoPlain.date(from: s)
    }

    static func bytes(_ n: Int) -> String {
        let x = Double(n)
        if x >= 1e9 { return String(format: "%.1f GB", x / 1e9) }
        if x >= 1e6 { return String(format: "%.0f MB", x / 1e6) }
        if x >= 1e3 { return String(format: "%.0f KB", x / 1e3) }
        return "\(n) B"
    }

    /// 1 小时 2 分 / 3 分 4 秒 / 5 秒
    static func dur(_ s: Double) -> String {
        let t = Int(max(0, s).rounded())
        if t >= 3600 { return String(localized: "\(t / 3600) 小时 \(t % 3600 / 60) 分") }
        if t >= 60 { return String(localized: "\(t / 60) 分 \(t % 60) 秒") }
        return String(localized: "\(t) 秒")
    }

    /// 约 30 秒 / 约 5 分钟
    static func about(_ s: Double) -> String {
        if s < 50 { return String(localized: "约 \(max(5, Int((s / 5).rounded()) * 5)) 秒") }
        return String(localized: "约 \(max(1, Int((s / 60).rounded()))) 分钟")
    }

    /// 1:05
    static func clock(_ s: Double) -> String {
        let t = Int(max(0, s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// 1:05.3 (to a tenth of a second)
    static func clockTenths(_ s: Double) -> String {
        let t = (max(0, s) * 10).rounded() / 10
        let m = Int(t) / 60
        return String(format: "%d:%04.1f", m, t - Double(m * 60))
    }

    /// One formatter per language (the app's language can change while it runs).
    private static let shortDates = OSAllocatedUnfairLock(initialState: [String: DateFormatter]())
    static func short(_ d: Date) -> String {
        let lang = L10n.lang
        let f = shortDates.withLock { cache in
            if let f = cache[lang] { return f }
            let f = DateFormatter()
            // the date in the app's language (zh_CN, zh_TW or en)
            f.locale = AppLanguage.locale(lang)
            f.setLocalizedDateFormatFromTemplate("MMMd HH:mm")
            cache[lang] = f
            return f
        }
        return f.string(from: d)
    }

    static func num(_ x: Double?, _ digits: Int) -> String {
        guard let x else { return "—" }
        return String(format: "%.\(digits)f", x)
    }

    static func tokens(_ n: Int) -> String { n >= 10000 ? String(format: "%.1fk", Double(n) / 1000) : String(n) }

    static func cost(_ usd: Double?) -> String {
        guard let usd else { return String(localized: "价格未知（没有单价）") }
        return String(localized: "约 \(String(format: usd < 0.01 ? "$%.4f" : "$%.2f", usd))")
    }
}
