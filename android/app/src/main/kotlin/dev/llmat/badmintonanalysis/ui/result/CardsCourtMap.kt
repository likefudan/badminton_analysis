package dev.llmat.badmintonanalysis.ui.result

import android.graphics.Bitmap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.tr
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.ceil
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * The half-court maps of 「跑位」 (the iPhone's CourtMap.swift and HalfCourt / FormationCourt of NightCardsTab.swift).
 * Top view of one's own half, the net at the top. Court metres: the full court is 6.1 × 13.4, the net at y = 6.7,
 * the near half is the one with small y. Heat maps are movement.json / positioning.json's { x_edges, y_edges, counts }.
 */
internal object CardsGeom {
    const val WIDTH = 6.1
    const val DEPTH = 6.7
    const val MARGIN_X = 0.5
    const val MARGIN_TOP = 0.3
    const val MARGIN_BOTTOM = 0.7
    /** height / width of the plain half court (HalfCourt.aspect) */
    val halfAspect: Float get() = ((DEPTH + MARGIN_TOP + MARGIN_BOTTOM) / (WIDTH + 2 * MARGIN_X)).toFloat()

    // CourtMap: room right of and below the court for the numbers
    const val GUTTER_RIGHT = 1.78
    const val GUTTER_BOTTOM = 0.78
    val mapWidthM get() = WIDTH + 2 * MARGIN_X + GUTTER_RIGHT
    val mapHeightM get() = DEPTH + MARGIN_TOP + MARGIN_BOTTOM + GUTTER_BOTTOM
    /** width / height of the court map */
    val mapAspect: Float get() = (mapWidthM / mapHeightM).toFloat()

    /** Court metres → the player's view: left to right, distance from the net. */
    fun local(x: Double, y: Double, side: String): Pair<Double, Double> =
        if (side == "far") (WIDTH - x) to (y - DEPTH) else x to (DEPTH - y)
}

/** The court map's layers (CourtMap.Layer). */
internal enum class CardsLayer(val raw: String) {
    RANGE("range"), HITS("hits"), READY("ready"), GRID("grid");

    val title: String get() = when (this) {
        RANGE -> tr("活动范围")
        HITS -> tr("court.layer.hits")   // short key: English "Hits", not "Contact point"
        READY -> tr("court.layer.ready")
        GRID -> tr("九宫格")
    }

    companion object { fun of(s: String) = entries.firstOrNull { it.raw == s } }
}

/** What the shares beside the map count (CourtMap.Basis). */
internal enum class CardsBasis {
    TIME, HITS, READY;
    val label: String get() = when (this) { TIME -> tr("时间占比"); HITS -> tr("击球占比"); READY -> tr("回位占比") }
}

/** A zone of a half court from its two parts (L10n.zone), e.g. 前场左侧, in the app's language. */
internal fun cardsZone(depth: String, side: String): String {
    val d = mapOf("front" to "前场", "mid" to "中场", "back" to "后场")[depth] ?: depth
    val s = mapOf("left" to "左侧", "right" to "右侧", "center" to "中路", "mid" to "中路")[side] ?: side
    return L10n.term(d + s)
}

internal object CardsMath {
    /** A heat map cell in the player's view (metres) and its count. */
    class Cell(val sx0: Double, val d0: Double, val sx1: Double, val d1: Double, val n: Double)

    class Hit(val x: Double, val y: Double, val t: Double)

    fun cells(h: JSONObject?, side: String): List<Cell> {
        val xs = h.jList("x_edges").mapNotNull(::jNum)
        val ys = h.jList("y_edges").mapNotNull(::jNum)
        val out = mutableListOf<Cell>()
        h.jList("counts").forEachIndexed { i, r ->
            if (i + 1 >= ys.size) return@forEachIndexed
            (r as? JSONArray).jItems().forEachIndexed { j, c ->
                if (j + 1 >= xs.size) return@forEachIndexed
                val n = jNum(c) ?: return@forEachIndexed
                if (n <= 0) return@forEachIndexed
                val a = CardsGeom.local(xs[j], ys[i], side)
                val b = CardsGeom.local(xs[j + 1], ys[i + 1], side)
                out.add(Cell(min(a.first, b.first), min(a.second, b.second), max(a.first, b.first), max(a.second, b.second), n))
            }
        }
        return out
    }

    /** The 3×3 grid (rows front/mid/back, columns left/center/right), % of time: spots.json's, else estimated from the heat map. */
    fun grid(spots: JSONObject?, heat: JSONObject?, side: String): List<List<Double>> {
        val g = spots.jList("grid").map { (it as? JSONArray).jItems().mapNotNull(::jNum) }
        if (g.size == 3 && g.all { it.size == 3 }) return g
        val z = Array(3) { DoubleArray(3) }
        var total = 0.0
        for (c in cells(heat, side)) {
            val k = ((c.d0 + c.d1) / 2 / (CardsGeom.DEPTH / 3)).toInt().coerceIn(0, 2)
            val j = ((c.sx0 + c.sx1) / 2 / (CardsGeom.WIDTH / 3)).toInt().coerceIn(0, 2)
            z[k][j] += c.n
            total += c.n
        }
        return z.map { row -> row.map { if (total > 0) 100 * it / total else 0.0 } }
    }

    /** The busiest cells that together make up `share` of the time. */
    fun top(cells: List<Cell>, share: Double): List<Cell> {
        val sorted = cells.sortedByDescending { it.n }
        val total = sorted.sumOf { it.n }
        var acc = 0.0
        val out = mutableListOf<Cell>()
        for (c in sorted) { if (acc >= share * total) break; out.add(c); acc += c.n }
        return out
    }

    fun basis(layers: Set<CardsLayer>): CardsBasis? = when {
        CardsLayer.RANGE in layers || CardsLayer.GRID in layers -> CardsBasis.TIME
        layers == setOf(CardsLayer.HITS) -> CardsBasis.HITS
        layers == setOf(CardsLayer.READY) -> CardsBasis.READY
        else -> null
    }

    fun gridOfPoints(points: List<Pair<Double, Double>>, side: String): List<List<Double>> {
        val z = Array(3) { DoubleArray(3) }
        for (p in points) {
            val l = CardsGeom.local(p.first, p.second, side)
            val k = kotlin.math.floor(l.second / (CardsGeom.DEPTH / 3)).toInt().coerceIn(0, 2)
            val j = kotlin.math.floor(l.first / (CardsGeom.WIDTH / 3)).toInt().coerceIn(0, 2)
            z[k][j] += 1.0
        }
        return z.map { row -> row.map { if (points.isEmpty()) 0.0 else 100 * it / points.size } }
    }

    fun hits(spots: JSONObject?): List<Hit> = spots.jObjs("hits").mapNotNull { h ->
        val xy = h.optJSONArray("xy")
        val x = jNum(xy?.opt(0)) ?: return@mapNotNull null
        val y = jNum(xy?.opt(1)) ?: return@mapNotNull null
        val t = h.jNum("t") ?: return@mapNotNull null
        Hit(x, y, t)
    }

    fun readyPoints(spots: JSONObject?): List<Pair<Double, Double>> = spots.jList("ready").mapNotNull { q ->
        val a = q as? JSONArray ?: return@mapNotNull null
        val x = jNum(a.opt(0)) ?: return@mapNotNull null
        val y = jNum(a.opt(1)) ?: return@mapNotNull null
        x to y
    }

    fun shares(spots: JSONObject?, heat: JSONObject?, side: String, basis: CardsBasis): List<List<Double>> = when (basis) {
        CardsBasis.TIME -> grid(spots, heat, side)
        CardsBasis.HITS -> gridOfPoints(hits(spots).map { it.x to it.y }, side)
        CardsBasis.READY -> gridOfPoints(readyPoints(spots), side)
    }

    /** One line: the cell they were in most. What it counts follows the layers; with no shares shown it is time. */
    fun headline(spots: JSONObject?, heat: JSONObject?, side: String, layers: Set<CardsLayer>): String {
        val basis = basis(layers) ?: CardsBasis.TIME
        val grid = shares(spots, heat, side, basis)
        var best = 0 to 0
        for (k in 0 until 3) for (j in 0 until 3) if (grid[k][j] > grid[best.first][best.second]) best = k to j
        if (grid[best.first][best.second] <= 0) return when (basis) {
            CardsBasis.TIME -> tr("回合内没有拍到站位")
            CardsBasis.HITS -> tr("没有找到这个人的击球")
            CardsBasis.READY -> tr("没有找到对手的击球")
        }
        val name = cardsZone(listOf("front", "mid", "back")[best.first], listOf("left", "center", "right")[best.second])
        val pct = Math.round(grid[best.first][best.second]).toInt()
        return when (basis) {
            CardsBasis.TIME -> tr("最常在%s，占 %d%% 的时间", name, pct)
            CardsBasis.HITS -> tr("最常在%s击球，占 %d%% 的球", name, pct)
            CardsBasis.READY -> tr("对手击球时最常在%s，占 %d%%", name, pct)
        }
    }

    val emptyHint: String get() = tr("点上面选要看的内容")
}

/**
 * Cells blurred like SwiftUI's .blur (Gaussian, approximated by three box passes) into a picture of wPx × hPx:
 * with `threshold`, every pixel whose alpha reaches it is `color` and the rest clear (.alphaThreshold), else the
 * blurred alpha times `color`. Worked out at half resolution (a soft shape anyway).
 */
internal fun cardsBlurred(wPx: Int, hPx: Int, rects: List<Pair<Rect, Float>>, sigmaPx: Float, color: Color, threshold: Float?): ImageBitmap? {
    if (wPx <= 0 || hPx <= 0) return null
    val k = 0.5f
    val w = max(1, ceil(wPx * k).toInt())
    val h = max(1, ceil(hPx * k).toInt())
    val a = FloatArray(w * h)
    for ((r, alpha) in rects) {
        val x0 = (r.left * k).roundToInt().coerceIn(0, w); val x1 = (r.right * k).roundToInt().coerceIn(0, w)
        val y0 = (r.top * k).roundToInt().coerceIn(0, h); val y1 = (r.bottom * k).roundToInt().coerceIn(0, h)
        for (y in y0 until y1) for (x in x0 until x1) {
            val i = y * w + x
            a[i] = a[i] + alpha * (1 - a[i])
        }
    }
    val sigma = sigmaPx * k
    if (sigma >= 0.5f) {
        val box = sqrt(12f * sigma * sigma / 3f + 1f)
        val rad = max(1, ((box - 1) / 2).roundToInt())
        val tmp = FloatArray(w * h)
        repeat(3) { boxBlur(a, tmp, w, h, rad, true); boxBlur(tmp, a, w, h, rad, false) }
    }
    val argb = color.toArgb() and 0x00FFFFFF
    val px = IntArray(w * h)
    for (i in px.indices) {
        val v = if (threshold != null) (if (a[i] >= threshold) color.alpha else 0f) else (a[i] * color.alpha).coerceIn(0f, 1f)
        px[i] = ((v * 255).roundToInt() shl 24) or argb
    }
    return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888).asImageBitmap()
}

