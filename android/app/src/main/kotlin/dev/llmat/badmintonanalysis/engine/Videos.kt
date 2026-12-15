package dev.llmat.badmintonanalysis.engine

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BitmapOverlay
import androidx.media3.effect.Crop
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.Presentation
import androidx.media3.effect.StaticOverlaySettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.Effect
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

/**
 * The videos made after the analysis, with Media3 Transformer (the phone's codecs): the iPhone's
 * RallyVideoWriter and StrokeShots, the Mac's `badminton cut` and stroke_shots.py.
 *
 * - full.mp4: the whole recording from frame 0, 720 lines, HEVC (H.264 if the phone has no HEVC encoder) 2 Mbit/s, a keyframe a second;
 * - <stem>.rallies.mp4 / <stem>.longest.mp4: the clips of Native "videoPlan", at most 1080 lines, H.264 6 Mbit/s, AAC,
 *   with "回合 3/20 · 12 秒" on a dark pill in the top-left corner while that rally plays;
 * - <stem>.shot.<frame>.mp4 / .jpg: each stroke with a note (Native "shots.json"), cut around the player.
 */
@UnstableApi
class Videos(private val ctx: Context, private val video: File, private val stopped: AtomicBoolean) {
    data class Label(val text: String, val atS: Double)
    data class Clip(val startS: Double, val endS: Double, val labels: List<Label>)

