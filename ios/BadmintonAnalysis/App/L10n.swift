import Foundation

/// 多语言：App 的文字以简体中文为源语言，另有英文（en）和繁体中文（zh-Hant，台湾用语），跟着系统语言走，
/// 也可以在 iOS「设置 › 这个 App › 语言」里单独选。界面文字在 Localizable.xcstrings；分析结果文件里写的是
/// 中文的词（击球类型、区域、左右……，和 Mac 上的 Python 逐字相同），显示时用 Terms.xcstrings 换成当前语言。
enum L10n {
    /// The localization this launch runs in: "zh-Hans", "zh-Hant" or "en".
    static let lang: String = {
        let l = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
        if l.hasPrefix("en") { return "en" }
        if l.hasPrefix("zh-Hant") || l == "zh-TW" || l == "zh-HK" { return "zh-Hant" }
        return "zh-Hans"
    }()

    /// A Chinese word that the analysis wrote into a result file (stroke type, zone, side…), in the app's
    /// language. A trailing "?" (a guessed type) is kept; words the table does not know are shown as they are.
    static func term(_ s: String) -> String {
        if lang == "zh-Hans" || s.isEmpty { return s }
        if s.hasSuffix("?") || s.hasSuffix("？") { return term(String(s.dropLast())) + "?" }
        return Bundle.main.localizedString(forKey: s, value: s, table: "Terms")
    }

    /// A term shown on its own (a bar label, a heading): English starts with a capital ("Lift", not "lift").
    static func termLabel(_ s: String) -> String {
        let t = term(s)
        return lang == "en" ? t.prefix(1).uppercased() + t.dropFirst() : t
    }

    /// The default name of a player that has none ("球员 3").
    static func player(_ id: String) -> String { String(localized: "球员 \(id)") }
    static func player(_ id: Int) -> String { player(String(id)) }

    /// A name the analysis wrote: its default name ("球员 3") is translated, a real name is kept.
    static func name(_ s: String) -> String {
        guard lang != "zh-Hans", let r = s.range(of: #"^球员\s?(\d+)$"#, options: .regularExpression) else { return s }
        return player(String(s[r].filter(\.isNumber)))
    }

    /// near / far, as the side of the court.
    static func side(_ s: String?) -> String {
        switch s {
        case "near": String(localized: "近端")
        case "far": String(localized: "远端")
        default: s ?? ""
        }
    }
    static func singles(_ singles: Bool) -> String { singles ? String(localized: "单打") : String(localized: "双打") }
}

extension L10n {
    /// 「、」 between items in Chinese, ", " in English.
    static func list(_ items: [String]) -> String { items.joined(separator: lang == "en" ? ", " : "、") }

    /// A zone of a half court from its two parts (front / mid / back, left / center / right), e.g. 前场左侧.
    static func zone(_ depth: String, _ side: String) -> String {
        let d = ["front": "前场", "mid": "中场", "back": "后场"][depth] ?? depth
        let s = ["left": "左侧", "right": "右侧", "center": "中路", "mid": "中路"][side] ?? side
        return term(d + s)
    }
    /// "front_left" → 前场左侧 (in the app's language).
    static func zone(_ key: String) -> String {
        let p = key.split(separator: "_").map(String.init)
        return p.count == 2 ? zone(p[0], p[1]) : key
    }
}

extension L10n {
    /// One of the notes 逐拍分析 writes for a stroke (Technique.swift), in the app's language.
    static func techniqueNote(_ s: String) -> String {
        guard lang != "zh-Hans", !s.isEmpty else { return s }
        if let m = s.firstMatch(of: #/^击球点偏低：手腕只高出肩 (-?[\d.]+) 个躯干长$/#) {
            return String(localized: "击球点偏低：手腕只高出肩 \(String(m.1)) 个躯干长")
        }
        if let m = s.firstMatch(of: #/^(.+) (-?[\d.]+(?:e-?\d+)?) (偏低|偏高)（参考的第 (\d+) 百分位，中位数 (-?[\d.]+(?:e-?\d+)?)）$/#) {
            let name = term(String(m.1)), v = String(m.2), rp = String(m.4), mid = String(m.5)
            return m.3 == "偏低" ? String(localized: "\(name) \(v) 偏低（参考的第 \(rp) 百分位，中位数 \(mid)）")
                : String(localized: "\(name) \(v) 偏高（参考的第 \(rp) 百分位，中位数 \(mid)）")
        }
        return term(s)
    }
}
