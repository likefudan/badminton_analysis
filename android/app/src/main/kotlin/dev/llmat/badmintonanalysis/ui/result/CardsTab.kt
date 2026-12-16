package dev.llmat.badmintonanalysis.ui.result

import android.content.Context
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.ui.Fmt
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.Nav
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.NightStat
import dev.llmat.badmintonanalysis.ui.nightCard
import dev.llmat.badmintonanalysis.ui.tr
import org.json.JSONArray
import org.json.JSONObject

/**
 * 「跑位」 (the iPhone's NightCardsTab): pick a person, see how much they ran and where they stood (one half-court
 * map whose layers can each be switched on: range, hits, ready spots, 3×3 grid); in doubles also how they played
 * with their partner (where each stood side by side and front and back, the biggest open space, rotations).
 * From movement.json, positioning.json and spots.json.
 */
@Composable
fun CardsTab(model: ResultModel, nav: Nav) {
    val ctx = LocalContext.current
    var picked by remember { mutableStateOf<String?>(null) }
    val prefs = remember { ctx.getSharedPreferences("settings", Context.MODE_PRIVATE) }
    // which layers are on, comma separated, remembered (the iPhone's @AppStorage("courtLayers"))
    var layerNames by remember { mutableStateOf(prefs.getString("courtLayers", "range,hits") ?: "range,hits") }
    val layers = layerNames.split(",").mapNotNull { CardsLayer.of(it) }.toSet()
    fun toggle(l: CardsLayer) {
        val set = if (l in layers) layers - l else layers + l   // all can go off: just the court and a line
        layerNames = CardsLayer.entries.filter { it in set }.joinToString(",") { it.raw }
        prefs.edit().putString("courtLayers", layerNames).apply()
    }
    // positioning.json: read again when the results were read again (movement changes with them)
    val positioning = remember(model.movement) {
        model.file("positioning.json")?.let { f -> runCatching { JSONArray(f.readText()) }.getOrNull() }
    }
    val spots = model.spots
    val names = model.names()
    fun name(id: String) = names[id] ?: L10n.player(id)
    val players = model.movement.jObjs("players")
    val p = players.firstOrNull { it.jStr("id") == picked } ?: players.firstOrNull()
    val id = p?.jStr("id")
    if (p == null || id == null) { StrokesWaitingNote(); return }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        StrokesChips(players.mapNotNull { q -> q.jStr("id")?.let { it to name(it) } }, id) { picked = it }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            NightStat(Math.round(p.jNum("distance_m") ?: 0.0).toString(), tr("跑动"), Modifier.weight(1f).nightCard(14.dp, 20.dp), unit = tr("米"))
            NightStat(Fmt.num(p.jNum("max_speed_mps"), 1), tr("最快"), Modifier.weight(1f).nightCard(14.dp, 20.dp), unit = tr("米/秒"))
            NightStat("${p.jInt("sprints") ?: 0}", tr("冲刺"), Modifier.weight(1f).nightCard(14.dp, 20.dp), unit = tr("次"))
        }
        CardsPlace(model, p, id, spots, layers, ::toggle)
        val pair = positioning.jItems().filterIsInstance<JSONObject>().firstOrNull { q -> q.jList("ids").any { jStr(it) == id } }
        if (pair != null) {
            val extra = spots.jObjs("pairs").firstOrNull { q -> q.jList("ids").any { jStr(it) == id } }
            if (extra != null) CardsFormations(pair, extra, id, ::name) else CardsTogether(pair, id, ::name)
        }
        StrokesHowCard(tr("位置是把脚的位置按球场标定换算到地面上得到的，只算回合内的时间。前场、中场、后场是把自己这半场按深度分成三等份，左右按球员面向球网来分。冲刺是速度连续超过一定值的次数。空当是半场里离两个人都最远的那一点。远端的人离镜头远，位置误差比近端大。"))
    }
}

// MARK: 站在哪