/** One box-blur pass (radius r, outside is clear) along rows (horizontal) or columns. */
private fun boxBlur(src: FloatArray, dst: FloatArray, w: Int, h: Int, r: Int, horizontal: Boolean) {
    val n = if (horizontal) w else h
    val lines = if (horizontal) h else w
    val d = 2f * r + 1
    for (l in 0 until lines) {
        fun at(i: Int) = if (horizontal) l * w + i else i * w + l
        var sum = 0f
        for (i in 0..min(r, n - 1)) sum += src[at(i)]
        for (i in 0 until n) {
            dst[at(i)] = sum / d
            val add = i + r + 1
            val drop = i - r
            if (add < n) sum += src[at(add)]
            if (drop >= 0) sum -= src[at(drop)]
        }
    }
}

private fun DrawScope.cardsDashedRect(r: Rect, color: Color, width: Float, on: Float, off: Float) {
    drawRect(color, r.topLeft, r.size, style = Stroke(width, pathEffect = PathEffect.dashPathEffect(floatArrayOf(on, off))))
}

/** Draws text centred on `c`, or with its left edge at c.x (`leading`). */
private fun DrawScope.cardsText(tm: TextMeasurer, text: AnnotatedString, c: Offset, leading: Boolean = false, style: TextStyle = TextStyle.Default) {
    val m = tm.measure(text, style)
    val x = if (leading) c.x else c.x - m.size.width / 2f
    drawText(m, topLeft = Offset(x, c.y - m.size.height / 2f))
}

