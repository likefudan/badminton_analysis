package dev.llmat.badmintonanalysis.ui.result

import android.media.MediaMetadataRetriever
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.jobs.Job
import dev.llmat.badmintonanalysis.ui.Fmt
import dev.llmat.badmintonanalysis.ui.Nav
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.NightOutlineButton
import dev.llmat.badmintonanalysis.ui.Screen
import dev.llmat.badmintonanalysis.ui.nightCard
import dev.llmat.badmintonanalysis.ui.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.roundToLong

/** Which rally the 调整起止 page opens on, or a gap where a rally was missed (RallyEditView.swift RallyEditStart). */
data class RallyEditStart(
    val n: Int?, val startS: Double, val endS: Double, val programStartS: Double? = null, val programEndS: Double? = null,
    val editId: String? = null, val winner: String? = null, val lastFrame: Int? = null,
) {
    companion object {
        fun row(r: RallyTable.Row) = RallyEditStart(
            n = r.n.takeIf { it > 0 }, startS = r.startS, endS = r.endS,
            programStartS = if (r.programFound) r.programStartS else null, programEndS = if (r.programFound) r.programEndS else null,
            editId = r.editId, winner = r.labelWinner, lastFrame = if (r.raw == null) null else r.lastFrame,
        )

        /** A rally the program missed, around `at` and between the rallies on either side (in a short gap it still fits). */
        fun missed(at: Double, lo: Double, hi: Double): RallyEditStart {
            val a = minOf(maxOf(lo + 0.2, at - 3), maxOf(lo, hi - 1.2))
            val b = minOf(hi - 0.2, maxOf(a + 2, at + 7))
            return RallyEditStart(null, a, minOf(maxOf(a + 1, b), maxOf(hi, a + 1)))
        }

        fun of(model: ResultModel, s: Screen.RallyEdit): RallyEditStart {
            if (s.rowStartS != null) model.table?.rows?.firstOrNull { abs(it.startS - s.rowStartS) < 0.01 }?.let { return row(it) }
            val at = s.missedAtS ?: s.rowStartS ?: 0.0
            return missed(at, s.afterS ?: maxOf(0.0, at - 10), s.beforeS ?: (at + 30))
        }
    }
}

/**
 * 调整起止 (RallyEditView.swift): a rally's start and end on the whole recording. The two handles on the strip (and
 * 早/晚 0.5 秒) move them; the picture stops where the handle is. The strip is the rally with 10 s either side; the
 * rallies before and after are hatched and the span cannot run into them. Small ticks are the hits found; the dashed
 * line is the program's start.
 */
