package dev.llmat.badmintonanalysis.ui.result

import android.net.Uri
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import dev.llmat.badmintonanalysis.ui.Fmt
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.Nav
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.nightCard
import dev.llmat.badmintonanalysis.ui.tr
import org.json.JSONObject
import java.io.File
import kotlin.math.max

/**
 * 「击球」 (the iPhone's NightStrokesTab): pick a person, then what they played (bars), how they compare with pros
 * (where your number falls in the pros' range), and the strokes worth another look (picture + slow clip).
 * From points.json and technique.json.
 */
@Composable
fun StrokesTab(model: ResultModel, nav: Nav) {
    var picked by remember { mutableStateOf<String?>(null) }
    var group by remember { mutableStateOf<String?>(null) }
    var showAll by remember { mutableStateOf(false) }

    val names = model.names()
    fun name(id: String) = names[id] ?: L10n.player(id)
    val all = model.technique.jObjs("strokes")
    val technique = all.filter { jTruthy(it.opt("ok")) }
    val pointPlayers = model.points.jObjs("players")
    // who can be picked: the players of points.json first, then any more of 逐拍分析
    val ids = pointPlayers.mapNotNull { it.jStr("id") }.toMutableList()
    for (s in technique) s.jStr("player_id")?.let { if (it !in ids) ids.add(it) }

    if (ids.isEmpty()) {
        if (model.file("movement.json") != null) {
            Text(tr("这段录像没有认出击球，所以没有这一页。"), style = Night.text(15.sp, color = Night.secondary), modifier = Modifier.nightCard())
        } else StrokesWaitingNote()
        return
    }
    val id = picked?.takeIf { it in ids } ?: ids.firstOrNull { i -> technique.any { it.jStr("player_id") == i } } ?: ids.first()

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        StrokesChips(ids.map { it to name(it) }, id) { picked = it; group = null; showAll = false }
        pointPlayers.firstOrNull { it.jStr("id") == id }?.let { StrokesTypes(it) }
        val mine = technique.filter { it.jStr("player_id") == id }
        if (mine.isEmpty()) {
            Text(
                if (technique.isEmpty()) tr("这段录像没有动作分析。") else tr("动作只分析近端的球员，%s在远端，离镜头太远看不清关节。", name(id)),
                style = Night.text(14.sp, color = Night.secondary), modifier = Modifier.nightCard(radius = 20.dp),
            )
        } else {
            StrokesCompare(model, mine, group) { group = it }
            StrokesNoted(model, mine, showAll) { showAll = !showAll }
        }
        val skipped = all.size - technique.size
        StrokesHowCard(
            tr("击球类型是模型认的，可能有错；每回合第一拍按规则算发球。动作只看近端球员，比的是中位数。击球点 = 手腕高出肩多少，步幅 = 两脚间距，都以躯干长（肩到髋）为单位；像杀球 = 吊球的引拍和自己杀球的差别，1 左右说明看不出来。常见范围是职业选手第 10 到第 90 百分位，来自 14 场职业单打转播里的近端球员。")
                + (if (skipped > 0) tr("另有 %d 拍关节看不清或类型可能判错，没有算。", skipped) else "")
                + tr("手腕速度、转体、起跳、发力顺序受机位影响大，算了但没列出。")
        )
    }
}

private class StrokesMetric(val key: String, val label: String, val unit: String, val digits: Int)

private fun strokesMetrics() = listOf(
    StrokesMetric("contact_height", tr("击球点"), "", 2), StrokesMetric("stance", tr("步幅"), "", 2), StrokesMetric("knee_deg", tr("膝角"), "°", 0),
    StrokesMetric("trunk_lean", tr("前倾"), "°", 0), StrokesMetric("disguise", tr("像杀球"), "", 2),
)

// MARK: 打了什么球