private fun numSpan(size: TextUnit) = SpanStyle(fontSize = size, fontWeight = FontWeight.Bold, fontFeatureSettings = "tnum")

/**
 * The map of 「站在哪」: one half court with layers that can each be switched on (range, hits, ready, grid), and
 * beside it how much of the time (or of the hits, or of the ready spots) is in the front / mid / back and left /
 * center / right (CourtMap).
 */
@Composable
internal fun CardsCourtMap(side: String, color: Color, heat: JSONObject?, spots: JSONObject?, layers: Set<CardsLayer>,
                           modifier: Modifier = Modifier, onHit: ((Double) -> Unit)? = null) {
    val tm = rememberTextMeasurer()
    val density = LocalDensity.current
    val hitList = remember(spots) { CardsMath.hits(spots) }
    val cells = remember(heat, side) { CardsMath.cells(heat, side) }
    val label = if (side == "far") tr("远端半场的站位图") else tr("近端半场的站位图")
    val value = if (layers.isEmpty()) CardsMath.emptyHint else CardsMath.headline(spots, heat, side, layers)
    BoxWithConstraints(modifier.fillMaxWidth().aspectRatio(CardsGeom.mapAspect)) {
        val wPx = with(density) { maxWidth.toPx() }
        val s = (wPx / CardsGeom.mapWidthM).toFloat()
        fun pt(sx: Double, d: Double) = Offset(((sx + CardsGeom.MARGIN_X) * s).toFloat(), ((d + CardsGeom.MARGIN_TOP) * s).toFloat())
        fun point(x: Double, y: Double) = CardsGeom.local(x, y, side).let { pt(it.first, it.second) }
        val courtW = ((CardsGeom.WIDTH + 2 * CardsGeom.MARGIN_X) * s).toFloat()
        val courtH = ((CardsGeom.DEPTH + CardsGeom.MARGIN_TOP + CardsGeom.MARGIN_BOTTOM) * s).toFloat()
        val dots = CardsLayer.HITS in layers || CardsLayer.READY in layers
        // 活动范围: the cells blurred and cut at one alpha, a shape with clear edges; dimmer when dots go on top
        val range = remember(cells, wPx, color, dots, CardsLayer.RANGE in layers) {
            if (CardsLayer.RANGE !in layers) emptyList() else listOf(0.9 to (if (dots) 0.16f else 0.26f), 0.5 to (if (dots) 0.45f else 0.95f)).mapNotNull { (share, alpha) ->
                val one = with(density) { 1.dp.toPx() }
                val rects = CardsMath.top(cells, share).map { c ->
                    val a = pt(c.sx0, c.d0); val b = pt(c.sx1, c.d1)
                    Rect(a.x - one, a.y - one, b.x + one, b.y + one) to 1f
                }
                cardsBlurred(ceil(courtW).toInt(), ceil(courtH).toInt(), rects, s * 0.22f, color.copy(alpha = alpha), 0.45f)
            }
        }
        Canvas(
            Modifier.fillMaxWidth().height(maxHeight)
                .semantics { contentDescription = label; stateDescription = value }
                .pointerInput(hitList, layers, onHit, s) {
                    detectTapGestures { v ->
                        if (CardsLayer.HITS !in layers || onHit == null) return@detectTapGestures
                        // the hit nearest the finger (within 22 dp)
                        val near = hitList.map { h -> val p = point(h.x, h.y); h.t to hypot(p.x - v.x, p.y - v.y) }.minByOrNull { it.second }
                        if (near != null && near.second < 22.dp.toPx()) onHit(near.first)
                    }
                },
        ) {
            val frame = Path().apply { addRoundRect(RoundRect(0f, 0f, courtW, courtH, CornerRadius(12.dp.toPx()))) }
            val grid = CardsMath.grid(spots, heat, side)
            val third = CardsGeom.DEPTH / 3
            val col = CardsGeom.WIDTH / 3
            val px1 = 1.dp.toPx()
            drawPath(frame, Night.court)

            clipPath(frame) {
                for (img in range) drawImage(img, dstSize = IntSize(ceil(courtW).toInt(), ceil(courtH).toInt()), filterQuality = FilterQuality.Low)
            }

            // 九宫格: alone it colours whole cells; with other layers only the lines and numbers
            val gridOnly = layers == setOf(CardsLayer.GRID)
            val most = max(1.0, grid.flatten().maxOrNull() ?: 1.0)
            if (gridOnly) {
                for (k in 0 until 3) for (j in 0 until 3) {
                    val a = pt(j * col, k * third); val b = pt((j + 1) * col, (k + 1) * third)
                    val i = 2.dp.toPx()
                    drawRoundRect(color.copy(alpha = (0.07 + 0.83 * grid[k][j] / most).toFloat().coerceIn(0f, 1f)), Offset(a.x + i, a.y + i),
                        Size(b.x - a.x - 2 * i, b.y - a.y - 2 * i), CornerRadius(7.dp.toPx()))
                }
            }

            // court lines: behind when the grid colours whole cells
            val lineColor = Night.text.copy(alpha = if (gridOnly) 0.22f else if (CardsLayer.GRID in layers) 0.2f else 0.38f)
            val o = pt(0.0, 0.0)
            drawRect(lineColor, o, Size((CardsGeom.WIDTH * s).toFloat(), (CardsGeom.DEPTH * s).toFloat()), style = Stroke(px1))
            if (!gridOnly) {
                for (x in listOf(0.46, CardsGeom.WIDTH - 0.46)) drawLine(lineColor, pt(x, 0.0), pt(x, CardsGeom.DEPTH), px1)
                drawLine(lineColor, pt(0.0, 1.98), pt(CardsGeom.WIDTH, 1.98), px1)
                drawLine(lineColor, pt(CardsGeom.WIDTH / 2, 1.98), pt(CardsGeom.WIDTH / 2, CardsGeom.DEPTH), px1)
                drawLine(lineColor, pt(0.0, CardsGeom.DEPTH - 0.76), pt(CardsGeom.WIDTH, CardsGeom.DEPTH - 0.76), px1)
            }
            drawLine(Night.text, pt(-0.25, 0.0), pt(CardsGeom.WIDTH + 0.25, 0.0), 3.dp.toPx())

            if (CardsLayer.GRID in layers && !gridOnly) {
                val dash = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 3.dp.toPx()))
                for (i in 1 until 3) {
                    drawLine(Night.text.copy(alpha = 0.55f), pt(i * col, 0.0), pt(i * col, CardsGeom.DEPTH), px1, pathEffect = dash)
                    drawLine(Night.text.copy(alpha = 0.55f), pt(0.0, i * third), pt(CardsGeom.WIDTH, i * third), px1, pathEffect = dash)
                }
            }

            if (CardsLayer.READY in layers) {
                for ((x, y) in CardsMath.readyPoints(spots)) drawCircle(Night.text.copy(alpha = 0.75f), 3.5.dp.toPx(), point(x, y), style = Stroke(1.2.dp.toPx()))
            }
            if (CardsLayer.HITS in layers) {
                for (h in hitList) {
                    val p = point(h.x, h.y)
                    drawCircle(color, 4.5.dp.toPx(), p)
                    drawCircle(Night.court, 4.5.dp.toPx(), p, style = Stroke(1.2.dp.toPx()))
                }
            }
            val rm = spots.jList("ready_mean")
            val rx = jNum(rm.getOrNull(0)); val ry = jNum(rm.getOrNull(1))
            if (CardsLayer.READY in layers && rx != null && ry != null) {
                val p = point(rx, ry)
                drawCircle(Night.bg.copy(alpha = 0.6f), 11.dp.toPx(), p)
                drawCircle(Night.text, 11.dp.toPx(), p, style = Stroke(2.5.dp.toPx()))
                drawLine(Night.text, Offset(p.x - 4.dp.toPx(), p.y), Offset(p.x + 4.dp.toPx(), p.y), 2.dp.toPx())
                drawLine(Night.text, Offset(p.x, p.y - 4.dp.toPx()), Offset(p.x, p.y + 4.dp.toPx()), 2.dp.toPx())
            }

            // the grid's numbers on top
            if (CardsLayer.GRID in layers) {
                for (k in 0 until 3) for (j in 0 until 3) {
                    val c = pt((j + 0.5) * col, (k + 0.5) * third)
                    val share = grid[k][j] / most
                    val pct = Math.round(grid[k][j]).toInt()
                    if (gridOnly) {
                        val fg = if (share > 0.55) Night.onSide else Night.text.copy(alpha = if (share > 0.12) 1f else 0.6f)
                        val t = buildAnnotatedString {
                            withStyle(numSpan(if (share > 0.3) 26.sp else 20.sp).copy(color = fg)) { append("$pct") }
                            withStyle(SpanStyle(fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = fg)) { append("%") }
                        }
                        cardsText(tm, t, c)
                    } else {
                        val t = AnnotatedString("$pct%", numSpan(13.sp).copy(color = Night.text))
                        val m = tm.measure(t)
                        val bw = m.size.width + 12.dp.toPx(); val bh = m.size.height + 6.dp.toPx()
                        drawRoundRect(Night.bg.copy(alpha = 0.72f), Offset(c.x - bw / 2, c.y - bh / 2), Size(bw, bh), CornerRadius(bh / 2))
                        drawText(m, topLeft = Offset(c.x - m.size.width / 2f, c.y - m.size.height / 2f))
                    }
                }
            }

            if (layers.isEmpty()) {
                cardsText(tm, AnnotatedString(CardsMath.emptyHint, SpanStyle(fontSize = 14.sp, color = Night.secondary)), pt(CardsGeom.WIDTH / 2, CardsGeom.DEPTH / 2))
            }

            // right: front / mid / back shares; below: left / center / right; the corner says what they count.
            // Both kinds of dots without a time layer, or nothing on: no one number fits, none written.
            val basis = CardsMath.basis(layers) ?: return@Canvas
            val edge = CardsMath.shares(spots, heat, side, basis)
            val room = max(size.width - courtW - 16.dp.toPx(), 20.dp.toPx())
            fun fitted(str: String, pt0: Float, weight: FontWeight): AnnotatedString {
                var f = pt0
                while (f > 8 && tm.measure(AnnotatedString(str, SpanStyle(fontSize = f.sp, fontWeight = weight))).size.width > room) f -= 0.5f
                return AnnotatedString(str, SpanStyle(fontSize = f.sp, fontWeight = weight, color = Night.secondary))
            }
            val x0 = courtW + 14.dp.toPx()
            cardsText(tm, fitted(basis.label, 12f, FontWeight.SemiBold), Offset(x0, courtH + 15.dp.toPx()), leading = true)
            // own keys for this narrow column: English "Front", not "Front court"
            val edgeNames = listOf(tr("court.edge.front"), tr("court.edge.mid"), tr("court.edge.back"))
            edgeNames.forEachIndexed { k, name ->
                val y = pt(0.0, (k + 0.5) * third).y
                val v = buildAnnotatedString {
                    withStyle(numSpan(20.sp).copy(color = Night.text)) { append("${Math.round(edge[k].sum()).toInt()}") }
                    withStyle(SpanStyle(fontSize = 12.sp, color = Night.secondary)) { append("%") }
                }
                cardsText(tm, v, Offset(x0, y - 9.dp.toPx()), leading = true)
                cardsText(tm, fitted(name, 12f, FontWeight.Normal), Offset(x0, y + 11.dp.toPx()), leading = true)
            }
            listOf(tr("左"), tr("中"), tr("右")).forEachIndexed { j, name ->
                val x = pt((j + 0.5) * col, 0.0).x
                val v = buildAnnotatedString {
                    withStyle(SpanStyle(fontSize = 12.sp, color = Night.secondary)) { append("$name ") }
                    withStyle(numSpan(16.sp).copy(color = Night.text)) { append("${Math.round((0 until 3).sumOf { edge[it][j] }).toInt()}") }
                    withStyle(SpanStyle(fontSize = 12.sp, color = Night.secondary)) { append("%") }
                }
                cardsText(tm, v, Offset(x, courtH + 15.dp.toPx()))
            }
        }
    }
}