@Composable
fun RallyEditPage(model: ResultModel, s: Screen.RallyEdit, nav: Nav) {
    val start = remember(s) { RallyEditStart.of(model, s) }
    val player = rememberResultPlayer(model.file(ResultModel.FULL))
    var a by remember { mutableDoubleStateOf(start.startS) }
    var b by remember { mutableDoubleStateOf(start.endS) }
    var ready by remember { mutableStateOf(false) }
    var showing by remember { mutableStateOf("开始") }
    val thumbs = remember { mutableStateListOf<ImageBitmap?>().apply { repeat(8) { add(null) } } }
    // worked out once when the page opens (model.table builds the whole table on every read)
    var length by remember { mutableDoubleStateOf(1.0) }
    var limits by remember { mutableStateOf(0.0 to 1.0) }
    var allHits by remember { mutableStateOf(listOf<Double>()) }
    val minLen = 1.0
    val stripH = 56.dp

    fun window(): Pair<Double, Double> {
        val (lo, hi) = limits
        return maxOf(0.0, minOf(start.startS, a) - 10, lo - 3) to minOf(length, maxOf(start.endS, b) + 10, hi + 3)
    }
    fun show(t: Double, which: String, exact: Boolean = true) {
        val p = player ?: return
        p.clearStop()
        showing = which
        p.pause()
        p.seek(maxOf(0.0, t), exact)
    }
    fun play(from: Double, to: Double) {
        val p = player ?: return
        p.stopAt(to)
        p.seek(maxOf(0.0, from), exact = true)
        p.play()
    }
    fun move(isStart: Boolean, d: Double) {
        val (lo, hi) = limits
        if (isStart) { a = minOf(b - minLen, maxOf(lo, a + d)); show(a, "开始") } else { b = maxOf(a + minLen, minOf(hi, b + d)); show(b, "结束") }
    }

    LaunchedEffect(player) {
        model.pauseAll()
        val p = player
        if (p != null) for (i in 0 until 30) { if (p.durationS > 0) break; delay(100) }
        length = p?.durationS?.takeIf { it > 0 } ?: model.job?.meta?.get("duration")
            ?: model.movement?.optDouble("duration_s")?.takeIf { !it.isNaN() } ?: maxOf(b + 10, 1.0)
        // where the span may go: from the end of the rally before to the start of the one after
        fun isThis(r: RallyTable.Row) = if (start.editId != null) r.editId == start.editId
            else abs(r.startS - start.startS) < 0.01 && abs(r.endS - start.endS) < 0.01
        val rows = (model.table?.rows ?: emptyList()).filter { !it.deadBall && !isThis(it) }
        val lo = rows.filter { it.endS <= start.startS + 0.01 }.maxOfOrNull { it.endS } ?: 0.0
        val hi = rows.filter { it.startS >= start.endS - 0.01 }.minOfOrNull { it.startS } ?: length
        limits = lo to maxOf(lo + minLen, hi)
        allHits = model.hitTimes
        ready = true
        show(a, "开始")
        // eight pictures across the strip
        val f = model.file(ResultModel.FULL) ?: return@LaunchedEffect
        val (w0, w1) = window()
        withContext(Dispatchers.IO) {
            val mmr = MediaMetadataRetriever()
            try {
                mmr.setDataSource(f.path)
                for (i in 0 until thumbs.size) {
                    val t = w0 + (i + 0.5) / thumbs.size * (w1 - w0)
                    val bmp = runCatching { mmr.getScaledFrameAtTime((t * 1e6).toLong(), MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 200, 112) }.getOrNull()
                    if (bmp != null) withContext(Dispatchers.Main) { thumbs[i] = bmp.asImageBitmap() }
                }
            } catch (_: Exception) {
            } finally { mmr.release() }
        }
    }
    DisposableEffect(player) { onDispose { player?.clearStop(); player?.pause() } }

    val changed = abs(a - start.startS) > 0.01 || abs(b - start.endS) > 0.01
    val hitsIn = allHits.count { it in a..b }

    Column(Modifier.fillMaxSize().background(Night.bg).statusBarsPadding().navigationBarsPadding()) {
        ResultTopBar(
            start.n?.let { tr("调整回合 %d", it) } ?: tr("加一个回合"), onBack = { nav.pop() },
            action = tr("保存"), actionEnabled = changed || (start.editId == null && start.lastFrame == null),
        ) {
            model.saveEdit(Job.RallyEdit(start.editId ?: UUID.randomUUID().toString(), (a * 100).roundToLong() / 100.0, (b * 100).roundToLong() / 100.0,
                start.winner, start.programStartS, start.programEndS))
            nav.pop()
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 30.dp)) {
            if (player != null) {
                Box {
                    ResultVideoView(player)
                    Text(
                        if (showing == "开始") tr("画面：开始 %s", Fmt.clockTenths(a)) else tr("画面：结束 %s", Fmt.clockTenths(b)),
                        style = Night.text(12.sp, color = Night.soft),
                        modifier = Modifier.padding(10.dp).clip(CircleShape).background(Night.bg.copy(alpha = 0.72f)).padding(horizontal = 9.dp, vertical = 4.dp),
                    )
                }
            }
            if (ready) {
                val (w0, w1) = window()
                Strip(
                    w0 to w1, limits, a, b, start.programStartS, allHits, thumbs, stripH,
                    moveStart = { t, exact -> a = minOf(b - minLen, maxOf(limits.first, t)); show(a, "开始", exact) },
                    moveEnd = { t, exact -> b = maxOf(a + minLen, minOf(limits.second, t)); show(b, "结束", exact) },
                    modifier = Modifier.padding(horizontal = 16.dp).padding(top = 16.dp),
                )
                Row(Modifier.padding(horizontal = 16.dp).padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    val small = Night.text(11.sp, color = Night.dim).copy(fontFeatureSettings = "tnum")
                    Text(Fmt.clock(w0), style = small)
                    Spacer(Modifier.weight(1f))
                    if (start.programStartS != null) Text(tr("虚线：程序原来的开始"), style = small)
                    Spacer(Modifier.weight(1f))
                    Text(Fmt.clock(w1), style = small)
                }
                Row(Modifier.padding(horizontal = 16.dp).padding(top = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    EndCard(tr("开始"), a, start.programStartS, Modifier.weight(1f)) { move(true, it) }
                    EndCard(tr("结束"), b, start.programEndS, Modifier.weight(1f)) { move(false, it) }
                }
                Row(Modifier.padding(horizontal = 16.dp).padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    NightOutlineButton(tr("从开始放"), Modifier.weight(1f), height = 48.dp) { play(a, b) }
                    NightOutlineButton(tr("放结束前 3 秒"), Modifier.weight(1f), height = 48.dp) { play(maxOf(a, b - 3), b + 1) }
                }
                val note = tr("拖两边的把手，或点「早/晚 0.5 秒」，画面停在把手的位置。下面的小竖线是认到的击球，这一段里有 %d 拍。", hitsIn) +
                    (if (hitsIn == 0) tr("这一段里没认到击球，保存后会记下来当标注，但统计里没有这个回合。") else tr("保存后这一分的拍数、谁赢和跑动按新起止重算。"))
                Text(note, style = Night.text(13.sp, color = Night.secondary), modifier = Modifier.padding(horizontal = 16.dp).padding(top = 14.dp))
                if (start.editId != null) {
                    ResultPlainButton(tr("还原成程序切的"), Modifier.padding(horizontal = 16.dp).padding(top = 12.dp), size = 14, minHeight = 46, radius = 14) {
                        model.undoEdit(start.editId)
                        nav.pop()
                    }
                }
                if (start.lastFrame != null) {
                    ResultPlainButton(tr("这一段不是回合"), Modifier.padding(horizontal = 16.dp).padding(top = 10.dp), color = Night.red, size = 14, minHeight = 46, radius = 14) {
                        model.table?.rows?.firstOrNull { (it.editId != null && it.editId == start.editId) || it.lastFrame == start.lastFrame }?.let { model.setWinner(it, "none") }
                        nav.pop()
                    }
                }
            }
        }
    }
}

