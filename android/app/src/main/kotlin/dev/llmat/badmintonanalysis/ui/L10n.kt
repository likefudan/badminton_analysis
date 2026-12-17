package dev.llmat.badmintonanalysis.ui

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONObject
import java.util.Locale

/**
 * The app's languages, as on the iPhone (ios/BadmintonAnalysis/App/L10n.swift): Simplified Chinese is the source,
 * with English (en) and Traditional Chinese (zh-Hant, Taiwan wording). The phone's language by default, or the
 * one picked under 「我」. Texts come from the iPhone's string catalogs (assets/l10n, made by make_l10n.py):
 * `tr("剪最长的 %d 个回合", n)` with the Simplified Chinese text as the key.
 */
object L10n {
    const val SYSTEM = "system"
    private var strings: Map<String, Map<String, String>> = emptyMap()
    private var terms: Map<String, Map<String, String>> = emptyMap()
    private var prefs: android.content.SharedPreferences? = null
    private var systemLang = "zh-Hans"

    /** The picked language: system | zh-Hans | en | zh-Hant (observed by Compose: a change redraws). */
    var choice by mutableStateOf(SYSTEM)
        private set

    val lang: String get() = if (choice == SYSTEM) systemLang else choice

    fun init(ctx: Context) {
        if (strings.isNotEmpty()) return
        fun load(name: String): Map<String, Map<String, String>> {
            val o = JSONObject(ctx.assets.open("l10n/$name.json").bufferedReader().readText())
            return o.keys().asSequence().associateWith { l -> o.getJSONObject(l).let { t -> t.keys().asSequence().associateWith { t.getString(it) } } }
        }
        strings = load("strings")
        terms = load("terms")
        prefs = ctx.getSharedPreferences("settings", Context.MODE_PRIVATE)
        choice = prefs!!.getString("language", SYSTEM) ?: SYSTEM
        systemLang = fromLocale(Locale.getDefault())
    }

    fun fromLocale(l: Locale): String = when {
        l.language != "zh" -> "en"
        l.script == "Hant" || l.country in setOf("TW", "HK", "MO") -> "zh-Hant"
        else -> "zh-Hans"
    }

    fun pick(lang: String) {
        choice = lang
        prefs?.edit()?.putString("language", lang)?.apply()
    }

    fun tr(key: String, vararg args: Any): String {
        val t = strings[lang]?.get(key) ?: key
        return if (args.isEmpty()) t else String.format(locale(), t, *args)
    }

    /** A Chinese word the analysis wrote (stroke type, zone, side…), in the app's language; a trailing "?" kept. */
    fun term(s: String): String {
        if (lang == "zh-Hans" || s.isEmpty()) return s
        if (s.endsWith("?") || s.endsWith("？")) return term(s.dropLast(1)) + "?"
        return terms[lang]?.get(s) ?: s
    }

    fun termLabel(s: String): String = term(s).let { if (lang == "en") it.replaceFirstChar { c -> c.uppercase() } else it }

    fun locale(): Locale = when (lang) { "en" -> Locale.ENGLISH; "zh-Hant" -> Locale.TRADITIONAL_CHINESE; else -> Locale.SIMPLIFIED_CHINESE }

    fun player(id: Any) = tr("球员 %s", id.toString())
    fun name(s: String): String {
        if (lang == "zh-Hans") return s
        val m = Regex("""^球员\s?(\d+)$""").find(s) ?: return s
        return player(m.groupValues[1])
    }
    fun side(s: String?) = when (s) { "near" -> tr("近端"); "far" -> tr("远端"); else -> s ?: "" }
    fun singles(b: Boolean) = if (b) tr("单打") else tr("双打")
    fun list(items: List<String>) = items.joinToString(if (lang == "en") ", " else "、")
}

fun tr(key: String, vararg args: Any) = L10n.tr(key, *args)
