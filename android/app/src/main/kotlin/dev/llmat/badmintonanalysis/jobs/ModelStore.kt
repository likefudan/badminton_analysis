package dev.llmat.badmintonanalysis.jobs

import android.content.Context
import org.json.JSONObject
import java.io.File

/**
 * The models on this phone. The app ships without them (≈137 MB); they are downloaded once into
 * <files>/models/<version>/ (ModelDownload). Debug builds also take a set adb-pushed to <external files>/models
 * (tests, README) when nothing was downloaded. Files: tracknet, yolox, rtmpose_b1, rtmpose_b4 (.tflite, fp16), bst_cg_ap_fp32.tflite,
 * trees/hit_classifier.json, trees/hit_side_model.json.
 */
class ModelStore(private val ctx: Context) {
    data class Set(val dir: File, val version: String, val precision: String)

    val root = File(ctx.filesDir, "models").apply { mkdirs() }
    private val dev: File? get() = ctx.getExternalFilesDir(null)?.let { File(it, "models") }

    private fun complete(d: File, p: String) = listOf("tracknet_$p", "yolox_$p", "rtmpose_b1_$p", "rtmpose_b4_$p").all { File(d, "$it.tflite").exists() }

    /** The installed set: the downloaded one, else (debug builds) the adb-pushed one. */
    fun current(): Set? {
        root.listFiles()?.filter { it.isDirectory && File(it, ".complete").exists() && complete(it, "fp16") }?.maxByOrNull { it.name }
            ?.let { return Set(it, it.name, "fp16") }
        if (ctx.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE == 0) return null
        val d = dev ?: return null
        val v = File(d, "version.txt").takeIf { it.exists() }?.readText()?.trim() ?: "dev"
        if (complete(d, "fp16")) return Set(d, v, "fp16")
        if (complete(d, "fp32")) return Set(d, v, "fp32")
        return null
    }

    fun argument(s: Set, accelerator: String = "best"): JSONObject = JSONObject()
        .put("tracknet", File(s.dir, "tracknet_${s.precision}.tflite").path)
        .put("detector", File(s.dir, "yolox_${s.precision}.tflite").path)
        .put("pose_b1", File(s.dir, "rtmpose_b1_${s.precision}.tflite").path)
        .put("pose_b4", File(s.dir, "rtmpose_b4_${s.precision}.tflite").path)
        .apply {
            File(s.dir, "bst_cg_ap_fp32.tflite").takeIf { it.exists() }?.let { put("bst", it.path) }
            File(s.dir, "trees").takeIf { it.isDirectory }?.let { put("trees_dir", it.path) }
        }
        .put("version", s.version)
        .put("accelerator", accelerator)
}
