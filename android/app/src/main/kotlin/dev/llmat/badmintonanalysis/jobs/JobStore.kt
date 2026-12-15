package dev.llmat.badmintonanalysis.jobs

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONObject
import java.io.File
import java.util.UUID

/**
 * The jobs on this phone: <files>/jobs/<id>/ with job.json, the copy of the recording (source.<ext>, removed when
 * the analysis is done), checkpoint.json and the logs (Swift), results/ and full.mp4. Nothing leaves the phone.
 */
class JobStore private constructor(private val ctx: Context) {
    val root = File(ctx.filesDir, "jobs").apply { mkdirs() }
    private val _jobs = MutableStateFlow(load())
    val jobs: StateFlow<List<Job>> = _jobs
    private val _progress = MutableStateFlow<Map<String, JobProgress>>(emptyMap())
    val progress: StateFlow<Map<String, JobProgress>> = _progress

    fun dir(id: String) = File(root, id)
    fun source(job: Job): File? = dir(job.id).listFiles { f -> f.name.startsWith("source.") }?.firstOrNull()
    fun results(id: String) = File(dir(id), "results")
    fun full(id: String) = File(dir(id), "full.mp4")
    fun result(job: Job, suffix: String): File? = File(results(job.id), "${job.stem}.$suffix").takeIf { it.exists() }
    fun picture(job: Job, name: String): File? = File(results(job.id), name).takeIf { it.exists() }

    private fun load(): List<Job> = root.listFiles()?.mapNotNull { d ->
        val f = File(d, "job.json")
        if (!f.exists()) null else runCatching { Job.fromJSON(JSONObject(f.readText())) }.getOrNull()
    }?.map { if (it.state == Job.State.RUNNING) it.copy(state = Job.State.QUEUED) else it }  // the app was stopped mid-run: go on
        ?.sortedByDescending { it.created } ?: emptyList()

    fun get(id: String) = _jobs.value.firstOrNull { it.id == id }

    @Synchronized fun save(job: Job) {
        val d = dir(job.id).apply { mkdirs() }
        val tmp = File(d, "job.json.tmp")
        tmp.writeText(job.toJSON().toString(1))
        tmp.renameTo(File(d, "job.json"))
        _jobs.value = (_jobs.value.filter { it.id != job.id } + job).sortedByDescending { it.created }
    }

    @Synchronized fun update(id: String, f: (Job) -> Job) { get(id)?.let { save(f(it)) } }

    fun setProgress(id: String, p: JobProgress?) {
        _progress.value = if (p == null) _progress.value - id else _progress.value + (id to p)
    }

    /**
     * The recording's file name. The photo picker gives only a number ("1000000018", no extension): then a name
     * from when it was filmed (VID_20261215_0231.mp4), as the camera app would have called it.
     */
    fun pickedName(ctx: Context, uri: Uri): String {
        var name = ""
        runCatching { ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) name = c.getString(0) ?: "" } }
        if (name.contains('.') && !name.substringBeforeLast('.').all { it.isDigit() }) return name
        val ext = when (ctx.contentResolver.getType(uri)) { "video/quicktime" -> "mov"; "video/x-matroska" -> "mkv"; else -> "mp4" }
        val at = runCatching { android.media.MediaMetadataRetriever().use { r -> r.setDataSource(ctx, uri)
            r.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DATE) } }.getOrNull()
            ?.let { runCatching { java.text.SimpleDateFormat("yyyyMMdd'T'HHmmss", java.util.Locale.ROOT).apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
                .parse(it.take(15)) }.getOrNull() }
            ?.takeIf { it.time > 978_307_200_000 }  // a 1904/1970 "no date" in the file
            ?: runCatching { ctx.contentResolver.query(uri, arrayOf("date_taken"), null, null, null)?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) java.util.Date(c.getLong(0)) else null } }.getOrNull()
            ?: java.util.Date()
        return "VID_" + java.text.SimpleDateFormat("yyyyMMdd_HHmm", java.util.Locale.ROOT).format(at) + "." + ext
    }

    /** Copies a picked recording into a new job (the picker's permission does not last). */
    fun add(uri: Uri, singles: Boolean, names: Map<Int, String> = emptyMap(), region: JSONObject? = null): Job {
        var name = "video.mp4"
        var size = 0L
        ctx.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
            if (c.moveToFirst()) size = c.getLong(0)
        }
        name = pickedName(ctx, uri)
        val id = UUID.randomUUID().toString().substring(0, 8)
        val d = dir(id).apply { mkdirs() }
        val ext = name.substringAfterLast('.', "mp4").lowercase()
        val src = File(d, "source.$ext")
        ctx.contentResolver.openInputStream(uri)!!.use { i -> src.outputStream().use { i.copyTo(it, 1 shl 20) } }
        val (meta, shotAt) = probe(src)
        val job = Job(id = id, filename = name, created = System.currentTimeMillis(), singles = singles, sizeBytes = size, names = names,
            region = region, meta = meta, shotAt = shotAt)
        save(job)
        return job
    }

    /** duration, width, height (upright), fps of a recording, and when it was recorded. */
    fun probe(f: File): Pair<Map<String, Double>, Long?> {
        val r = android.media.MediaMetadataRetriever()
        return try {
            r.setDataSource(f.path)
            fun k(key: Int) = r.extractMetadata(key)
            val w = k(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toDoubleOrNull()
            val h = k(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toDoubleOrNull()
            val rot = k(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            val dur = k(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)?.toDoubleOrNull()?.div(1000)
            val frames = k(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)?.toDoubleOrNull()
            val m = buildMap {
                dur?.let { put("duration", it) }
                if (w != null && h != null) { put("width", if (rot % 180 == 0) w else h); put("height", if (rot % 180 == 0) h else w) }
                if (frames != null && dur != null && dur > 0) put("fps", frames / dur)
            }
            val date = k(android.media.MediaMetadataRetriever.METADATA_KEY_DATE)?.let { parseDate(it) }
            m to (date ?: f.lastModified())
        } catch (e: Exception) { emptyMap<String, Double>() to null } finally { r.release() }
    }

    private fun parseDate(s: String): Long? = runCatching {
        java.text.SimpleDateFormat("yyyyMMdd'T'HHmmss.SSS'Z'", java.util.Locale.ROOT).apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }.parse(s)?.time
    }.getOrNull()?.takeIf { it > 0 }

    /** Removes a job and all its files. */
    fun delete(id: String) {
        dir(id).deleteRecursively()
        _jobs.value = _jobs.value.filter { it.id != id }
        setProgress(id, null)
    }

    companion object {
        @Volatile private var shared: JobStore? = null
        fun get(ctx: Context): JobStore = shared ?: synchronized(this) { shared ?: JobStore(ctx.applicationContext).also { shared = it } }
    }
}
