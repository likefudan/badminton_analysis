package dev.llmat.badmintonanalysis.ui.result

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.ui.Fmt
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.NightOutlineButton
import dev.llmat.badmintonanalysis.ui.tr
import kotlin.math.roundToInt

/** A cell of the rally-video timeline: from `start` (1 s before the rally, in the video) to the next cell. */
data class TimelineSpan(val n: Int, val hits: Int, val start: Double, val color: Color)

/** A rally on the whole-recording timeline; `row` is its index in the table's rows. */
data class FullSpan(val row: Int, val n: Int, val hits: Int, val start: Double, val end: Double, val color: Color, val edited: Boolean)

@Composable
internal fun LegendDot(c: Color, t: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(8.dp).clip(CircleShape).background(c))
        Spacer(Modifier.width(5.dp))
        Text(t, style = Night.text(12.sp, color = Night.secondary), maxLines = 1)
    }
}

/** The playhead: a small round head on a line, so it looks draggable. */
@Composable
private fun Playhead(height: Dp, big: Boolean = false) {
    Column(Modifier.width(16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        val s = if (big) 1.12f else 1f
        Box(Modifier.size(12.dp * s).shadow(2.dp, CircleShape).background(Color.White, CircleShape))
        Box(Modifier.width(3.dp).height(height - 12.dp).shadow(2.dp, CircleShape).background(Color.White, CircleShape))
    }
}

/**
 * The timeline under the video when it is the rally video (NightRallyTimeline.swift RallyTimeline): one cell per rally
 * (from its start to the next one's, coloured by who won), a line where the video is. Tap a cell to jump to its start;
 * drag left or right to go anywhere. The cell being played is taller with a white edge.
 */
@Composable
fun RallyTimeline(spans: List<TimelineSpan>, player: ResultPlayer, fallbackDuration: Double, modifier: Modifier = Modifier) {
    val clock = rememberPlayerClock(player)
    var drag by remember { mutableStateOf<Double?>(null) }
    var wasPlaying by remember { mutableStateOf(false) }
    val barH = 28.dp
    val touchH = 48.dp
    val duration = maxOf(1.0, if (clock.duration > 0) clock.duration else fallbackDuration)
    val now = minOf(duration, maxOf(0.0, drag ?: clock.time))
    val current = spans.indexOfLast { it.start <= now + 0.05 }.takeIf { it >= 0 } ?: (if (spans.isEmpty()) null else 0)
    fun range(i: Int): Pair<Double, Double> {
        val a = if (i == 0) 0.0 else minOf(duration, spans[i].start)
        val b = if (i + 1 < spans.size) minOf(duration, spans[i + 1].start) else duration
        return a to maxOf(a, b)
    }
    val status = run {
        val at = "${Fmt.clock(now)} / ${Fmt.clock(duration)}"
        if (current == null) "" to at else tr("回合 %d · %d 拍", spans[current].n, spans[current].hits) to at
    }
    val st by rememberUpdatedState(Triple(spans, duration, drag))

    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        BoxWithConstraints(
            Modifier.fillMaxWidth().height(touchH)
                .semantics { contentDescription = tr("回合时间条"); stateDescription = if (status.first.isEmpty()) status.second else status.first + (if (dev.llmat.badmintonanalysis.ui.L10n.lang == "en") ", " else "，") + status.second }
                .pointerInput(player) {
                    detectTapGestures { p ->
                        val (sp, d, _) = st
                        val t = (p.x / size.width).coerceIn(0f, 1f) * d
                        val hit = sp.indexOfLast { it.start <= t }.coerceAtLeast(0)
                        val to = if (sp.isEmpty()) t else (if (hit == 0) 0.0 else minOf(d, sp[hit].start))
                        clock.time = to
                        player.seek(to, exact = true)
                        player.play()
                    }
                }
                .pointerInput(player) {
                    fun at(x: Float) = (x / size.width).coerceIn(0f, 1f) * st.second
                    detectHorizontalDragGestures(
                        onDragStart = { o -> wasPlaying = player.isPlaying; player.pause(); drag = at(o.x); player.seek(at(o.x), exact = false) },
                        onDragEnd = { st.third?.let { t -> clock.time = t; player.seek(t, exact = true) }; drag = null; if (wasPlaying) player.play() },
                        onDragCancel = { drag = null; if (wasPlaying) player.play() },
                    ) { change, _ -> change.consume(); val t = at(change.position.x); drag = t; player.seek(t, exact = false) }
                },
        ) {
            val w = maxWidth
            val wv = w.value.toDouble().coerceAtLeast(1.0)
            spans.indices.forEach { i ->
                val (a, b) = range(i)
                val x = (a / duration * wv)
                val cw = maxOf(2.0, (b - a) / duration * wv - 1.5)
                val on = current == i
                val h = if (on) barH + 8.dp else barH - 4.dp
                Box(
                    Modifier.offset(x = minOf(x, wv - cw).dp, y = (touchH - h) / 2).width(cw.dp).height(h)
                        .clip(RoundedCornerShape(3.dp)).background(spans[i].color)
                        .let { if (on) it.border(2.dp, Night.text, RoundedCornerShape(3.dp)) else it },
                )
            }
            Box(Modifier.offset(x = (now / duration * wv).dp - 8.dp)) { Playhead(touchH, big = drag != null) }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(status.first, style = Night.text(13.sp, FontWeight.SemiBold), maxLines = 1)
            Text(status.second, style = Night.text(12.sp, color = Night.secondary).copy(fontFeatureSettings = "tnum"), maxLines = 1)
            Spacer(Modifier.weight(1f))
            LegendDot(Night.near, tr("近端赢"))
            LegendDot(Night.far, tr("远端赢"))
        }
    }
}

