package dev.llmat.badmintonanalysis

import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.llmat.badmintonanalysis.engine.Native
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The three models through the app's runners against the Mac's float32 outputs on the same input
 * (scripts/android/make_model_fixture.py). Needs, pushed with adb (android/README.md):
 * <external files>/modelcheck/ (the fixture) and <external files>/models/ (the .tflite files).
 * Instrumentation argument `models` = fp32 (default) or fp16.
 */
@RunWith(AndroidJUnit4::class)
class ModelCheckTest {
    @Test fun modelsMatchMac() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val ctx = inst.targetContext
        val root = ctx.getExternalFilesDir(null)!!
        val fixture = File(root, "modelcheck")
        val models = File(root, "models")
        assumeTrue("no fixture in $fixture", File(fixture, "manifest.json").exists())
        val kind = InstrumentationRegistry.getArguments().getString("models") ?: "fp32"
        val accel = InstrumentationRegistry.getArguments().getString("accelerator") ?: "cpu"
        Native.init(ctx)
        val m = JSONObject()
            .put("tracknet", File(models, "tracknet_$kind.tflite").path)
            .put("yolox", File(models, "yolox_$kind.tflite").path)
            .put("pose_b1", File(models, "rtmpose_b1_$kind.tflite").path)
            .put("pose_b4", File(models, "rtmpose_b4_$kind.tflite").path)
        val r = Native.call("modelCheck", JSONObject().put("fixture", fixture.path).put("models", m).put("accelerator", accel))
        Log.i("ModelCheck", "$kind $accel: $r")
        assertTrue(r.toString(), r.getBoolean("people_counts_same"))
        assertEquals(r.toString(), r.getInt("ball_peaks"), r.getInt("ball_peaks_within_1px"))
        if (kind == "fp32") {
            assertTrue(r.toString(), r.getDouble("keypoint_max_px") < 0.05)
            assertTrue(r.toString(), r.getDouble("box_max_px") < 0.05)
            assertTrue(r.toString(), r.getDouble("heatmap_max_diff") < 1e-3)
        }
    }
}
