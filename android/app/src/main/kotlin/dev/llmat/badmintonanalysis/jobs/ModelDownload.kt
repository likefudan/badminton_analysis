package dev.llmat.badmintonanalysis.jobs

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * Downloads the analysis models once (the iPhone's ModelStore): GET <base>/models/manifest?platform=android names
 * the version and every file (path, size, sha256); each file goes to <files>/models/download/<version>/, a cut-off
 * file continues where it stopped (HTTP Range), is checked against its sha256, and only a complete, checked version
 * is moved to <files>/models/<version>/ (ModelStore uses the newest complete one); older versions are removed.
 *
 * Not live yet: the server does not publish the Android (.tflite) set (that needs the owner's OK); until then the
 * models are adb-pushed for development (README).
 */
class ModelDownload(private val ctx: Context, private val base: String = BASE) {
    data class State(val phase: String = "idle", val received: Long = 0, val total: Long = 0, val error: String? = null)
    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state

    /** Blocking: call off the main thread. */
    fun run() {
        try {
            _state.value = State("checking")
            val m = JSONObject(get("$base/models/manifest?platform=android"))
            val version = m.getString("version")
            val files = m.getJSONArray("files").let { a -> (0 until a.length()).map { a.getJSONObject(it) } }
            val total = files.sumOf { it.getLong("size") }
            val root = ModelStore(ctx).root
            val dl = File(root, "download/$version").apply { mkdirs() }
            var received = files.sumOf { f -> File(dl, f.getString("path")).let { if (it.exists()) it.length() else File(it.path + ".part").let { p -> if (p.exists()) p.length() else 0 } } }
            _state.value = State("downloading", received, total)
            for (f in files) {
                val path = f.getString("path")
                val dst = File(dl, path)
                if (dst.exists() && dst.length() == f.getLong("size")) continue
                dst.parentFile?.mkdirs()
                val part = File(dst.path + ".part")
                var tries = 0
                while (true) {
                    val have = if (part.exists()) part.length() else 0
                    if (have >= f.getLong("size")) break
                    try {
                        val c = URL("$base/models/files/$version/$path").openConnection() as HttpURLConnection
                        c.connectTimeout = 20_000; c.readTimeout = 60_000
                        if (have > 0) c.setRequestProperty("Range", "bytes=$have-")
                        val code = c.responseCode
                        if (code !in listOf(200, 206)) throw IllegalStateException("HTTP $code")
                        val append = code == 206
                        if (!append && have > 0) { received -= have }
                        c.inputStream.use { i -> FileOutputStream(part, append).use { o ->
                            val buf = ByteArray(1 shl 16)
                            while (true) { val n = i.read(buf); if (n < 0) break; o.write(buf, 0, n); received += n; _state.value = State("downloading", received, total) }
                        } }
                    } catch (e: Exception) {
                        if (++tries >= 6) throw e
                        Thread.sleep(2000L * tries)
                    }
                }
                if (sha256(part) != f.getString("sha256")) { part.delete(); throw IllegalStateException("sha256") }
                part.renameTo(dst)
            }
            _state.value = State("installing", total, total)
            val target = File(root, version)
            target.deleteRecursively()
            if (!dl.renameTo(target)) throw IllegalStateException("move")
            root.listFiles()?.filter { it.isDirectory && it.name != version && it.name != "download" }?.forEach { it.deleteRecursively() }
            _state.value = State("ready", total, total)
        } catch (e: Exception) {
            _state.value = _state.value.copy(phase = "failed", error = e.message)
        }
    }

    private fun get(url: String): String {
        val c = URL(url).openConnection() as HttpURLConnection
        c.connectTimeout = 20_000; c.readTimeout = 20_000
        if (c.responseCode != 200) throw IllegalStateException("HTTP ${c.responseCode}")
        return c.inputStream.bufferedReader().readText()
    }

    companion object {
        const val BASE = "https://ba.llmat.dev/api/v1"
        fun sha256(f: File): String {
            val md = MessageDigest.getInstance("SHA-256")
            f.inputStream().use { i -> val b = ByteArray(1 shl 16); while (true) { val n = i.read(b); if (n < 0) break; md.update(b, 0, n) } }
            return md.digest().joinToString("") { "%02x".format(it) }
        }
    }
}
