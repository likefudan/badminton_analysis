package dev.llmat.badmintonanalysis.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.engine.Native
import dev.llmat.badmintonanalysis.jobs.AnalysisService
import dev.llmat.badmintonanalysis.jobs.Job
import dev.llmat.badmintonanalysis.jobs.JobStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Locale
import kotlin.math.hypot
import kotlin.math.min

/**
 * Court calibration by hand (the iPhone's ManualCourtView): the markers are placed in order on the picture the
 * automatic calibration looked at; the court they give is drawn in green; at least 4, 6+ for a better far end.
 * A placed marker moves a third as far as the finger, for precision.
 */
@Composable
fun ManualCourtScreen(job: Job, nav: Nav) {
    val ctx = LocalContext.current
    val store = JobStore.get(ctx)
    val dir = store.dir(job.id)
    val bmp = remember { BitmapFactory.decodeFile(File(dir, "court.manual.png").path) }
    val markers = remember {
        Native.init(ctx)
        Native.call("courtMarkers").getJSONArray("markers").let { a -> (0 until a.length()).map { a.getJSONArray(it).let { m -> m.getString(0) to m.getString(1) } } }
    }
    val points = remember { mutableStateMapOf<String, Offset>() }
    val order = remember { mutableStateListOf<String>() }
    val skipped = remember { mutableStateListOf<String>() }
    var dragging by remember { mutableStateOf<String?>(null) }
    var fit by remember { mutableStateOf<JSONObject?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        File(dir, "court.guess.json").takeIf { it.exists() }?.let { f ->
            JSONObject(f.readText()).optJSONArray("points")?.let { a -> for (i in 0 until a.length()) a.getJSONArray(i).let { p ->
                points[p.getString(0)] = Offset(p.getDouble(1).toFloat(), p.getDouble(2).toFloat()); order += p.getString(0) } }
        }
    }
    val current = markers.map { it.first }.firstOrNull { it !in points && it !in skipped }
    fun ptsJSON() = JSONArray().apply { for ((n, _) in markers) points[n]?.let { put(JSONArray().put(n).put(it.x.toDouble()).put(it.y.toDouble())) } }
    LaunchedEffect(points.toMap()) {
        fit = if (points.size >= 4 && bmp != null) withContext(Dispatchers.Default) {
            runCatching { Native.call("courtFit", JSONObject().put("points", ptsJSON()).put("width", bmp.width).put("height", bmp.height)) }.getOrNull()
        } else null
    }

    Column(Modifier.fillMaxSize().background(Night.bg).statusBarsPadding()) {
        Row(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 16.dp), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
            Text(tr("取消"), style = Night.text(17.sp, color = Night.tint), modifier = Modifier.clickableNoRipple { nav.pop() })
            Text(tr("手动标定球场"), style = Night.text(17.sp, FontWeight.SemiBold), modifier = Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            Text(if (saving) tr("保存中…") else tr("完成"), style = Night.text(17.sp, FontWeight.SemiBold, if (points.size >= 4 && !saving) Night.tint else Night.dim),
                modifier = Modifier.clickableNoRipple {
                    if (points.size < 4 || saving) return@clickableNoRipple
                    saving = true
                    Thread {
                        try {
                            Native.call("courtSave", JSONObject().put("dir", dir.path).put("stem", job.stem).put("points", ptsJSON()))
                            dev.llmat.badmintonanalysis.engine.RawPictures.flush(dir)
                            store.update(job.id) { it.copy(state = Job.State.QUEUED, error = null) }
                            AnalysisService.start(ctx)
                            android.os.Handler(android.os.Looper.getMainLooper()).post { nav.pop() }
                        } catch (e: Exception) { error = e.message } finally { saving = false }
                    }.start()
                })
        }
        if (bmp == null) {
            Text(tr("找不到标定用的画面"), style = Night.text(17.sp, FontWeight.SemiBold), modifier = Modifier.padding(20.dp))
            return@Column
        }
        val img = remember { bmp.asImageBitmap() }
        BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 8.dp).aspectRatio(bmp.width.toFloat() / bmp.height)) {
            val s = constraints.maxWidth.toFloat() / bmp.width
            fun toView(p: Offset) = Offset(p.x * s, p.y * s)
            fun toPic(v: Offset) = Offset((v.x / s).coerceIn(0f, bmp.width - 1f), (v.y / s).coerceIn(0f, bmp.height - 1f))
            var start by remember { mutableStateOf(Offset.Zero) }
            var origin by remember { mutableStateOf(Offset.Zero) }
            var gain by remember { mutableStateOf(1f) }
            var moved by remember { mutableStateOf(Offset.Zero) }
            Canvas(Modifier.fillMaxSize().pointerInput(s, current) {
                detectDragGestures(
                    onDragStart = { at ->
                        val near = points.entries.minByOrNull { hypot(toView(it.value).x - at.x, toView(it.value).y - at.y) }
                        if (near != null && hypot(toView(near.value).x - at.x, toView(near.value).y - at.y) < 28.dp.toPx()) {
                            dragging = near.key; origin = near.value; gain = 1f / 3
                        } else if (current != null) {
                            dragging = current; origin = toPic(at); points[current] = origin; order += current; gain = 1f
                        }
                        start = at; moved = Offset.Zero
                    },
                    onDrag = { change, d ->
                        change.consume()
                        val n = dragging ?: return@detectDragGestures
                        moved += d
                        points[n] = toPic(toView(origin) + moved * gain)
                    },
                    onDragEnd = { dragging = null }, onDragCancel = { dragging = null },
                )
            }) {
                drawImage(img, dstSize = IntSize(size.width.toInt(), size.height.toInt()), dstOffset = IntOffset.Zero)
                fit?.optJSONArray("lines")?.let { a -> for (i in 0 until a.length()) a.getJSONArray(i).let { l ->
                    drawLine(Color.Green.copy(alpha = 0.8f), toView(Offset(l.getDouble(0).toFloat(), l.getDouble(1).toFloat())),
                        toView(Offset(l.getDouble(2).toFloat(), l.getDouble(3).toFloat())), 1.5f)
                } }
                markers.forEachIndexed { k, (n, _) ->
                    val p = points[n] ?: return@forEachIndexed
                    val v = toView(p)
                    val r = (if (n == dragging) 9 else 6).dp.toPx()
                    drawCircle(if (n == dragging) Color.Yellow else Color.Red, r, v, style = Stroke(2.dp.toPx()))
                    drawContext.canvas.nativeCanvas.drawText("${k + 1}", v.x + 10, v.y - 10,
                        android.graphics.Paint().apply { color = android.graphics.Color.YELLOW; textSize = 12.sp.toPx(); isFakeBoldText = true })
                }
                // a 4x loupe around the marker being dragged
                dragging?.let { n -> points[n]?.let { p ->
                    val size = 120.dp.toPx(); val z = 4f * s
                    val left = toView(p).x < this.size.width / 2
                    val ox = if (left) this.size.width - size - 8 else 8f
                    val center = Offset(ox + size / 2, 8 + size / 2)
                    drawContext.canvas.save()
                    drawContext.canvas.clipPath(androidx.compose.ui.graphics.Path().apply { addOval(androidx.compose.ui.geometry.Rect(center, size / 2)) })
                    drawImage(img, dstOffset = IntOffset((center.x - p.x * z).toInt(), (center.y - p.y * z).toInt()),
                        dstSize = IntSize((bmp.width * z).toInt(), (bmp.height * z).toInt()))
                    drawLine(Color.Yellow, Offset(center.x, center.y - size / 2), Offset(center.x, center.y + size / 2), 1f)
                    drawLine(Color.Yellow, Offset(center.x - size / 2, center.y), Offset(center.x + size / 2, center.y), 1f)
                    drawContext.canvas.restore()
                    drawCircle(Color.White, size / 2, center, style = Stroke(2.dp.toPx()))
                } }
            }
        }
        Column(Modifier.padding(horizontal = 12.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (current != null) {
                val i = markers.indexOfFirst { it.first == current }
                Text(tr("请点：%d · %s", i + 1, L10n.term(markers[i].second)), style = Night.text(17.sp, FontWeight.SemiBold))
                Text(tr("看不到这个点就「跳过」。至少 4 个点，6 个以上远端更准。按住已经放好的点可以慢慢挪，放大镜里黄十字对准白线交叉处。"), style = Night.text(13.sp, color = Night.secondary))
            } else {
                Text(tr("所有点都问完了，检查绿线是否压在白线上，然后点「完成」。"), style = Night.text(17.sp, FontWeight.SemiBold))
            }
            fit?.takeIf { it.has("error_px") }?.let { f ->
                var t = tr("%d 个点，平均误差 %s 像素", points.size, String.format(Locale.ROOT, "%.1f", f.getDouble("error_px")))
                f.optString("suspect").takeIf { it.isNotEmpty() }?.let { n -> t += tr("，「%s」可能点偏了", L10n.term(markers.firstOrNull { it.first == n }?.second ?: n)) }
                Text(t, style = Night.text(13.sp, color = Night.soft))
            }
            error?.let { Text(it, style = Night.text(13.sp, color = Night.red)) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                NightOutlineButton(tr("跳过")) { current?.let { skipped += it } }
                NightOutlineButton(tr("撤销")) {
                    if (order.isNotEmpty()) points.remove(order.removeAt(order.size - 1))
                    else markers.lastOrNull { it.first in skipped }?.let { skipped.remove(it.first) }
                }
                Spacer(Modifier.weight(1f))
                NightOutlineButton(tr("全部清掉"), color = Night.red) { points.clear(); order.clear(); skipped.clear() }
            }
        }
    }
}

private fun Modifier.clickableNoRipple(onClick: () -> Unit) = this.then(Modifier.pointerInput(Unit) { detectTapGestures(onTap = { onClick() }) })
