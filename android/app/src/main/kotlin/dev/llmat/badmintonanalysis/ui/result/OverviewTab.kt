package dev.llmat.badmintonanalysis.ui.result

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.ui.Fmt
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.NightOutlineButton
import dev.llmat.badmintonanalysis.ui.NightStat
import dev.llmat.badmintonanalysis.ui.nightCard
import dev.llmat.badmintonanalysis.ui.tr
import org.json.JSONObject
import kotlin.math.roundToInt

/** 概览 (NightResultView.swift NightOverview): the score, three numbers, each player's movement, points won and lost, names. */
@Composable
fun OverviewTab(model: ResultModel, table: RallyTable?, label: () -> Unit, names: () -> Unit) {
    val who = model.names()
    fun name(id: String) = who[id] ?: L10n.player(id)
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (table != null && table.total > 0) Score(model, table, ::name, label)
        val mv = model.movement
        if (mv != null) {
            Kpis(mv, table)
            Movement(mv, ::name)
        } else if (model.file("movement.json") == null) {
            WaitingNote()
        }
        if (table != null && table.players.isNotEmpty() && table.judged > 0) Points(table, ::name)
        val players = mv?.optJSONArray("players")
        if (players != null && players.length() > 0) {
            val list = (0 until players.length()).map { name(players.getJSONObject(it).optString("id", "?")) }
            Row(Modifier.nightCard(16.dp, 20.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(tr("球员名字"), style = Night.text(16.sp, FontWeight.SemiBold))
                    Text(L10n.list(list), style = Night.text(13.sp, color = Night.secondary), maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Spacer(Modifier.width(4.dp))
                NightOutlineButton(tr("改名字"), onClick = names)
            }
        }
    }
}

@Composable
private fun Score(model: ResultModel, t: RallyTable, name: (String) -> String, label: () -> Unit) {
    val clashN = model.serveClashes(t).size
    fun sideNames(side: String) = t.players.filter { it.side == side }.map { name(it.id) }
    Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SideBlock(tr("近端"), sideNames("near"), Night.near, true, Modifier.weight(1f))
            Row {
                Text("${t.sides["near"] ?: 0}", style = Night.num(44.sp).copy(color = Night.near))
                Text(" : ", style = Night.num(44.sp).copy(color = Night.dim))
                Text("${t.sides["far"] ?: 0}", style = Night.num(44.sp).copy(color = Night.far))
            }
            SideBlock(tr("远端"), sideNames("far"), Night.far, false, Modifier.weight(1f))
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(Night.line))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(if (t.judged < t.total) tr("%d 个回合里判出 %d 个", t.total, t.judged) else tr("%d 个回合都判出来了", t.total),
                style = Night.text(13.sp, color = Night.secondary), modifier = Modifier.weight(1f))
            when {
                t.judged < t.total -> LinkButton(tr("补标剩下的 %d 个", t.total - t.judged), Night.tint, label)
                clashN > 0 -> LinkButton(tr("%d 个和发球对不上", clashN), Night.red, label)
                else -> LinkButton(tr("改判"), Night.tint, label)
            }
        }
    }
}

@Composable
private fun LinkButton(text: String, color: Color, onClick: () -> Unit) {
    Box(Modifier.defaultMinSize(minHeight = 44.dp).clip(CircleShape).clickable(onClick = onClick).padding(horizontal = 4.dp), contentAlignment = Alignment.Center) {
        Text(text, style = Night.text(14.sp, FontWeight.SemiBold, color))
    }
}

