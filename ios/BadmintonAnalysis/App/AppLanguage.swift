import Foundation
import ObjectiveC
import os
import SwiftUI

/// 语言设置：跟随系统（默认，跟手机的语言），或者固定用简体中文、English、繁體中文。
///
/// 选择存在 App 自己的 `AppleLanguages` 里，和 iOS「设置 › 这个 App › 语言」是同一个值，两边一致；
/// 下次启动时系统层的文字（权限弹窗等 InfoPlist 里的）也跟着走。这次运行里马上生效靠两件事：
/// `Bundle.main` 查文字时转到所选语言的 .lproj（`String(localized:)` 经过它），`Text` 跟 `\.locale`
/// （要用语言代码 en / zh-Hans / zh-Hant，写 en_US 不换语言）；界面再按语言重建一次（RootView、NightMeSheet）。
@MainActor
final class AppLanguage: ObservableObject {
    static let shared = AppLanguage()

    enum Choice: String, CaseIterable, Identifiable {
        case system, zhHans = "zh-Hans", en, zhHant = "zh-Hant"
        var id: String { rawValue }
    }

    /// What the user picked in 「我」.
    @Published private(set) var choice: Choice
    /// The language in use now ("zh-Hans", "zh-Hant" or "en").
    @Published private(set) var lang: String
    /// The language the home screen was built in: it catches up when 「我」 closes, so changing the
    /// language does not close the sheet the picker is in.
    @Published private(set) var homeLang: String

    private init() {
        let c = AppLanguage.storedChoice()
        choice = c
        let l = AppLanguage.current
        lang = l
        homeLang = l
    }

    /// For `\.locale`: SwiftUI's `Text` picks its language from it (a bare language code; dates and numbers
    /// in the app are formatted with `AppLanguage.locale(_:)`).
    var locale: Locale { Locale(identifier: lang) }

    func set(_ c: Choice) {
        guard c != choice else { return }
        let d = UserDefaults.standard
        if c == .system { d.removeObject(forKey: "AppleLanguages") } else { d.set([c.rawValue], forKey: "AppleLanguages") }
        choice = c
        let l = c == .system ? AppLanguage.systemLanguage() : c.rawValue
        AppLanguage.apply(l)
        lang = l
    }

    /// 「我」 closed: rebuild the home screen in the new language.
    func settle() { if homeLang != lang { homeLang = lang } }

    /// The name of a choice as the picker shows it: each language in its own words; 「跟随系统」 in the app's.
    static func name(_ c: Choice) -> String {
        switch c {
        case .system: String(localized: "跟随系统")
        case .zhHans: "简体中文"
        case .en: "English"
        case .zhHant: "繁體中文"
        }
    }

    // MARK: - lookups (any thread)

    private struct State { var lang: String; var bundle: Bundle? }
    private static let state: OSAllocatedUnfairLock<State> = {
        installBundleHook()
        let l = storedChoice() == .system ? systemLanguage() : storedChoice().rawValue
        return OSAllocatedUnfairLock(initialState: State(lang: l, bundle: lproj(l)))
    }()

    /// The language in use, from any thread (analysis code burns text into videos with it).
    nonisolated static var current: String { state.withLock { $0.lang } }
    /// The bundle of the language in use (its .lproj), for tables looked up by hand (Terms).
    nonisolated static var bundle: Bundle { state.withLock { $0.bundle } ?? .main }

    private nonisolated static func apply(_ l: String) {
        let b = lproj(l)
        state.withLock { $0 = State(lang: l, bundle: b) }
    }

    nonisolated static func locale(_ l: String) -> Locale {
        Locale(identifier: l == "en" ? "en_US" : l == "zh-Hant" ? "zh_TW" : "zh_CN")
    }

    /// The choice saved in the app's own settings (not the phone-wide list, and not a launch argument).
    private nonisolated static func storedChoice() -> Choice {
        let own = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String]
        guard let first = own?.first else { return .system }
        return Choice(rawValue: match(first)) ?? .system
    }

    /// The phone's language, as one of the app's three.
    private nonisolated static func systemLanguage() -> String {
        let prefs = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
        return match(Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: prefs).first ?? "zh-Hans")
    }

    private nonisolated static func match(_ l: String) -> String {
        if l.hasPrefix("en") { return "en" }
        if l.hasPrefix("zh-Hant") || l.hasPrefix("zh-TW") || l.hasPrefix("zh-HK") || l.hasPrefix("zh-MO") { return "zh-Hant" }
        return "zh-Hans"
    }

    private nonisolated static func lproj(_ l: String) -> Bundle? {
        Bundle.main.path(forResource: l, ofType: "lproj").flatMap(Bundle.init(path:))
    }

    /// Lookups in Bundle.main go to the chosen language's .lproj.
    private nonisolated static func installBundleHook() {
        if object_getClass(Bundle.main) != ChosenLanguageBundle.self {
            ChosenLanguageBundle.hookLookups()
            object_setClass(Bundle.main, ChosenLanguageBundle.self)
        }
    }

    fileprivate nonisolated static var lookupBundle: Bundle? { state.withLock { $0.bundle } }
}

private final class ChosenLanguageBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if let b = AppLanguage.lookupBundle { return b.localizedString(forKey: key, value: value, table: tableName) }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }

    /// `String(localized:)` does not go through `localizedString(forKey:value:table:)`: it calls Foundation's
    /// lookups that take the launch's localizations. Answer those from the chosen language's .lproj as well
    /// (added at run time: one of them is not public). SwiftUI's `Text` looks up by `\.locale` instead.
    static func hookLookups() {
        typealias L1 = @convention(c) (Bundle, Selector, NSString, NSString?, NSString?, AnyObject?) -> NSString
        for name in ["localizedStringForKey:value:table:localization:", "localizedStringForKey:value:table:localizations:",
                     "_localizedStringForKey:value:table:localizations:"] {
            let sel = NSSelectorFromString(name)
            guard let m = class_getInstanceMethod(Bundle.self, sel) else { continue }
            let orig = unsafeBitCast(method_getImplementation(m), to: L1.self)
            let block: @convention(block) (Bundle, NSString, NSString?, NSString?, AnyObject?) -> NSString = { me, key, value, table, arg in
                if let b = AppLanguage.lookupBundle { return b.localizedString(forKey: key as String, value: value as String?, table: table as String?) as NSString }
                return orig(me, sel, key, value, table, arg)
            }
            class_addMethod(ChosenLanguageBundle.self, sel, imp_implementationWithBlock(block), method_getTypeEncoding(m))
        }
    }
}

/// 「我」 as a sheet: built again when the language changes, so every line is in the new language.
struct NightMeSheet: View {
    @ObservedObject private var language = AppLanguage.shared

    var body: some View {
        NightMeView().id(language.lang).environment(\.locale, language.locale)
    }
}