/** The pair's half court (HalfCourt): each one's heat map in their colour, the biggest open zone dashed. */
@Composable
internal fun CardsHalfCourt(side: String, heat: List<Pair<JSONObject?, Color>>, gapZone: String?, width: Dp) {
    val density = LocalDensity.current
    val wPx = with(density) { width.toPx() }
    val hPx = wPx * CardsGeom.halfAspect
    val s = (wPx / (CardsGeom.WIDTH + 2 * CardsGeom.MARGIN_X)).toFloat()
    fun pt(sx: Double, d: Double) = Offset(((sx + CardsGeom.MARGIN_X) * s).toFloat(), ((d + CardsGeom.MARGIN_TOP) * s).toFloat())
    val layers = remember(heat, side, wPx) {
        heat.mapNotNull { (h, color) ->
            val cells = CardsMath.cells(h, side)
            // the 90th percentile is the brightest, else a few very busy cells darken the whole map
            val seen = cells.map { it.n }.sorted()
            if (seen.isEmpty()) return@mapNotNull null
            val most = max(1.0, seen[min(seen.size - 1, (seen.size * 0.9).toInt())])
            val rects = cells.map { c ->
                val a = pt(c.sx0, c.d0); val b = pt(c.sx1, c.d1)
                Rect(a, b) to min(1.0, (c.n / most).pow(0.85)).toFloat()
            }
            cardsBlurred(ceil(wPx).toInt(), ceil(hPx).toInt(), rects, s * 0.16f, color, null)
        }
    }
    val label = if (side == "far") tr("远端半场的站位热区") else tr("近端半场的站位热区")
    Canvas(Modifier.width(width).height(width * CardsGeom.halfAspect).semantics { contentDescription = label }) {
        val frame = Path().apply { addRoundRect(RoundRect(0f, 0f, size.width, size.height, CornerRadius(10.dp.toPx()))) }
        drawPath(frame, Night.court)
        clipPath(frame) { for (img in layers) drawImage(img, dstSize = IntSize(ceil(size.width).toInt(), ceil(size.height).toInt()), filterQuality = FilterQuality.Low) }
        val lc = Night.text.copy(alpha = 0.55f)
        val lw = 1.2.dp.toPx()
        drawRect(lc, pt(0.0, 0.0), Size((CardsGeom.WIDTH * s).toFloat(), (CardsGeom.DEPTH * s).toFloat()), style = Stroke(lw))
        for (x in listOf(0.46, CardsGeom.WIDTH - 0.46)) drawLine(lc, pt(x, 0.0), pt(x, CardsGeom.DEPTH), lw)
        drawLine(lc, pt(0.0, 1.98), pt(CardsGeom.WIDTH, 1.98), lw)
        drawLine(lc, pt(CardsGeom.WIDTH / 2, 1.98), pt(CardsGeom.WIDTH / 2, CardsGeom.DEPTH), lw)
        drawLine(lc, pt(0.0, CardsGeom.DEPTH - 0.76), pt(CardsGeom.WIDTH, CardsGeom.DEPTH - 0.76), lw)
        drawLine(Night.text, pt(-0.2, 0.0), pt(CardsGeom.WIDTH + 0.2, 0.0), 3.dp.toPx())
        val z = gapZone?.split("_")
        val k = z?.takeIf { it.size == 2 }?.let { listOf("front", "mid", "back").indexOf(it[0]) } ?: -1
        if (z != null && k >= 0) {
            val third = CardsGeom.DEPTH / 3
            val x0 = if (z[1] == "left") 0.0 else CardsGeom.WIDTH / 2
            val a = pt(x0, k * third); val b = pt(x0 + CardsGeom.WIDTH / 2, (k + 1) * third)
            val i = 2.dp.toPx()
            cardsDashedRect(Rect(a.x + i, a.y + i, b.x - i, b.y - i), Night.red, 1.5.dp.toPx(), 5.dp.toPx(), 4.dp.toPx())
        }
    }
}

