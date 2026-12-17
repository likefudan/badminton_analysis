package dev.llmat.badmintonanalysis.jobs

import android.content.Context
import dev.llmat.badmintonanalysis.ui.tr
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * The analysis models are not in the app: before the first analysis they are downloaded (the iPhone's ModelStore):
 *
 *  - GET <base>/models/android/manifest names the current version and every file (path, size, sha256)
 *    (published by scripts/android/publish_android_models.py; the iPhone's /models/manifest is separate);
 *  - each file goes to <files>/models/download/<version>/<path>, a cut-off one continues where it stopped
 *    (HTTP Range, `.part`), and is checked against its sha256;
 *  - only when all are there and checked, the folder becomes <files>/models/<version>/ (with `.complete`);
 *    other versions are then removed.
 *
 * A new version on the server is taken only before a new analysis starts (`update`); a paused one goes on with
 * the models it has. Without network an installed version is used as it is.
 *
 * Blocking calls: from a worker thread (AnalysisService). One download at a time in the process.
 */
object ModelDownload {
    const val BASE = "https://ba.llmat.dev/api/v1"
    /** About how big the set is (the analyze page says so before the manifest is read). */
    const val APPROX_BYTES = 136_765_248L

    data class State(val phase: Phase = Phase.IDLE, val received: Long = 0, val total: Long = 0, val error: String? = null) {
        val fraction: Double get() = if (total > 0) received.toDouble() / total else 0.0
    }
    enum class Phase { IDLE, CHECKING, DOWNLOADING, INSTALLING, READY, FAILED }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state
    private val lock = Any()

    /** The installed version's folder (downloaded and checked), if any. */
    fun installed(ctx: Context): File? = ModelStore(ctx).root.listFiles()
        ?.filter { it.isDirectory && File(it, ".complete").exists() }?.maxByOrNull { File(it, ".complete").lastModified() }

    /**
     * The models to analyse with, downloading them if needed. `update`: also take a newer version from the server
     * (a new analysis); without network the installed one is used. `stopped` is checked between chunks.
     */
    fun ensureReady(ctx: Context, update: Boolean, stopped: () -> Boolean = { false }, base: String = BASE): File = synchronized(lock) {
        val have = installed(ctx)
        if (have != null && !update) { _state.value = State(Phase.READY); return have }
        try {
            _state.value = State(Phase.CHECKING)
            val m = try { JSONObject(get("$base/models/android/manifest")) } catch (e: Exception) {
                if (have != null) { _state.value = State(Phase.READY); return have }  // no network: go on with what is installed
                throw e
            }
            val version = m.getString("version")
            if (have != null && have.name == version) { _state.value = State(Phase.READY); return have }
            val files = m.getJSONArray("files").let { a -> (0 until a.length()).map { a.getJSONObject(it) } }
            val total = files.sumOf { it.getLong("size") }
            val root = ModelStore(ctx).root
            val dl = File(root, "download/$version").apply { mkdirs() }
            fun have(f: JSONObject) = File(dl, f.getString("path")).let { d -> if (d.exists()) d.length() else File(d.path + ".part").let { if (it.exists()) it.length() else 0 } }
            val free = root.usableSpace
            val need = total - files.sumOf(::have)
            if (need > free - 200L * 1_048_576) throw UserError(tr("手机空间不够：分析模型要约 %d MB，现在只剩 %d MB", need / 1_048_576, free / 1_048_576))
            var received = files.sumOf(::have)
            _state.value = State(Phase.DOWNLOADING, received, total)
            for (f in files) {
                val path = f.getString("path")
                val size = f.getLong("size")
                val dst = File(dl, path)
                if (dst.exists() && dst.length() == size) continue
                dst.parentFile?.mkdirs()
                val part = File(dst.path + ".part")
                var tries = 0
                while ((if (part.exists()) part.length() else 0) < size) {
                    if (stopped()) throw InterruptedException()
                    val have = if (part.exists()) part.length() else 0
                    try {
                        val c = URL("$base/models/files/$version/$path").openConnection() as HttpURLConnection
                        c.connectTimeout = 20_000; c.readTimeout = 60_000
                        c.setRequestProperty("user-agent", "badminton-android")
                        if (have > 0) c.setRequestProperty("Range", "bytes=$have-")
                        val code = c.responseCode
                        if (code == 429) throw UserError(tr("下载得太频繁，请过一分钟再试"))
                        if (code != 200 && code != 206) throw UserError(tr("下载模型失败（%d）", code))
                        val append = code == 206
                        if (!append) received -= have  // the server sent it all again
                        c.inputStream.use { i -> FileOutputStream(part, append).use { o ->
                            val buf = ByteArray(1 shl 16)
                            while (true) {
                                if (stopped()) throw InterruptedException()
                                val n = i.read(buf); if (n < 0) break
                                o.write(buf, 0, n); received += n
                                _state.value = State(Phase.DOWNLOADING, received, total)
                            }
                        } }
                    } catch (e: IOException) {
                        if (++tries >= 6) throw UserError(tr("下载模型时网络断了，再试一次会从断的地方接着下（%s）", e.message ?: ""))
                        Thread.sleep(2000L * tries)
                    }
                }
                if (sha256(part) != f.getString("sha256")) { part.delete(); received -= size; throw UserError(tr("下载的分析模型校验不对，请再试一次")) }
                if (!part.renameTo(dst)) throw IOException("rename")
            }
            _state.value = State(Phase.INSTALLING, total, total)
            val target = File(root, version)
            target.deleteRecursively()
            if (!dl.renameTo(target)) throw IOException("move")
            File(target, ".complete").writeText(version)
            root.listFiles()?.filter { it.isDirectory && it.name != version }?.forEach { it.deleteRecursively() }
            _state.value = State(Phase.READY, total, total)
            return target
        } catch (e: InterruptedException) {
            _state.value = _state.value.copy(phase = Phase.IDLE)
            throw e
        } catch (e: UserError) {
            _state.value = _state.value.copy(phase = Phase.FAILED, error = e.message)
            throw e
        } catch (e: Exception) {
            val msg = tr("下载不了分析模型：%s", e.message ?: e.javaClass.simpleName)
            _state.value = _state.value.copy(phase = Phase.FAILED, error = msg)
            throw UserError(msg)
        }
    }

    class UserError(message: String) : Exception(message)

    private fun get(url: String): String {
        val c = URL(url).openConnection() as HttpURLConnection
        c.connectTimeout = 20_000; c.readTimeout = 20_000
        c.setRequestProperty("user-agent", "badminton-android")
        if (c.responseCode != 200) throw IOException("HTTP ${c.responseCode}")
        return c.inputStream.bufferedReader().readText()
    }

    fun sha256(f: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        f.inputStream().use { i -> val b = ByteArray(1 shl 16); while (true) { val n = i.read(b); if (n < 0) break; md.update(b, 0, n) } }
        return md.digest().joinToString("") { "%02x".format(it) }
    }
}