@Composable
private fun StrokesTypes(p: JSONObject) {
    val sureO = p.jObj("strokes"); val guessO = p.jObj("strokes_guess")
    val sure = sureO.jKeys().associateWith { sureO.jInt(it) ?: 0 }
    val guess = guessO.jKeys().associateWith { guessO.jInt(it) ?: 0 }
    fun total(g: String) = (sure[g] ?: 0) + (guess[g] ?: 0)
    val groups = (sure.keys + guess.keys).toSortedSet().sortedByDescending { total(it) }
    val most = max(1, groups.maxOfOrNull { total(it) } ?: 1).toFloat()
    val color = Night.side(p.jStr("side"))
    Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(tr("打了什么球"), style = Night.text(18.sp, FontWeight.Bold), modifier = Modifier.weight(1f))
            Text(tr("%d 拍", p.jInt("hits") ?: 0), style = Night.text(13.sp, color = Night.secondary))
        }
        Column {
            for (g in groups) {
                val s = sure[g] ?: 0; val q = guess[g] ?: 0
                val label = tr("%s %d 拍", L10n.term(g), s + q) + (if (q > 0) tr("，其中 %d 拍没把握", q) else "")
                Row(Modifier.fillMaxWidth().height(30.dp).clearAndSetSemantics { contentDescription = label },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(L10n.termLabel(g), style = Night.text(14.sp), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.width(if (L10n.lang == "en") 96.dp else 84.dp))
                    BoxWithConstraints(Modifier.weight(1f).height(10.dp)) {
                        val w = maxWidth
                        Row(Modifier.clip(CircleShape)) {
                            Box(Modifier.width(w * (s / most)).height(10.dp).background(color))
                            Box(Modifier.width(w * (q / most)).height(10.dp).background(color.copy(alpha = 0.35f)))
                        }
                    }
                    Text("${s + q}", style = Night.num(16.sp).copy(color = Night.text, textAlign = TextAlign.End), modifier = Modifier.width(30.dp))
                }
            }
        }
        if (guess.isNotEmpty()) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(Modifier.size(14.dp, 8.dp).clip(CircleShape).background(color.copy(alpha = 0.35f)))
                Text(tr("浅色是模型没把握、按最像的类型算的"), style = Night.text(12.sp, color = Night.secondary))
            }
        }
    }
}

// MARK: 和职业选手比

private class StrokesRange(val label: String, val unit: String, val digits: Int, val mine: Double, val lo: Double, val mid: Double, val hi: Double,
                           val low: Int, val high: Int, val n: Int)

internal fun strokesMedian(xs: List<Double>): Double? {
    val a = xs.sorted()
    if (a.isEmpty()) return null
    val m = a.size / 2
    return if (a.size % 2 == 1) a[m] else (a[m - 1] + a[m]) / 2
}

private fun strokesGroups(mine: List<JSONObject>): List<Pair<String, List<JSONObject>>> {
    val by = LinkedHashMap<String, MutableList<JSONObject>>()
    for (s in mine) by.getOrPut(s.jStr("group") ?: "?") { mutableListOf() }.add(s)
    return by.map { it.key to it.value.toList() }.sortedByDescending { it.second.size }
}

@Composable
private fun StrokesCompare(model: ResultModel, mine: List<JSONObject>, group: String?, pick: (String) -> Unit) {
    val gs = strokesGroups(mine)
    val g = gs.firstOrNull { it.first == group } ?: gs[0]
    val ref = model.technique.jObj("reference_summary").jObj(g.first)
    val rows = strokesMetrics().mapNotNull { m ->
        val vals = g.second.mapNotNull { it.jObj("metrics").jNum(m.key) }
        val r = ref.jObj(m.key)
        val mid = strokesMedian(vals); val lo = r.jNum("p10"); val p50 = r.jNum("p50"); val hi = r.jNum("p90")
        if (mid == null || lo == null || p50 == null || hi == null) return@mapNotNull null
        val low = g.second.count { (it.jObj("percentiles").jNum(m.key) ?: 50.0) <= 10 }
        val high = g.second.count { (it.jObj("percentiles").jNum(m.key) ?: 50.0) >= 90 }
        StrokesRange(m.label, m.unit, m.digits, mid, lo, p50, hi, low, high, vals.size)
    }
    val worst = rows.maxByOrNull { max(it.low, it.high) }
    Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text(tr("和职业选手比"), style = Night.text(18.sp, FontWeight.Bold))
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for (item in gs) {
                val on = item.first == g.first
                Box(Modifier.height(36.dp).clip(CircleShape).background(if (on) Night.text else Night.surface2).clickable { pick(item.first) }
                    .padding(horizontal = 12.dp), contentAlignment = Alignment.Center) {
                    Text("${L10n.termLabel(item.first)} ${item.second.size}", style = Night.text(13.sp, FontWeight.SemiBold, if (on) Night.bg else Night.soft))
                }
            }
        }
        if (worst != null && max(worst.low, worst.high) >= 3 && max(worst.low, worst.high) * 2 >= worst.n) {
            val up = worst.high >= worst.low
            val k = max(worst.low, worst.high)
            Text(
                if (up) tr("%s时%s偏高：%d 拍里有 %d 拍超出了职业选手的常见范围。", L10n.term(g.first), worst.label, worst.n, k)
                else tr("%s时%s偏低：%d 拍里有 %d 拍超出了职业选手的常见范围。", L10n.term(g.first), worst.label, worst.n, k),
                style = Night.text(14.sp),
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Night.red.copy(alpha = 0.12f))
                    .padding(horizontal = 14.dp, vertical = 12.dp),
            )
        }
        if (rows.isEmpty()) {
            Text(tr("这一类没有可比的职业数据。"), style = Night.text(14.sp, color = Night.secondary))
        } else {
            for (r in rows) StrokesRangeRow(r)
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(18.dp, 8.dp).clip(CircleShape).background(Night.band))
                    Text(tr("职业选手的常见范围"), style = Night.text(12.sp, color = Night.secondary))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(10.dp).clip(CircleShape).background(Night.near))
                    Text(tr("你的中位数"), style = Night.text(12.sp, color = Night.secondary))
                }
            }
        }
    }
}