@Composable
private fun CardsPlace(model: ResultModel, p: JSONObject, id: String, spots: JSONObject?, layers: Set<CardsLayer>, toggle: (CardsLayer) -> Unit) {
    val side = p.jStr("side") ?: "near"
    val mine = spots.jObj("players").jObj(id)
    val has = mine != null
    val color = Night.side(side)
    val heat = p.jObj("heatmap")
    // old results without spots.json only have the range and the grid
    val offered = CardsLayer.entries.filter { has || it == CardsLayer.RANGE || it == CardsLayer.GRID }
    val shown = layers.intersect(offered.toSet())
    val hits = mine.jList("hits").size
    Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(tr("站在哪"), style = Night.text(18.sp, FontWeight.Bold), modifier = Modifier.weight(1f))
            Text(tr("回合内 %s", Fmt.dur(p.jNum("in_play_s") ?: 0.0)), style = Night.text(13.sp, color = Night.secondary))
        }
        Text(CardsMath.headline(mine, heat, side, shown), style = Night.text(15.sp, FontWeight.SemiBold, color))
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (l in offered) {
                val on = l in shown
                Box(Modifier.defaultMinSize(minHeight = 44.dp).clickable(role = Role.Checkbox) { toggle(l) }.semantics { selected = on },
                    contentAlignment = Alignment.Center) {
                    Box(Modifier.height(34.dp).clip(CircleShape).background(if (on) Night.text else Color.Transparent)
                        .let { if (on) it else it.border(1.dp, Night.outline, CircleShape) }.padding(horizontal = 12.dp),
                        contentAlignment = Alignment.Center) {
                        Text(l.title, style = Night.text(14.sp, FontWeight.SemiBold, if (on) Night.bg else Night.text), maxLines = 1)
                    }
                }
            }
        }
        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            CardsCourtMap(side, color, heat, mine, shown, Modifier.widthIn(max = 360.dp)) { t -> strokesSeek(model, t) }
        }
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            if (CardsLayer.RANGE in shown) {
                CardsKey(tr("深色：一半的时间都在这一块；浅色：九成时间的范围")) { Box(Modifier.size(14.dp, 10.dp).clip(RoundedCornerShape(3.dp)).background(color)) }
            }
            if (CardsLayer.HITS in shown) {
                CardsKey(tr("你每一拍击球时站的位置（%d 拍），点一下看那一拍", hits)) { Box(Modifier.size(9.dp).clip(CircleShape).background(color)) }
            }
            if (CardsLayer.READY in shown) {
                CardsKey(tr("对手击球时你站的位置，大圆环是平均")) { Box(Modifier.size(11.dp).border(2.dp, Night.text, CircleShape)) }
            }
            if (CardsLayer.GRID in shown) {
                CardsKey(tr("每一格占回合内时间的百分之几")) { CardsGridIcon() }
            }
            if (!has) {
                // the iPhone works spots.json out when the page opens (DeviceJobs.ensureSpots); not on Android yet
                Text(tr("这段录像是之前分析的，没有击球点和回位点，重新分析一次就有。"), style = Night.text(12.sp, color = Night.secondary),
                    modifier = Modifier.padding(top = 2.dp))
            }
        }
    }
}

@Composable
private fun CardsKey(text: String, mark: @Composable () -> Unit) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.width(16.dp).padding(top = 3.dp), contentAlignment = Alignment.Center) { mark() }
        Text(text, style = Night.text(12.sp, color = Night.secondary))
    }
}

// MARK: 和搭档的配合

private fun cardsXY(v: Any?): Pair<Double, Double>? {
    val a = v as? JSONArray ?: return null
    val x = jNum(a.opt(0)) ?: return null
    val y = jNum(a.opt(1)) ?: return null
    return x to y
}

private fun cardsBiggestGap(pair: JSONObject): String? {
    val gaps = pair.jObj("open_court").jObj("biggest_gap_zone_pct")
    return gaps.jKeys().maxByOrNull { gaps.jNum(it) ?: 0.0 }
}