    private val size: Pair<Int, Int> by lazy {
        MediaMetadataRetriever().use { r ->
            r.setDataSource(video.path)
            val w = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)!!.toInt()
            val h = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)!!.toInt()
            val rot = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            if (rot % 180 != 0) h to w else w to h
        }
    }

    /** An encoder for `mime` that takes w x h (the emulator's HEVC encoder stops at 512 lines: Transformer would shrink to it). */
    private fun hasEncoder(mime: String, w: Int, h: Int) = android.media.MediaCodecList(android.media.MediaCodecList.REGULAR_CODECS)
        .codecInfos.any { c -> c.isEncoder && c.supportedTypes.any { t -> t.equals(mime, ignoreCase = true) &&
            runCatching { c.getCapabilitiesForType(t).videoCapabilities?.isSizeSupported(w, h) == true }.getOrDefault(false) } }

    /** full.mp4: [firstPts, firstPts + durationS) of the file. */
    fun writeFull(firstPts: Double, durationS: Double, out: File, progress: (Double) -> Unit) {
        val item = clipItem(firstPts, firstPts + durationS)
        val h = minOf(FULL_HEIGHT, size.second)
        val edited = EditedMediaItem.Builder(item).setEffects(Effects(listOf<AudioProcessor>(), listOf<Effect>(Presentation.createForHeight(even(h))))).build()
        val w = even((size.first.toDouble() * even(h) / size.second).roundToInt())
        val mime = if (hasEncoder(MimeTypes.VIDEO_H265, w, even(h))) MimeTypes.VIDEO_H265 else MimeTypes.VIDEO_H264
        export(listOf(edited), out, mime, FULL_BITRATE, 1f, progress)
    }

    /** The clips (times from frame 0 of the analysis; the file's times are firstPts later), labelled. */
    fun writeClips(clips: List<Clip>, firstPts: Double, out: File, progress: (Double) -> Unit) {
        require(clips.isNotEmpty()) { "没有可剪的回合" }
        val outH = even(minOf(MAX_HEIGHT, size.second))
        val outW = even((size.first.toDouble() * outH / size.second).roundToInt())
        val margin = (outH * 0.03).roundToInt()
        val items = clips.map { c ->
            val overlay = LabelOverlay(c, outW, outH, margin)
            EditedMediaItem.Builder(clipItem(firstPts + c.startS, firstPts + c.endS))
                .setEffects(Effects(listOf<AudioProcessor>(), listOf<Effect>(Presentation.createForHeight(outH), OverlayEffect(listOf(overlay)))))
                .build()
        }
        export(items, out, MimeTypes.VIDEO_H264, RALLY_BITRATE, 2f, progress)
    }

    /** One stroke's clip: frames [first, last] cut to crop (x, y, w, h of the upright frame), scaled to w x h, no sound. */
    fun writeShot(first: Int, last: Int, fps: Double, firstPts: Double, crop: IntArray, w: Int, h: Int, out: File) {
        val (fw, fh) = size
        // NDC: x from -1 (left) to 1, y from -1 (bottom) to 1
        val l = -1f + 2f * crop[0] / fw
        val r = -1f + 2f * (crop[0] + crop[2]) / fw
        val t = 1f - 2f * crop[1] / fh
        val b = 1f - 2f * (crop[1] + crop[3]) / fh
        val item = clipItem(firstPts + first / fps, firstPts + (last + 1) / fps)
        val edited = EditedMediaItem.Builder(item).setRemoveAudio(true)
            .setEffects(Effects(listOf<AudioProcessor>(), listOf<Effect>(Crop(l, r, b, t), Presentation.createForWidthAndHeight(w, h, Presentation.LAYOUT_SCALE_TO_FIT))))
            .build()
        export(listOf(edited), out, MimeTypes.VIDEO_H264, SHOT_BITRATE, 1f) {}
    }

    private fun clipItem(fromS: Double, toS: Double): MediaItem = MediaItem.Builder().setUri(Uri.fromFile(video))
        .setClippingConfiguration(MediaItem.ClippingConfiguration.Builder()
            .setStartPositionMs((fromS * 1000).roundToInt().toLong().coerceAtLeast(0))
            .setEndPositionMs((toS * 1000).roundToInt().toLong())
            .build())
        .build()

    /** Runs a Transformer export on a thread of its own (Transformer wants a Looper) and waits for it. */
    private fun export(items: List<EditedMediaItem>, out: File, mime: String, bitrate: Int, keyframeS: Float, progress: (Double) -> Unit) {
        val tmp = File(out.path + ".part.mp4")
        tmp.delete()
        val thread = HandlerThread("transformer").apply { start() }
        val handler = Handler(thread.looper)
        val done = CountDownLatch(1)
        var error: Exception? = null
        var transformer: Transformer? = null
        handler.post {
            val enc = DefaultEncoderFactory.Builder(ctx)
                .setRequestedVideoEncoderSettings(VideoEncoderSettings.Builder().setBitrate(bitrate).setiFrameIntervalSeconds(keyframeS).build())
                .build()
            val t = Transformer.Builder(ctx).setLooper(thread.looper).setVideoMimeType(mime).setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(enc)
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, exportResult: ExportResult) { done.countDown() }
                    override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) {
                        error = exportException; done.countDown()
                    }
                })
                .build()
            transformer = t
            val seq = EditedMediaItemSequence.Builder(items).build()
            t.start(Composition.Builder(seq).build(), tmp.path)
        }
        val holder = ProgressHolder()
        while (!done.await(500, java.util.concurrent.TimeUnit.MILLISECONDS)) {
            if (stopped.get()) {
                handler.post { transformer?.cancel() }
                thread.quitSafely()
                tmp.delete()
                throw InterruptedException("stopped")
            }
            handler.post {
                val t = transformer ?: return@post
                if (t.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) progress(holder.progress / 100.0)
            }
        }
        thread.quitSafely()
        error?.let { tmp.delete(); throw it }
        if (!tmp.renameTo(out)) throw IllegalStateException("存不下 ${out.name}")
    }

    /** The rally label of a clip: the last one whose time has come (cut.render_label). */
    private class LabelOverlay(private val clip: Clip, private val w: Int, private val h: Int, margin: Int) : BitmapOverlay() {
        private val pictures = HashMap<String, Bitmap>()
        private var startUs = -1L
        private val settings = StaticOverlaySettings.Builder()
            .setOverlayFrameAnchor(-1f, 1f)
            .setBackgroundFrameAnchor(-1f + 2f * margin / w, 1f - 2f * margin / h)
            .build()

        override fun getBitmap(presentationTimeUs: Long): Bitmap {
            if (startUs < 0) startUs = presentationTimeUs
            val local = (presentationTimeUs - startUs) / 1e6
            val l = clip.labels.lastOrNull { it.atS - clip.startS <= local + 1e-6 } ?: clip.labels.first()
            return pictures.getOrPut(l.text) { label(l.text, h) }
        }

        override fun getOverlaySettings(presentationTimeUs: Long) = settings
    }

    companion object {
        const val MAX_HEIGHT = 1080
        const val RALLY_BITRATE = 6_000_000
        const val FULL_HEIGHT = 720
        const val FULL_BITRATE = 2_000_000
        const val SHOT_BITRATE = 4_000_000
        fun even(x: Int) = maxOf(2, x / 2 * 2)

        /** White text on a translucent dark pill, the font 3.5 % of the video's height (cut.render_label). */
        fun label(text: String, videoHeight: Int): Bitmap {
            val size = maxOf(16f, (videoHeight * 0.035f).roundToInt().toFloat())
            val pad = (size * 0.45f).roundToInt().toFloat()
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; textSize = size; typeface = Typeface.DEFAULT }
            val fm = paint.fontMetrics
            val w = (paint.measureText(text) + 2 * pad).toInt() + 1
            val h = (fm.descent - fm.ascent + 2 * pad).toInt() + 1
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val c = Canvas(bmp)
            c.drawRoundRect(RectF(0f, 0f, w.toFloat(), h.toFloat()), pad, pad, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(150, 0, 0, 0) })
            c.drawText(text, pad, pad - fm.ascent, paint)
            return bmp
        }
    }
}
