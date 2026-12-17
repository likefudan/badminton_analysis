package dev.llmat.badmintonanalysis

import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.llmat.badmintonanalysis.engine.Native
import dev.llmat.badmintonanalysis.engine.RawPictures
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import kotlin.concurrent.thread

/**
 * Runs the whole analysis (steps 1-4, no videos) of <external files>/videos/<video> into
 * <external files>/jobs/<job>, with the models adb-pushed to <external files>/models (see README).
 * Args: video (default short.mov), job (default the video's name), models fp16|fp32, accelerator,
 * stop_after_s (stop the run after this many seconds, to test resuming).
 */
@RunWith(AndroidJUnit4::class)
class AnalysisTest {
    @Test fun analyse() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val args = InstrumentationRegistry.getArguments()
        val root = ctx.getExternalFilesDir(null)!!
        val name = args.getString("video") ?: "short.mov"
        val video = File(root, "videos/$name")
        assumeTrue("no $video", video.exists())
        val m = File(root, "models")
        val p = args.getString("models") ?: "fp16"
        val dir = File(root, "jobs/" + (args.getString("job") ?: name.substringBeforeLast('.'))).apply { mkdirs() }
        Native.init(ctx)
        val arg = JSONObject()
            .put("dir", dir.path).put("video", video.path).put("filename", name)
            .put("singles", args.getString("singles") == "1")
            .put("device", android.os.Build.MODEL + " (Android " + android.os.Build.VERSION.RELEASE + ")")
            .put("app_version", "test")
            .put("models", JSONObject()
                .put("tracknet", File(m, "tracknet_$p.tflite").path)
                .put("detector", File(m, "yolox_$p.tflite").path)
                .put("pose_b1", File(m, "rtmpose_b1_$p.tflite").path)
                .put("pose_b4", File(m, "rtmpose_b4_$p.tflite").path)
                .put("bst", File(m, "bst_cg_ap_fp32.tflite").path)
                .put("trees_dir", File(m, "trees").path)
                .put("version", "android-test-$p")
                .put("accelerator", args.getString("accelerator") ?: "best"))
        val stopAfter = args.getString("stop_after_s")?.toDouble()
        val watcher = thread {
            val t0 = System.nanoTime()
            try {
                while (true) {
                    Thread.sleep(5000)
                    val pr = Native.call("analysisProgress", JSONObject().put("dir", dir.path))
                    Log.i("Analysis", pr.toString())
                    if (stopAfter != null && (System.nanoTime() - t0) / 1e9 > stopAfter) {
                        Native.call("analysisStop", JSONObject().put("dir", dir.path))
                    }
                }
            } catch (_: InterruptedException) {}
        }
        val t0 = System.nanoTime()
        val r = Native.call("analysisRun", arg)
        watcher.interrupt()
        Log.i("Analysis", "result ${r} in ${(System.nanoTime() - t0) / 1e9} s")
        RawPictures.flush(dir)
        RawPictures.flush(File(dir, "results"))
        if (stopAfter == null) assertEquals("video", r.getString("stage"))
    }
}