private fun cardsSwaps(pair: JSONObject) =
    (pair.jObj("rotations").jInt("front_back_swaps") ?: 0) + (pair.jObj("rotations").jInt("left_right_swaps") ?: 0)

/** coverage_pct's keys are the names at analysis time (「球员 1」): taken in order. */
private fun cardsCover(pair: JSONObject, ids: List<String>, name: (String) -> String): String {
    val baked = pair.jList("names")
    return ids.indices.mapNotNull { i ->
        pair.jObj("coverage_pct").jNum(jStr(baked.getOrNull(i)) ?: "")?.let { "${name(ids[i])} ${Math.round(it)}%" }
    }.joinToString(" / ")
}

/** Both formations, one small map each: where the two stand on average side by side and front and back. */
@Composable
private fun CardsFormations(pair: JSONObject, extra: JSONObject, me: String, name: (String) -> String) {
    val side = pair.jStr("side") ?: "near"
    val ids = pair.jList("ids").mapNotNull(::jStr)
    val mate = ids.firstOrNull { it != me } ?: ""
    val sb = extra.jObj("side_by_side"); val fb = extra.jObj("front_back")
    val meLeft = (sb.jObj("left_share").jNum(me) ?: 50.0) >= 50
    val meFront = (fb.jObj("front_share").jNum(me) ?: 50.0) >= 50
    // a name's first letter; an unnamed player ("球员 2" / "Player 2") by the number (the iPhone shows 「球」 for both)
    fun mark(id: String) = name(id).let { n -> if (n == tr("球员 %s", id) || n.endsWith(" $id")) id else n.take(1) }
    val gap = cardsBiggestGap(pair)
    val swaps = cardsSwaps(pair)
    val cover = cardsCover(pair, ids, name)
    val leftOne = if (meLeft) me else mate
    val frontOne = if (meFront) me else mate

    Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text(tr("和%s的配合", name(mate)), style = Night.text(18.sp, FontWeight.Bold))
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.Top) {
            CardsFormationBlock(Modifier.weight(1f), tr("左右站"), sb, "left_xy", "right_xy", meLeft,
                tr("%s多在左边（%d%%）", name(leftOne), Math.round(sb.jObj("left_share").jNum(leftOne) ?: 0.0).toInt()), side, me, mate, ::mark)
            CardsFormationBlock(Modifier.weight(1f), tr("前后站"), fb, "front_xy", "back_xy", meFront,
                tr("%s多在前面（%d%%）", name(frontOne), Math.round(fb.jObj("front_share").jNum(frontOne) ?: 0.0).toInt()), side, me, mate, ::mark)
        }
        Text(tr("圆点是这种站位下两个人各自的平均位置；剩下 %d%% 的时间在换位。", Math.round(pair.jObj("formation_pct").jNum("transition") ?: 0.0).toInt()),
            style = Night.text(12.sp, color = Night.secondary))
        Column {
            val parts = gap?.split("_")
            if (parts != null && parts.size == 2) {
                CardsStat(tr("最大的空当"), tr("%s · 离人 %s 米", cardsZone(parts[0], parts[1]), Fmt.num(pair.jObj("open_court").jNum("mean_gap_m"), 1)))
            }
            CardsStat(tr("轮转"), tr("%d 次", swaps), last = cover.isEmpty())
            if (cover.isNotEmpty()) CardsStat(tr("各自覆盖"), cover, last = true)
        }
    }
}

