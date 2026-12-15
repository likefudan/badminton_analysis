package dev.llmat.badmintonanalysis.engine

import android.content.Context
import android.system.Os
import org.json.JSONObject
import java.io.File

/**
 * The Swift analysis (ios/AnalysisKit through android/native). Every call is `method` + a JSON
 * argument, answered with JSON; a Swift error comes back as {"error": "..."} and is thrown here.
 * Calls block: run them off the main thread.
 */
object Native {
    @Volatile private var loaded = false

    /** Copies AnalysisKit's resources out of the APK and loads the library (once). */
    fun init(context: Context) {
        if (loaded) return
        synchronized(this) {
            if (loaded) return
            val dir = File(context.filesDir, "swift")
            val stamp = File(dir, ".version")
            val version = context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime.toString()
            if (!stamp.exists() || stamp.readText() != version) {
                dir.deleteRecursively()
                copyAssets(context, "swift", dir)
                stamp.writeText(version)
            }
            // SwiftPM's Bundle.module looks for AnalysisKit_AnalysisKit.bundle in this folder
            Os.setenv("PACKAGE_RESOURCE_BUNDLE_PATH", dir.absolutePath, true)
            System.loadLibrary("BANative")
            loaded = true
        }
    }

    fun call(method: String, arg: JSONObject? = null): JSONObject {
        check(loaded) { "Native.init first" }
        val out = JSONObject(String(call(method, arg?.toString()?.toByteArray()), Charsets.UTF_8))
        if (out.has("error")) throw NativeError(out.getString("error"))
        return out
    }

    @JvmStatic private external fun call(method: String, arg: ByteArray?): ByteArray

    internal fun copyAssets(context: Context, path: String, to: File) {
        val names = context.assets.list(path).orEmpty()
        if (names.isEmpty()) {  // a file
            to.parentFile?.mkdirs()
            context.assets.open(path).use { i -> to.outputStream().use { i.copyTo(it) } }
            return
        }
        to.mkdirs()
        for (n in names) copyAssets(context, "$path/$n", File(to, n))
    }
}

class NativeError(message: String) : Exception(message)