@Composable
private fun SideBlock(title: String, names: List<String>, color: Color, leading: Boolean, modifier: Modifier) {
    Column(modifier, horizontalAlignment = if (leading) Alignment.Start else Alignment.End, verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Text(title, style = Night.text(12.sp, FontWeight.SemiBold, color))
        names.forEach { Text(it, style = Night.text(15.sp, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis) }
    }
}

@Composable
private fun Kpis(mv: JSONObject, table: RallyTable?) {
    val longest = table?.rows?.filter { !it.deadBall }?.maxOfOrNull { it.hits } ?: 0
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        val m = Modifier.weight(1f)
        NightStat("${table?.total ?: (mv.optJSONArray("rallies")?.length() ?: 0)}", tr("回合"), m.nightCard(14.dp, 20.dp))
        if (longest > 0) NightStat("$longest", tr("最长回合"), m.nightCard(14.dp, 20.dp), unit = tr("拍"))
        NightStat(Fmt.clock(mv.optDouble("in_play_s", 0.0).let { if (it.isNaN()) 0.0 else it }), tr("真正在打"), m.nightCard(14.dp, 20.dp))
    }
}

private fun JSONObject.dbl(k: String): Double? = optDouble(k).takeIf { !it.isNaN() }

@Composable
private fun Movement(mv: JSONObject, name: (String) -> String) {
    val a = mv.optJSONArray("players") ?: return
    val players = (0 until a.length()).map { a.getJSONObject(it) }
    val most = maxOf(1.0, players.mapNotNull { it.dbl("distance_m") }.maxOrNull() ?: 1.0)
    Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Text(tr("跑动"), style = Night.text(18.sp, FontWeight.Bold))
        players.forEach { p ->
            val id = p.optString("id", "?")
            val d = p.dbl("distance_m") ?: 0.0
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(verticalAlignment = Alignment.Bottom) {
                    Text(name(id), style = Night.text(15.sp, FontWeight.SemiBold), modifier = Modifier.weight(1f))
                    Text("${d.roundToInt()}", style = Night.num(20.sp).copy(color = Night.text))
                    Text(tr("米"), style = Night.text(12.sp, FontWeight.SemiBold, Night.secondary), modifier = Modifier.padding(start = 2.dp, bottom = 2.dp))
                }
                Box(Modifier.fillMaxWidth().height(8.dp).clip(CircleShape).background(Night.track)) {
                    Box(Modifier.fillMaxWidth((d / most).toFloat().coerceIn(0.03f, 1f)).height(8.dp).clip(CircleShape).background(Night.side(p.optString("side"))))
                }
                Text(tr("平均 %s 米/秒 · 最快 %s 米/秒", Fmt.num(p.dbl("mean_speed_mps"), 1), Fmt.num(p.dbl("max_speed_mps"), 1)),
                    style = Night.text(12.sp, color = Night.secondary))
            }
        }
    }
}

@Composable
private fun Points(t: RallyTable, name: (String) -> String) {
    Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(tr("得失分"), style = Night.text(18.sp, FontWeight.Bold), modifier = Modifier.padding(bottom = 8.dp))
        Row(Modifier.defaultMinSize(minHeight = 28.dp), verticalAlignment = Alignment.CenterVertically) {
            Spacer(Modifier.weight(1.3f))
            listOf(tr("制胜球"), tr("主动失误"), tr("受迫失误")).forEach {
                Text(it, style = Night.text(12.sp, color = Night.secondary), textAlign = TextAlign.End, modifier = Modifier.weight(1f).padding(start = 8.dp))
            }
        }
        t.players.forEach { p ->
            Box(Modifier.fillMaxWidth().height(1.dp).background(Night.line))
            Row(Modifier.defaultMinSize(minHeight = 44.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1.3f), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(8.dp).clip(CircleShape).background(Night.side(p.side)))
                    Spacer(Modifier.width(8.dp))
                    Text(name(p.id), style = Night.text(15.sp, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Cell(p.winners, Night.text)
                Cell(p.unforced, if (p.unforced >= 3) Night.red else Night.text)
                Cell(p.forced, Night.text)
            }
        }
        Text(tr("只算判出谁赢的 %d 个回合。", t.judged), style = Night.text(12.sp, color = Night.secondary), modifier = Modifier.padding(top = 8.dp))
    }
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.Cell(n: Int, color: Color) {
    Text(if (n == 0) "—" else "$n", style = Night.num(18.sp).copy(color = if (n == 0) Night.dim else color), textAlign = TextAlign.End,
        modifier = Modifier.weight(1f))
}