/** One metric: where your median falls in the pros' usual range (10th to 90th percentile) (RangeRow). */
@Composable
private fun StrokesRangeRow(d: StrokesRange) {
    val off = d.mine < d.lo || d.mine > d.hi
    val pad = max((d.hi - d.lo) * 0.35, 0.0001)
    val a = minOf(d.lo, d.mine) - pad
    val b = max(d.hi, d.mine) + pad
    fun pos(v: Double) = ((v - a) / (b - a)).toFloat()
    val desc = tr("%s %s%s，职业选手 %s 到 %s", d.label, Fmt.num(d.mine, d.digits), d.unit, Fmt.num(d.lo, d.digits), Fmt.num(d.hi, d.digits))
    Column(Modifier.clearAndSetSemantics { contentDescription = desc }, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(d.label, style = Night.text(14.sp))
            if (off) {
                Spacer(Modifier.width(8.dp))
                Text(if (d.mine > d.hi) tr("偏高") else tr("偏低"), style = Night.text(12.sp, FontWeight.SemiBold, Night.red))
            }
            Spacer(Modifier.weight(1f))
            Text(Fmt.num(d.mine, d.digits) + d.unit, style = Night.num(16.sp).copy(color = if (off) Night.red else Night.near))
            Spacer(Modifier.width(8.dp))
            Text(tr("职业 %s", Fmt.num(d.mid, d.digits) + d.unit), style = Night.text(12.sp, color = Night.secondary))
        }
        Canvas(Modifier.fillMaxWidth().height(14.dp)) {
            val w = size.width
            val cy = size.height / 2
            val track = 4.dp.toPx()
            val band = 8.dp.toPx()
            drawRoundRect(Night.track, Offset(0f, cy - track / 2), Size(w, track), CornerRadius(track / 2))
            val bw = max(4.dp.toPx(), w * (pos(d.hi) - pos(d.lo)))
            drawRoundRect(Night.band, Offset(w * pos(d.lo), cy - band / 2), Size(bw, band), CornerRadius(band / 2))
            drawRect(Night.soft, Offset(w * pos(d.mid) - 1.dp.toPx(), cy - 6.dp.toPx()), Size(2.dp.toPx(), 12.dp.toPx()))
            val c = Offset(w * pos(d.mine), cy)
            drawCircle(if (off) Night.red else Night.near, 7.dp.toPx(), c)
            drawCircle(Night.surface, 7.dp.toPx(), c, style = Stroke(2.dp.toPx()))
        }
    }
}

// MARK: 值得回看的几拍

@Composable
private fun StrokesNoted(model: ResultModel, mine: List<JSONObject>, showAll: Boolean, toggle: () -> Unit) {
    val list = mine.filter { it.jList("notes").isNotEmpty() }
    if (list.isEmpty()) return
    val shown = if (showAll) list else list.take(3)
    Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(tr("值得回看的几拍"), style = Night.text(18.sp, FontWeight.Bold), modifier = Modifier.weight(1f))
            Text(tr("%d 拍", list.size), style = Night.text(13.sp, color = Night.secondary))
        }
        for (s in shown) StrokesShot(model, s)
        if (list.size > 3) {
            Box(Modifier.fillMaxWidth().defaultMinSize(minHeight = 44.dp).clickable(onClick = toggle), contentAlignment = Alignment.Center) {
                Text(if (showAll) tr("收起") else tr("看全部 %d 拍", list.size), style = Night.text(15.sp, FontWeight.SemiBold, Night.tint))
            }
        }
    }
}