@Composable
private fun Strip(
    window: Pair<Double, Double>, limits: Pair<Double, Double>, a: Double, b: Double, programStart: Double?, allHits: List<Double>,
    thumbs: List<ImageBitmap?>, stripH: androidx.compose.ui.unit.Dp,
    moveStart: (Double, Boolean) -> Unit, moveEnd: (Double, Boolean) -> Unit, modifier: Modifier,
) {
    val density = LocalDensity.current
    val st by rememberUpdatedState(listOf(window.first, window.second, a, b))
    val ms by rememberUpdatedState(moveStart)
    val me by rememberUpdatedState(moveEnd)
    BoxWithConstraints(
        modifier.fillMaxWidth().height(stripH + 30.dp)
            .pointerInput(Unit) {
                var grab: Boolean? = null    // dragging the start (true) or the end
                val reach = with(density) { 30.dp.toPx() }
                fun t(px: Float) = st[0] + (px / size.width) * maxOf(0.1, st[1] - st[0])
                fun x(t: Double) = ((t - st[0]) / maxOf(0.1, st[1] - st[0]) * size.width).toFloat()
                detectHorizontalDragGestures(
                    onDragStart = { o ->
                        val da = abs(o.x - (x(st[2]) - with(density) { 8.dp.toPx() }))
                        val db = abs(o.x - (x(st[3]) + with(density) { 8.dp.toPx() }))
                        grab = when { da <= reach && da <= db -> true; db <= reach -> false; else -> null }
                    },
                    onDragEnd = { when (grab) { true -> ms(st[2], true); false -> me(st[3], true); null -> {} }; grab = null },
                    onDragCancel = { grab = null },
                ) { change, _ ->
                    when (grab) {
                        true -> { change.consume(); ms(t(change.position.x), false) }
                        false -> { change.consume(); me(t(change.position.x), false) }
                        null -> {}
                    }
                }
            }
            .semantics { contentDescription = tr("开始把手") + " / " + tr("结束把手") },
    ) {
        val wv = maxWidth.value.toDouble().coerceAtLeast(1.0)
        val (w0, w1) = window
        val span = maxOf(0.1, w1 - w0)
        fun x(t: Double) = (t - w0) / span * wv
        val (lo, hi) = limits
        // the pictures
        Row(Modifier.offset(y = 12.dp).fillMaxWidth().height(stripH).clip(RoundedCornerShape(8.dp)), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            thumbs.forEach { img ->
                Box(Modifier.weight(1f).fillMaxHeight().background(Night.court)) {
                    if (img != null) Image(img, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                }
            }
        }
        // outside the span: darker; the rallies on either side: hatched
        Box(Modifier.offset(y = 12.dp).width(maxOf(0.0, x(a)).dp).height(stripH).background(Color.Black.copy(alpha = 0.55f)))
        Box(Modifier.offset(x = x(b).dp, y = 12.dp).width(maxOf(0.0, wv - x(b)).dp).height(stripH).background(Color.Black.copy(alpha = 0.55f)))
        if (lo > w0) Hatch(Modifier.offset(y = 12.dp).width(x(lo).dp).height(stripH))
        if (hi < w1) Hatch(Modifier.offset(x = x(hi).dp, y = 12.dp).width((wv - x(hi)).dp).height(stripH))
        Box(Modifier.offset(x = x(a).dp, y = 12.dp).width(maxOf(2.0, x(b) - x(a)).dp).height(stripH).border(2.dp, Night.far))
        allHits.filter { it in w0..w1 }.forEach { h ->
            Box(Modifier.offset(x = (x(h) - 1).dp, y = stripH + 16.dp).width(2.dp).height(10.dp).clip(CircleShape)
                .background(if (h in a..b) Night.text else Night.faint))
        }
        if (programStart != null && programStart >= w0) {
            Canvas(Modifier.offset(x = x(programStart).dp - 2.dp).width(4.dp).height(stripH + 24.dp)) {
                drawLine(Color.Black.copy(alpha = 0.6f), Offset(size.width / 2 + 1, 2f), Offset(size.width / 2 + 1, size.height), 2.dp.toPx(),
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 3.dp.toPx())))
                drawLine(Night.text, Offset(size.width / 2, 2f), Offset(size.width / 2, size.height), 2.dp.toPx(),
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 3.dp.toPx())))
            }
        }
        Handle(true, stripH, Modifier.offset(x = x(a).dp - 22.dp, y = 6.dp))
        Handle(false, stripH, Modifier.offset(x = x(b).dp - 6.dp, y = 6.dp))
    }
}

