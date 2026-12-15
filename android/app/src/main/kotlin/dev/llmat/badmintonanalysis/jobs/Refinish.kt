package dev.llmat.badmintonanalysis.jobs

import android.content.Context
import androidx.media3.common.util.UnstableApi
import dev.llmat.badmintonanalysis.engine.Native
import dev.llmat.badmintonanalysis.engine.Outputs
import dev.llmat.badmintonanalysis.engine.RawPictures
import dev.llmat.badmintonanalysis.ui.tr
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 「重跑后处理」: the statistics again from the frame pass's logs, with today's names, rally winners and rally
 * starts and ends (the iPhone's DeviceJobs.refinish). The pictures and stroke clips are kept; the rally videos are
 * cut again from full.mp4 only when the rallies changed (cut.json). The old results stay until the new ones are in.
 */
@UnstableApi
object Refinish {
    private val running = AtomicBoolean(false)

    fun run(ctx: Context, id: String, progress: (String) -> Unit = {}): Boolean {
        if (!running.compareAndSet(false, true)) return false
        val store = JobStore.get(ctx)
        try {
            val job = store.get(id) ?: return false
            val dir = store.dir(id)
            val results = store.results(id)
            val full = store.full(id)
            val stem = job.stem
            val old = File(dir, "results.old")
            old.deleteRecursively()
            if (!results.renameTo(old)) return false
            try {
                progress(tr("跑动和站位"))
                Native.call("analysisRefinish", AnalysisService.analysisArg(ctx, job, dir, store.source(job) ?: full, ModelStore(ctx).current()))
            } catch (e: Exception) {
                results.deleteRecursively()
                old.renameTo(results)
                throw e
            }
            RawPictures.flush(results)
            // what this pass does not make again: pictures, stroke pictures and clips
            old.listFiles()?.forEach { f ->
                val keep = f.name.endsWith(".jpg") || f.name.endsWith(".png") || f.name.contains(".shot.")
                if (keep && !File(results, f.name).exists()) f.renameTo(File(results, f.name))
            }
            // the rally videos: kept if the rallies are the same (cut.json), else cut again from full.mp4
            val oldCut = File(old, "$stem.cut.json").takeIf { it.exists() }?.readText()?.trim()
            val newCut = File(results, "$stem.cut.json").takeIf { it.exists() }?.readText()?.trim()
            if (oldCut != null && oldCut == newCut) {
                for (name in listOf("rallies", "longest")) File(old, "$stem.$name.mp4").takeIf { it.exists() }?.renameTo(File(results, "$stem.$name.mp4"))
            } else if (newCut != null && full.exists()) {
                Outputs(ctx, dir, full, stem, AtomicBoolean(false), ::rallyLabel, { _, _, d -> progress(d) }, firstPtsOverride = 0.0, ralliesOnly = true).run()
            }
            old.deleteRecursively()
            store.update(id) { it.copy(resultsVersion = it.resultsVersion + 1) }
            return true
        } finally {
            running.set(false)
        }
    }

    fun rallyLabel(number: Int, lengthS: Double, total: Int): String =
        tr("回合 %d/%d · %s 秒", number, total, Math.rint(lengthS).toLong().toString())  // "{:.0f}": half to even
}