/** One stroke: backswing, contact and follow-through pictures, then the time, type and a hint; the button plays it slowly (NightShot). */
@Composable
private fun StrokesShot(model: ResultModel, stroke: JSONObject) {
    var playing by remember(stroke) { mutableStateOf(false) }
    val frame = stroke.jInt("frame") ?: -1
    val t = stroke.jNum("time_s") ?: 0.0
    val jpg = model.file("shot.$frame.jpg")
    val mp4 = model.file("shot.$frame.mp4")
    val hint = run {
        val parts = mutableListOf<String>()
        for (m in strokesMetrics()) {
            val p = stroke.jObj("percentiles").jNum(m.key) ?: continue
            if (p <= 10) parts.add(tr("%s偏低", m.label)) else if (p >= 90) parts.add(tr("%s偏高", m.label))
        }
        if (parts.isEmpty()) strokesTechniqueNote(jStr(stroke.jList("notes").firstOrNull()) ?: "")
        else parts.joinToString(if (L10n.lang == "en") ", " else "，")
    }
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Night.surface2)) {
        if (playing && mp4 != null) StrokesSlowClip(mp4)
        else if (jpg != null) StrokesFileImage(jpg, description = tr("引拍、击球、随挥三张截图"))
        Row(Modifier.padding(start = 14.dp, end = 8.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("${Fmt.clock(t)} · ${L10n.termLabel(stroke.jStr("type") ?: "")}", style = Night.text(15.sp, FontWeight.SemiBold),
                    modifier = Modifier.clickable { strokesSeek(model, t) })
                Text(hint, style = Night.text(13.sp, color = Night.red), maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            Spacer(Modifier.width(4.dp))
            if (mp4 != null) {
                Box(Modifier.size(44.dp).clip(CircleShape).background(Night.chip).clickable { playing = !playing }, contentAlignment = Alignment.Center) {
                    Icon(if (playing) Icons.Filled.Close else Icons.Filled.PlayArrow, if (playing) tr("回到截图") else tr("慢放这一拍"),
                        tint = Night.text, modifier = Modifier.size(18.dp))
                }
            }
        }
    }
}

/** A stroke's short clip: muted, looping, at 0.4× speed (NightSlowClip). */
@Composable
private fun StrokesSlowClip(file: File) {
    val ctx = LocalContext.current
    val player = remember(file.path) {
        ExoPlayer.Builder(ctx).build().apply {
            setMediaItem(MediaItem.fromUri(Uri.fromFile(file)))
            volume = 0f
            repeatMode = Player.REPEAT_MODE_ONE
            setPlaybackSpeed(0.4f)
            playWhenReady = true
            prepare()
        }
    }
    DisposableEffect(player) { onDispose { player.release() } }
    AndroidView(factory = { PlayerView(it).apply { this.player = player } },
        modifier = Modifier.fillMaxWidth().aspectRatio(16f / 9f).background(Color.Black))
}

/** One of the notes 逐拍分析 writes for a stroke (Technique.swift), in the app's language (L10n.techniqueNote). */
internal fun strokesTechniqueNote(s: String): String {
    if (L10n.lang == "zh-Hans" || s.isEmpty()) return s
    Regex("""^击球点偏低：手腕只高出肩 (-?[\d.]+) 个躯干长$""").find(s)?.let {
        return tr("击球点偏低：手腕只高出肩 %s 个躯干长", it.groupValues[1])
    }
    Regex("""^(.+) (-?[\d.]+(?:e-?\d+)?) (偏低|偏高)（参考的第 (\d+) 百分位，中位数 (-?[\d.]+(?:e-?\d+)?)）$""").find(s)?.let { m ->
        val name = L10n.term(m.groupValues[1])
        val v = m.groupValues[2]
        val rp = m.groupValues[4]
        val mid = m.groupValues[5]
        return if (m.groupValues[3] == "偏低") tr("%s %s 偏低（参考的第 %s 百分位，中位数 %s）", name, v, rp, mid)
        else tr("%s %s 偏高（参考的第 %s 百分位，中位数 %s）", name, v, rp, mid)
    }
    return L10n.term(s)
}