/** Where a pair stands on average in one formation: a small half court, two dots with a letter, a dashed line (FormationCourt). */
@Composable
internal fun CardsFormationCourt(side: String, spots: List<Triple<Pair<Double, Double>, String, Boolean>>, color: Color) {
    val tm = rememberTextMeasurer()
    Canvas(Modifier.fillMaxWidth().aspectRatio(1f / CardsGeom.halfAspect)) {
        val s = (size.width / (CardsGeom.WIDTH + 2 * CardsGeom.MARGIN_X)).toFloat()
        fun pt(sx: Double, d: Double) = Offset(((sx + CardsGeom.MARGIN_X) * s).toFloat(), ((d + CardsGeom.MARGIN_TOP) * s).toFloat())
        drawRoundRect(Night.court, Offset.Zero, size, CornerRadius(10.dp.toPx()))
        val lc = Night.text.copy(alpha = 0.32f)
        val lw = 1.dp.toPx()
        drawRect(lc, pt(0.0, 0.0), Size((CardsGeom.WIDTH * s).toFloat(), (CardsGeom.DEPTH * s).toFloat()), style = Stroke(lw))
        drawLine(lc, pt(0.0, 1.98), pt(CardsGeom.WIDTH, 1.98), lw)
        drawLine(lc, pt(CardsGeom.WIDTH / 2, 1.98), pt(CardsGeom.WIDTH / 2, CardsGeom.DEPTH), lw)
        drawLine(Night.text, pt(-0.2, 0.0), pt(CardsGeom.WIDTH + 0.2, 0.0), 2.5.dp.toPx())
        val ps = spots.map { sp -> CardsGeom.local(sp.first.first, sp.first.second, side).let { pt(it.first, it.second) } }
        if (ps.size == 2) {
            drawLine(Night.text.copy(alpha = 0.7f), ps[0], ps[1], 1.5.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 4.dp.toPx())))
        }
        ps.forEachIndexed { i, p ->
            drawCircle(if (spots[i].third) color else Night.text, 15.dp.toPx(), p)
            drawCircle(Night.court, 15.dp.toPx(), p, style = Stroke(2.dp.toPx()))
            cardsText(tm, AnnotatedString(spots[i].second, SpanStyle(fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Night.onSide)), p)
        }
    }
}

/** The 3×3 grid icon of the legend (square.grid.3x3). */
@Composable
internal fun CardsGridIcon() {
    Canvas(Modifier.width(12.dp).height(12.dp)) {
        val c = (size.width - 2.dp.toPx()) / 3
        val g = 1.dp.toPx()
        for (k in 0 until 3) for (j in 0 until 3) {
            drawRoundRect(Night.secondary, Offset(j * (c + g), k * (c + g)), Size(c, c), CornerRadius(1.dp.toPx()), style = Stroke(1.dp.toPx()))
        }
    }
}