/**
 * The timeline when the main video is the whole recording (NightRallyTimeline.swift FullTimeline): a thin bar over the
 * whole recording (the white box is the part shown below) and a minute around the playhead where every rally is drawn
 * from its start to its end, gaps left dark. Tap a rally to jump to its start; drag to move through the video; under
 * it, the rally the playhead is in with 调整起止, or 这里漏了一个回合 between rallies.
 */
@Composable
fun FullTimeline(
    spans: List<FullSpan>, player: ResultPlayer, fallbackDuration: Double,
    adjust: (Int) -> Unit, missed: (Double, Double, Double) -> Unit, modifier: Modifier = Modifier,
) {
    val clock = rememberPlayerClock(player)
    var drag by remember { mutableStateOf<Double?>(null) }
    var dragFrom by remember { mutableStateOf<Double?>(null) }
    var wasPlaying by remember { mutableStateOf(false) }
    val window = 60.0
    val zoomH = 56.dp
    val duration = maxOf(1.0, if (clock.duration > 0) clock.duration else fallbackDuration)
    val now = minOf(duration, maxOf(0.0, drag ?: clock.time))
    val shown = run {
        val w = minOf(window, duration)
        val a = minOf(maxOf(0.0, now - w / 2), duration - w)
        a to a + w
    }
    val current = spans.indexOfFirst { it.start - 0.3 <= now && now <= it.end + 0.05 }.takeIf { it >= 0 }
    val st by rememberUpdatedState(listOf(duration, now, shown.first, shown.second))
    val sp by rememberUpdatedState(spans)

    fun seek(t: Double, exact: Boolean) = player.seek(minOf(st[0], maxOf(0.0, t)), exact)
    fun go(t: Double) {
        val to = minOf(st[0], maxOf(0.0, t))
        clock.time = to
        seek(to, true)
        player.play()
    }
    fun endDrag() {
        val t = drag ?: return
        clock.time = t
        seek(t, true)
        drag = null
        dragFrom = null
        if (wasPlaying) player.play()
    }
    fun step(d: Int) {
        val s = sp
        if (s.isEmpty()) return
        val n = st[1]
        if (d > 0) {
            s.firstOrNull { it.start - 0.5 > n + 0.3 }?.let { go(it.start - 0.5) }
        } else {
            val before = s.filter { it.start - 0.5 < n - 1 }
            val cur = s.indexOfFirst { it.start - 0.3 <= n && n <= it.end + 0.05 }.takeIf { it >= 0 }
            val i = cur?.takeIf { n - s[it].start > 2 }
            when {
                i != null -> go(s[i].start - 0.5)
                before.size >= 2 -> go(before[before.size - 2].start - 0.5)
                before.isNotEmpty() -> go(before.last().start - 0.5)
            }
        }
    }

    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        // the whole recording
        BoxWithConstraints(
            Modifier.fillMaxWidth().height(24.dp)
                .semantics { contentDescription = tr("整段录像"); stateDescription = Fmt.clock(now) }
                .pointerInput(player) {
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        fun at(x: Float) = (x / size.width).coerceIn(0f, 1f).toDouble() * st[0]
                        wasPlaying = player.isPlaying; player.pause()
                        drag = at(down.position.x); seek(at(down.position.x), false)
                        while (true) {
                            val ev = awaitPointerEvent()
                            val c = ev.changes.firstOrNull { it.id == down.id } ?: break
                            if (!c.pressed) break
                            c.consume()
                            val t = at(c.position.x)
                            drag = t; seek(t, false)
                        }
                        endDrag()
                    }
                },
        ) {
            val wv = maxWidth.value.toDouble().coerceAtLeast(1.0)
            Box(Modifier.offset(y = 7.dp).fillMaxWidth().height(10.dp).clip(RoundedCornerShape(3.dp)).background(Night.track))
            spans.forEach { s ->
                Box(Modifier.offset(x = (s.start / duration * wv).dp, y = 7.dp).width(maxOf(1.5, (s.end - s.start) / duration * wv).dp).height(10.dp).background(s.color))
            }
            val (a, b) = shown
            Box(Modifier.offset(x = (a / duration * wv).dp, y = 4.dp).width(maxOf(6.0, (b - a) / duration * wv).dp).height(16.dp)
                .border(1.5.dp, Night.text, RoundedCornerShape(4.dp)))
        }
        // the minute around the playhead
        BoxWithConstraints(
            Modifier.fillMaxWidth().height(zoomH)
                .semantics { contentDescription = tr("回合时间条") }
                .pointerInput(player) {
                    detectTapGestures { p ->
                        val a = st[2]; val b = st[3]
                        val t = a + (p.x / size.width) * (b - a)
                        val i = sp.indexOfFirst { it.start <= t && t <= it.end }
                        if (i >= 0) go(sp[i].start - 0.5) else go(t)
                    }
                }
                .pointerInput(player) {
                    var dx = 0f
                    detectHorizontalDragGestures(
                        onDragStart = { dx = 0f; dragFrom = st[1]; wasPlaying = player.isPlaying; player.pause() },
                        onDragEnd = { endDrag() },
                        onDragCancel = { endDrag() },
                    ) { change, amount ->
                        change.consume()
                        dx += amount
                        // drag the minute like a film strip: to the left goes on in the video
                        val t = minOf(st[0], maxOf(0.0, (dragFrom ?: st[1]) - dx / size.width * (st[3] - st[2])))
                        drag = t
                        seek(t, false)
                    }
                },
        ) {
            val wv = maxWidth.value.toDouble().coerceAtLeast(1.0)
            val (a, b) = shown
            fun x(t: Double) = (t - a) / (b - a) * wv
            Box(Modifier.offset(y = 8.dp).fillMaxWidth().height(zoomH - 16.dp).clip(RoundedCornerShape(6.dp)).background(Night.surface))
            spans.indices.filter { spans[it].end > a && spans[it].start < b }.forEach { i ->
                val s = spans[i]
                val on = current == i
                val x0 = maxOf(0.0, x(s.start)); val x1 = minOf(wv, x(s.end))
                val h = if (on) zoomH else zoomH - 20.dp
                val shape = RoundedCornerShape(5.dp)
                Box(
                    Modifier.offset(x = x0.dp, y = (zoomH - h) / 2).width(maxOf(3.0, x1 - x0).dp).height(h)
                        .clip(shape).background(s.color).let { if (on) it.border(2.dp, Night.text, shape) else it },
                    contentAlignment = Alignment.Center,
                ) {
                    if (x1 - x0 > 22) Text("${s.n}", style = Night.text(11.sp, FontWeight.SemiBold, Night.onSide), maxLines = 1)
                    if (s.edited && x1 - x0 > 14) {
                        Icon(Icons.Filled.Edit, null, tint = Night.onSide, modifier = Modifier.align(Alignment.TopEnd).padding(3.dp).size(9.dp))
                    }
                }
            }
            Box(Modifier.offset(x = x(now).dp - 8.dp, y = (-4).dp)) { Playhead(zoomH + 4.dp, big = drag != null) }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            val small = Night.text(11.sp, color = Night.dim).copy(fontFeatureSettings = "tnum")
            Text(Fmt.clock(shown.first), style = small, maxLines = 1)
            Spacer(Modifier.weight(1f))
            Text(tr("前后一分钟 · 深色是不在回合里"), style = small, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Spacer(Modifier.weight(1f))
            Text(Fmt.clock(shown.second), style = small, maxLines = 1)
        }
        // under the bars
        val statusText = if (current != null) {
            val s = spans[current]
            tr("回合 %d · %d 拍", s.n, s.hits) to tr("%s 到 %s · %d 秒", Fmt.clockTenths(s.start), Fmt.clockTenths(s.end), (s.end - s.start).roundToInt())
        } else tr("不在回合里") to "${Fmt.clock(now)} / ${Fmt.clock(duration)}"
        Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(statusText.first, style = Night.text(15.sp, FontWeight.Bold), maxLines = 1)
                    Text(statusText.second, style = Night.text(12.sp, color = Night.secondary).copy(fontFeatureSettings = "tnum"), maxLines = 1)
                }
                Spacer(Modifier.width(4.dp))
                if (current != null) {
                    NightOutlineButton(tr("调整起止")) { player.pause(); adjust(spans[current].row) }
                } else {
                    NightOutlineButton(tr("这里漏了一个回合")) {
                        player.pause()
                        val lo = spans.lastOrNull { it.end <= now }?.end ?: 0.0
                        val hi = spans.firstOrNull { it.start >= now }?.start ?: duration
                        missed(now, lo, hi)
                    }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                StepButton(tr("‹ 上一个回合"), Modifier.weight(1f)) { step(-1) }
                StepButton(tr("下一个回合 ›"), Modifier.weight(1f)) { step(1) }
            }
        }
    }
}

@Composable
private fun StepButton(title: String, modifier: Modifier, onClick: () -> Unit) {
    Box(
        modifier.heightIn(min = 44.dp).clip(RoundedCornerShape(14.dp)).background(Night.surface).clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) { Text(title, style = Night.text(13.sp, color = Night.soft), maxLines = 1) }
}