@Composable
private fun CardsFormationBlock(modifier: Modifier, title: String, f: JSONObject?, a: String, b: String, meFirst: Boolean, note: String,
                            side: String, me: String, mate: String, mark: (String) -> String) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(title, style = Night.text(14.sp, FontWeight.SemiBold), modifier = Modifier.weight(1f))
            Text("${Math.round(f.jNum("pct") ?: 0.0)}", style = Night.num(20.sp).copy(color = Night.text))
            Spacer(Modifier.width(3.dp))
            Text("%", style = Night.text(12.sp, color = Night.secondary))
        }
        val pa = cardsXY(f?.opt(a)); val pb = cardsXY(f?.opt(b))
        if (pa != null && pb != null) {
            CardsFormationCourt(side, listOf(Triple(pa, mark(if (meFirst) me else mate), meFirst), Triple(pb, mark(if (meFirst) mate else me), !meFirst)),
                Night.side(side))
        } else {
            Box(Modifier.fillMaxWidth().aspectRatio(1f / CardsGeom.halfAspect).clip(RoundedCornerShape(10.dp)).background(Night.court),
                contentAlignment = Alignment.Center) {
                Text(tr("没有这样站过"), style = Night.text(12.sp, color = Night.secondary))
            }
        }
        Text(note, style = Night.text(12.sp, color = Night.secondary), maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(tr("两人相距 %s 米", Fmt.num(f.jNum("spacing_m"), 1)), style = Night.text(12.sp, color = Night.secondary))
    }
}

/** Older results without spots.json's pairs: both heat maps on one half court (together). */
@Composable
private fun CardsTogether(pair: JSONObject, me: String, name: (String) -> String) {
    val side = pair.jStr("side") ?: "near"
    val ids = pair.jList("ids").mapNotNull(::jStr)
    val mate = ids.firstOrNull { it != me } ?: ""
    val heats = pair.jObj("position").jList("heatmap")
    val mine = Night.side(side); val other = Night.text
    val layers = ids.indices.mapNotNull { i -> if (i < heats.size) (heats[i] as? JSONObject) to (if (ids[i] == me) mine else other) else null }
    val gap = cardsBiggestGap(pair)
    val swaps = cardsSwaps(pair)
    val coverText = cardsCover(pair, ids, name)
    fun pct(v: Double?) = v?.let { "${Math.round(it)}%" } ?: "—"
    Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text(tr("和%s的配合", name(mate)), style = Night.text(18.sp, FontWeight.Bold))
        Row(horizontalArrangement = Arrangement.spacedBy(18.dp), verticalAlignment = Alignment.Top) {
            CardsHalfCourt(side, layers, gap, 168.dp)
            Column(Modifier.padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                CardsLegend(mine, name(me))
                CardsLegend(other, name(mate))
                val parts = gap?.split("_")
                if (parts != null && parts.size == 2) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Canvas(Modifier.padding(top = 4.dp).size(10.dp)) {
                            drawRect(Night.red, Offset.Zero, Size(size.width, size.height),
                                style = Stroke(1.5.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 2.dp.toPx()))))
                        }
                        Text(tr("最大的空当常在%s，离最近的人平均 %s 米", cardsZone(parts[0], parts[1]), Fmt.num(pair.jObj("open_court").jNum("mean_gap_m"), 1)),
                            style = Night.text(13.sp, color = Night.red))
                    }
                }
            }
        }
        Column {
            CardsStat(tr("前后站位的时间"), pct(pair.jObj("formation_pct").jNum("front_back")))
            CardsStat(tr("左右站位的时间"), pct(pair.jObj("formation_pct").jNum("side_by_side")))
            CardsStat(tr("两人间距"), tr("%s 米", Fmt.num(pair.jObj("spacing_m").jNum("mean"), 1)))
            CardsStat(tr("轮转"), tr("%d 次", swaps), last = coverText.isEmpty())
            if (coverText.isNotEmpty()) CardsStat(tr("各自覆盖"), coverText, last = true)
        }
    }
}

@Composable
private fun CardsLegend(c: Color, t: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(10.dp).clip(CircleShape).background(c))
        Text(t, style = Night.text(13.sp), maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun CardsStat(label: String, value: String, last: Boolean = false) {
    Column {
        Row(Modifier.fillMaxWidth().defaultMinSize(minHeight = 44.dp).semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically) {
            Text(label, style = Night.text(15.sp), modifier = Modifier.weight(1f))
            Spacer(Modifier.width(8.dp))
            Text(value, style = Night.num(16.sp).copy(color = Night.text), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (!last) Box(Modifier.fillMaxWidth().height(1.dp).background(Night.line))
    }
}
