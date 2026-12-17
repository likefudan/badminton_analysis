package dev.llmat.badmintonanalysis.ui

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt

/** Numbers, times and dates as the iPhone app writes them (ios/BadmintonAnalysis/API/Format.swift). */
object Fmt {
    fun bytes(n: Long): String {
        val x = n.toDouble()
        return when {
            x >= 1e9 -> String.format(Locale.ROOT, "%.1f GB", x / 1e9)
            x >= 1e6 -> String.format(Locale.ROOT, "%.0f MB", x / 1e6)
            x >= 1e3 -> String.format(Locale.ROOT, "%.0f KB", x / 1e3)
            else -> "$n B"
        }
    }

    fun dur(s: Double): String {
        val t = max(0.0, s).roundToInt()
        return when {
            t >= 3600 -> tr("%d 小时 %d 分", t / 3600, t % 3600 / 60)
            t >= 60 -> tr("%d 分 %d 秒", t / 60, t % 60)
            else -> tr("%d 秒", t)
        }
    }

    fun about(s: Double): String =
        if (s < 50) tr("约 %d 秒", max(5, (s / 5).roundToInt() * 5)) else tr("约 %d 分钟", max(1, (s / 60).roundToInt()))

    /** 1:05 */
    fun clock(s: Double): String {
        val t = max(0.0, s).toInt()
        return if (t >= 3600) String.format(Locale.ROOT, "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60)
        else String.format(Locale.ROOT, "%d:%02d", t / 60, t % 60)
    }

    /** 1:05.3 */
    fun clockTenths(s: Double): String {
        val t = Math.rint(max(0.0, s) * 10) / 10
        val m = t.toInt() / 60
        return String.format(Locale.ROOT, "%d:%04.1f", m, t - m * 60)
    }

    /** A number with `digits` decimals, "—" for none. */
    fun num(v: Double?, digits: Int): String = if (v == null || v.isNaN()) "—" else String.format(Locale.ROOT, "%.${digits}f", v)

    /** "12月8日 18:30" / "Dec 8, 18:30", in the app's language (the template MMMd HH:mm). */
    fun short(ms: Long): String {
        val loc = L10n.locale()
        return SimpleDateFormat(android.text.format.DateFormat.getBestDateTimePattern(loc, "MMMd HH:mm"), loc).format(Date(ms))
    }
}
