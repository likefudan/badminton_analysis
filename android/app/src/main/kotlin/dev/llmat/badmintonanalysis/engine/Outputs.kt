package dev.llmat.badmintonanalysis.engine

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import android.media.MediaMetadataRetriever
import androidx.media3.common.util.UnstableApi
import org.json.JSONObject
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

/**
 * What the app makes after Native "analysisRun" (stage video): the pictures (pictures.json), the stroke pictures
 * and clips (shots.json), full.mp4 and the rally videos (Native "videoPlan"), as the iPhone's DeviceAnalysis
 * does in its finish and video steps. Each finished file is kept, so a run that is stopped goes on with the next.
 * A video that cannot be written does not fail the analysis: the note goes into device_timing.txt (as on the Mac and iPhone).
 */
@UnstableApi
class Outputs(
    private val ctx: Context,
    private val dir: File,
    private val video: File,
    private val stem: String,
    private val stopped: AtomicBoolean,
    private val labelText: (number: Int, lengthS: Double, total: Int) -> String,
    private val progress: (step: String, fraction: Double, detail: String) -> Unit,
    private val firstPtsOverride: Double? = null,   // full.mp4 starts at frame 0
    private val ralliesOnly: Boolean = false,        // 「重跑后处理」: only the rally videos, from full.mp4
) {
    private val results = File(dir, "results")
    private val notes = mutableListOf<String>()
    private val videos = Videos(ctx, video, stopped)

    fun run() {
        RawPictures.flush(dir)
        RawPictures.flush(results)
        if (!ralliesOnly) {
            pictures()
            shots()
        }
        rallyVideos()
        if (notes.isNotEmpty()) {
            val timing = File(results, "$stem.device_timing.txt")
            if (timing.exists()) timing.appendText("\n" + notes.joinToString("\n"))
        }
    }

    private fun checkStop() { if (stopped.get()) throw InterruptedException("stopped") }

    /** A frame of the recording at t seconds (the file's own time), upright. */
    private fun frame(r: MediaMetadataRetriever, t: Double): Bitmap? =
        r.getFrameAtTime((t * 1e6).toLong(), MediaMetadataRetriever.OPTION_CLOSEST)

    private fun scaledToWidth(b: Bitmap, w: Int): Bitmap =
        if (b.width <= w) b else Bitmap.createScaledBitmap(b, w, (b.height.toDouble() * w / b.width).roundToInt(), true)

    private fun firstPts(): Double {
        firstPtsOverride?.let { return it }
        val cp = File(dir, "checkpoint.json")
        return if (cp.exists()) JSONObject(cp.readText()).optDouble("firstPTS", 0.0).let { if (it.isNaN()) 0.0 else it } else 0.0
    }

    private fun pictures() {
        val plan = File(results, "pictures.json")
        if (!plan.exists()) return
        progress("pictures", 0.5, "封面和球员编号图")
        val first = firstPts()
        val list = JSONObject(plan.readText()).getJSONArray("pictures")
        MediaMetadataRetriever().use { r ->
            r.setDataSource(video.path)
            for (i in 0 until list.length()) {
                val p = list.getJSONObject(i)
                val out = File(results, p.getString("name"))
                if (out.exists()) continue
                val width = p.optInt("width", 1280)
                val src: Bitmap? = if (p.has("from")) BitmapFactory.decodeFile(p.getString("from")) else frame(r, first + p.getDouble("time_s"))
                if (src == null) { notes += "${out.name} 没截成"; continue }
                var img: Bitmap = src
                p.optJSONArray("boxes")?.let { boxes -> img = numbered(src, boxes) }
                RawPictures.save(scaledToWidth(img, width), out)
            }
        }
    }

    /** The numbered players (`badminton label`): a yellow box and the number over each. */
    private fun numbered(src: Bitmap, boxes: org.json.JSONArray): Bitmap {
        val img = src.copy(Bitmap.Config.ARGB_8888, true)
        val c = Canvas(img)
        val scale = img.height / 1080f
        val yellow = Color.rgb(255, 255, 0)
        val box = Paint().apply { style = Paint.Style.STROKE; color = yellow; strokeWidth = maxOf(1f, 2 * scale) }
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 44 * scale; typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD) }
        for (i in 0 until boxes.length()) {
            val o = boxes.getJSONObject(i)
            val b = o.getJSONArray("box")
            val x0 = b.getDouble(0).toFloat(); val y0 = b.getDouble(1).toFloat()
            c.drawRect(x0, y0, b.getDouble(2).toFloat(), b.getDouble(3).toFloat(), box)
            val label = o.getInt("id").toString()
            val y = maxOf(4f, y0 - 54 * scale) - text.fontMetrics.ascent
            text.style = Paint.Style.STROKE; text.strokeWidth = 6 * scale; text.color = Color.BLACK
            c.drawText(label, x0, y, text)
            text.style = Paint.Style.FILL; text.color = yellow
            c.drawText(label, x0, y, text)
        }
        return img
    }

    /** <stem>.shot.<frame>.jpg (backswing / hit / follow-through side by side) and .mp4 for each stroke of shots.json. */
    private fun shots() {
        val plan = File(results, "shots.json")
        if (!plan.exists()) return
        val doc = JSONObject(plan.readText())
        val shots = doc.getJSONArray("shots")
        if (shots.length() == 0) return
        val fps = doc.getDouble("fps")
        val panelH = doc.getInt("panel_height")
        val gap = doc.getInt("gap")
        val first = firstPts()
        var failed = 0
        MediaMetadataRetriever().use { r ->
            r.setDataSource(video.path)
            for (i in 0 until shots.length()) {
                checkStop()
                val s = shots.getJSONObject(i)
                val f = s.getInt("frame")
                progress("shots", i.toDouble() / shots.length(), "截出有提示的 ${shots.length()} 拍")
                val crop = s.getJSONArray("crop").let { a -> IntArray(4) { a.getInt(it) } }
                val jpg = File(results, "$stem.shot.$f.jpg")
                if (!jpg.exists()) {
                    val stills = s.getJSONArray("stills")
                    val panels = (0 until stills.length()).mapNotNull { k ->
                        frame(r, first + stills.getInt(k) / fps)?.let { b ->
                            val cut = Bitmap.createBitmap(b, crop[0], crop[1], minOf(crop[2], b.width - crop[0]), minOf(crop[3], b.height - crop[1]))
                            Bitmap.createScaledBitmap(cut, Videos.even((cut.width.toDouble() * panelH / cut.height).roundToInt()), panelH, true)
                        }
                    }
                    if (panels.isNotEmpty()) {
                        val strip = Bitmap.createBitmap(panels.sumOf { it.width } + gap * (panels.size - 1), panelH, Bitmap.Config.ARGB_8888)
                        val c = Canvas(strip)
                        c.drawColor(Color.WHITE)
                        var x = 0
                        for (p in panels) { c.drawBitmap(p, x.toFloat(), 0f, null); x += p.width + gap }
                        RawPictures.save(strip, jpg)
                    }
                }
                val mp4 = File(results, "$stem.shot.$f.mp4")
                if (!mp4.exists()) {
                    val size = s.getJSONArray("clip_size")
                    try {
                        videos.writeShot(s.getInt("clip_first"), s.getInt("clip_last"), fps, first, crop, size.getInt(0), size.getInt(1), mp4)
                    } catch (e: InterruptedException) { throw e } catch (e: Exception) { failed++ }
                }
            }
        }
        if (failed > 0) notes += "击球短片有 $failed 段没截成"
    }

    private fun rallyVideos() {
        checkStop()
        val plan = Native.call("videoPlan", JSONObject().put("dir", dir.path).put("stem", stem).put("video", video.path))
        val first = firstPtsOverride ?: plan.getDouble("first_pts")
        val full = File(dir, "full.mp4")
        if (!ralliesOnly && !full.exists()) {
            val t0 = System.nanoTime()
            try {
                val d = plan.getDouble("duration_s")
                videos.writeFull(first, d, full) { f -> progress("video", 0.5 * f, "存一份全程视频 ${(f * 100).toInt()}%") }
                notes += "full.mp4：%.0f 秒，%.1f MB，用时 %.0f 秒".format(d, full.length() / 1e6, (System.nanoTime() - t0) / 1e9)
            } catch (e: InterruptedException) { throw e } catch (e: Exception) { notes += "full.mp4 没存成：${e.message}" }
        }
        plan.optString("note").takeIf { it.isNotEmpty() }?.let { notes += it }
        val total = plan.optInt("total_rallies")
        val jobs = plan.getJSONArray("jobs")
        val clipsOf = (0 until jobs.length()).map { j ->
            val o = jobs.getJSONObject(j)
            val cs = o.getJSONArray("clips")
            o.getString("name") to (0 until cs.length()).map { k ->
                val c = cs.getJSONObject(k)
                val ls = c.getJSONArray("labels")
                Videos.Clip(c.getDouble("start_s"), c.getDouble("end_s"), (0 until ls.length()).map { m ->
                    val l = ls.getJSONObject(m)
                    Videos.Label(labelText(l.getInt("number"), l.getDouble("length_s"), total), l.getDouble("at_s"))
                })
            }
        }
        val weights = clipsOf.map { (_, cs) -> maxOf(1.0, cs.sumOf { it.endS - it.startS }) }
        val all = weights.sum()
        var before = 0.0
        for ((k, job) in clipsOf.withIndex()) {
            val (name, clips) = job
            val w = weights[k]
            val out = File(results, "$stem.$name.mp4")
            if (!out.exists()) {
                val t0 = System.nanoTime()
                val text = if (name == "rallies") "剪只有回合的精简版" else "剪最长的 ${clips.sumOf { it.labels.size }} 个回合"
                try {
                    videos.writeClips(clips, first, out) { f -> progress("video", 0.5 + 0.5 * (before + f * w) / all, "$text ${(f * 100).toInt()}%") }
                    notes += "%s.mp4：%d 段 %.0f 秒，%.1f MB，用时 %.0f 秒".format(name, clips.size, w, out.length() / 1e6, (System.nanoTime() - t0) / 1e9)
                } catch (e: InterruptedException) { throw e } catch (e: Exception) { notes += "$name.mp4 没剪成：${e.message}" }
            }
            before += w
        }
    }
}
