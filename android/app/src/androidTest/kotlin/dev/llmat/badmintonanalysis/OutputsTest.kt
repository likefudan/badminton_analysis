package dev.llmat.badmintonanalysis

import android.util.Log
import androidx.media3.common.util.UnstableApi
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.llmat.badmintonanalysis.engine.Native
import dev.llmat.badmintonanalysis.engine.Outputs
import dev.llmat.badmintonanalysis.jobs.Refinish
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The step after the analysis (pictures, stroke clips, full.mp4, rally videos) on a job AnalysisTest made:
 * <external files>/jobs/<job> with <external files>/videos/<video>. Args: video (default short.mov), job.
 */
@UnstableApi
@RunWith(AndroidJUnit4::class)
class OutputsTest {
    @Test fun outputs() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val args = InstrumentationRegistry.getArguments()
        val root = ctx.getExternalFilesDir(null)!!
        val name = args.getString("video") ?: "short.mov"
        val video = File(root, "videos/$name")
        val stem = name.substringBeforeLast('.')
        val dir = File(root, "jobs/" + (args.getString("job") ?: stem))
        assumeTrue("no $dir", File(dir, "results").exists())
        Native.init(ctx)
        dev.llmat.badmintonanalysis.ui.L10n.init(ctx)
        val t0 = System.nanoTime()
        var last = ""
        Outputs(ctx, dir, video, stem, AtomicBoolean(false), Refinish::rallyLabel, progress = { step, f, d ->
            val s = "$step $d"
            if (s != last) { Log.i("Outputs", "$s ${"%.2f".format(f)}"); last = s }
        }).run()
        Log.i("Outputs", "done in ${(System.nanoTime() - t0) / 1e9} s: " +
            (File(dir, "results").listFiles()!!.filter { it.name.endsWith(".mp4") || it.name.endsWith(".jpg") }.map { "${it.name} ${it.length()}" } +
                File(dir, "full.mp4").let { "full.mp4 ${it.length()}" }).joinToString(", "))
        Log.i("Outputs", File(dir, "results/$stem.device_timing.txt").readText())
    }
}