/** A handle 28 wide for the finger, drawn 16 wide. */
@Composable
private fun Handle(leading: Boolean, stripH: androidx.compose.ui.unit.Dp, modifier: Modifier) {
    Box(modifier.width(28.dp).height(stripH + 12.dp), contentAlignment = Alignment.Center) {
        val shape = if (leading) RoundedCornerShape(topStart = 6.dp, bottomStart = 6.dp) else RoundedCornerShape(topEnd = 6.dp, bottomEnd = 6.dp)
        Box(Modifier.width(16.dp).height(stripH + 12.dp).clip(shape).background(Night.far), contentAlignment = Alignment.Center) {
            Box(Modifier.width(3.dp).height(22.dp).clip(CircleShape).background(Night.onSide))
        }
    }
}

/** Diagonal stripes over a rally the span cannot run into. */
@Composable
private fun Hatch(modifier: Modifier) {
    Canvas(modifier) {
        drawRect(Color.Black.copy(alpha = 0.7f))
        clipRect {
            var x = -size.height
            val step = 9.dp.toPx()
            while (x < size.width) {
                drawLine(Night.band.copy(alpha = 0.8f), Offset(x, size.height), Offset(x + size.height, 0f), 3.dp.toPx())
                x += step
            }
        }
    }
}

@Composable
private fun EndCard(title: String, value: Double, program: Double?, modifier: Modifier, move: (Double) -> Unit) {
    val d = program?.let { value - it }
    val delta = when {
        d == null -> tr("程序没找到这个回合")
        abs(d) < 0.05 -> tr("和程序一样")
        else -> String.format(Locale.ROOT, "%.1f", abs(d)).let { v -> if (d < 0) tr("提前 %s 秒", v) else tr("推后 %s 秒", v) }
    }
    Column(modifier.nightCard(12.dp, 18.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(title, style = Night.text(12.sp, color = Night.secondary))
        Text(Fmt.clockTenths(value), style = Night.num(24.sp).copy(color = Night.text))
        Text(delta, style = Night.text(12.sp, color = if (d == null || abs(d) < 0.05) Night.dim else Night.far))
        Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Nudge(tr("早 0.5 秒"), Modifier.weight(1f)) { move(-0.5) }
            Nudge(tr("晚 0.5 秒"), Modifier.weight(1f)) { move(0.5) }
        }
    }
}

@Composable
private fun Nudge(title: String, modifier: Modifier, onClick: () -> Unit) {
    Box(modifier.defaultMinSize(minHeight = 44.dp).clip(RoundedCornerShape(12.dp)).background(Night.chip).clickable(onClick = onClick),
        contentAlignment = Alignment.Center) {
        Text(title, style = Night.text(14.sp), maxLines = 1)
    }
}
