package dev.llmat.badmintonanalysis.jobs

import org.json.JSONArray
import org.json.JSONObject

/** One recording analysed on the phone: <files>/jobs/<id>/job.json (the iPhone's DeviceJobs.Job). */
data class Job(
    val id: String,
    val filename: String,              // the recording's name as picked (results are named after it)
    val created: Long,                 // ms since 1970
    val singles: Boolean = false,
    val state: State = State.QUEUED,
    val error: String? = null,
    val sizeBytes: Long = 0,
    val durationS: Double? = null,
    val names: Map<Int, String> = emptyMap(),
    val rallyWinners: Map<Int, String> = emptyMap(),  // rally start frame -> near | far (set by hand)
    val rallyEdits: List<RallyEdit> = emptyList(),    // rally starts and ends set by hand
    val region: JSONObject? = null,
    val seconds: Map<String, Double> = emptyMap(),    // how long each step took
    val finished: Long? = null,
    val title: String = "",                          // set by the person; the file name otherwise
    val meta: Map<String, Double> = emptyMap(),       // duration, width, height, fps of the recording
    val shotAt: Long? = null,                         // when it was recorded (ms), from the file
    val namesWas: Map<Int, List<String>> = emptyMap(), // earlier names (the AI report's text is swapped to today's)
    val resultsVersion: Int = 0,                      // bumped when the results are written again
    val step: String = "calibrate",                   // the step it is on / stopped at (DeviceStep)
) {
    enum class State { QUEUED, RUNNING, PAUSED, MANUAL_COURT, DONE, FAILED }
    /** A rally's start and end set by hand; programStartS/EndS: the program's before (null: a rally it did not find). */
    data class RallyEdit(val id: String, val startS: Double, val endS: Double, val winner: String?,
                         val programStartS: Double? = null, val programEndS: Double? = null)

    val displayTitle: String get() = title.ifEmpty { filename }

    val stem: String get() = filename.substringBeforeLast('.')

    fun toJSON(): JSONObject = JSONObject().apply {
        put("id", id); put("filename", filename); put("created", created); put("singles", singles)
        put("state", state.name.lowercase()); error?.let { put("error", it) }
        put("size_bytes", sizeBytes); durationS?.let { put("duration_s", it) }
        put("names", JSONObject().apply { names.forEach { (k, v) -> put(k.toString(), v) } })
        put("rally_winners", JSONObject().apply { rallyWinners.forEach { (k, v) -> put(k.toString(), v) } })
        put("rally_edits", JSONArray().apply {
            rallyEdits.forEach { e ->
                put(JSONObject().put("id", e.id).put("start_s", e.startS).put("end_s", e.endS).apply {
                    e.winner?.let { w -> put("winner", w) }
                    e.programStartS?.let { put("program_start_s", it) }
                    e.programEndS?.let { put("program_end_s", it) }
                })
            }
        })
        region?.let { put("region", it) }
        put("seconds", JSONObject().apply { seconds.forEach { (k, v) -> put(k, v) } })
        finished?.let { put("finished", it) }
        put("title", title)
        put("meta", JSONObject().apply { meta.forEach { (k, v) -> put(k, v) } })
        shotAt?.let { put("shot_at", it) }
        put("names_was", JSONObject().apply { namesWas.forEach { (k, v) -> put(k.toString(), JSONArray(v)) } })
        put("results_version", resultsVersion)
        put("step", step)
    }

    companion object {
        fun fromJSON(o: JSONObject) = Job(
            id = o.getString("id"),
            filename = o.getString("filename"),
            created = o.getLong("created"),
            singles = o.optBoolean("singles"),
            state = runCatching { State.valueOf(o.getString("state").uppercase()) }.getOrDefault(State.QUEUED),
            error = o.optString("error").ifEmpty { null },
            sizeBytes = o.optLong("size_bytes"),
            durationS = if (o.has("duration_s")) o.getDouble("duration_s") else null,
            names = o.optJSONObject("names")?.let { n -> n.keys().asSequence().mapNotNull { k -> k.toIntOrNull()?.let { it to n.getString(k) } }.toMap() } ?: emptyMap(),
            rallyWinners = o.optJSONObject("rally_winners")?.let { n -> n.keys().asSequence().mapNotNull { k -> k.toIntOrNull()?.let { it to n.getString(k) } }.toMap() } ?: emptyMap(),
            rallyEdits = o.optJSONArray("rally_edits")?.let { a ->
                (0 until a.length()).map { a.getJSONObject(it) }.map {
                    RallyEdit(it.optString("id").ifEmpty { "e" + it.getDouble("start_s") }, it.getDouble("start_s"), it.getDouble("end_s"),
                        it.optString("winner").ifEmpty { null },
                        if (it.has("program_start_s")) it.getDouble("program_start_s") else null,
                        if (it.has("program_end_s")) it.getDouble("program_end_s") else null)
                }
            } ?: emptyList(),
            region = o.optJSONObject("region"),
            seconds = o.optJSONObject("seconds")?.let { s -> s.keys().asSequence().associateWith { s.getDouble(it) } } ?: emptyMap(),
            finished = if (o.has("finished")) o.getLong("finished") else null,
            title = o.optString("title"),
            meta = o.optJSONObject("meta")?.let { m -> m.keys().asSequence().associateWith { m.getDouble(it) } } ?: emptyMap(),
            shotAt = if (o.has("shot_at")) o.getLong("shot_at") else null,
            namesWas = o.optJSONObject("names_was")?.let { n ->
                n.keys().asSequence().mapNotNull { k -> k.toIntOrNull()?.let { id -> id to n.getJSONArray(k).let { a -> (0 until a.length()).map { a.getString(it) } } } }.toMap()
            } ?: emptyMap(),
            resultsVersion = o.optInt("results_version"),
            step = o.optString("step", "calibrate"),
        )
    }
}

/** The steps the app shows, in order (the iPhone's DeviceStep), with their share of the whole for the progress ring. */
object Steps {
    val all = listOf("calibrate", "background", "frames", "people", "shuttle", "strokes", "points", "technique", "pictures", "shots", "video")
    private val weight = mapOf("calibrate" to 0.03, "background" to 0.07, "frames" to 0.70, "people" to 0.02, "shuttle" to 0.02,
        "strokes" to 0.03, "points" to 0.01, "technique" to 0.01, "shots" to 0.03, "pictures" to 0.02, "video" to 0.06)
    fun overall(step: String, fraction: Double, done: Boolean): Double {
        if (done) return 1.0
        var p = 0.0
        for (s in all) {
            if (s == step) { p += (weight[s] ?: 0.0) * fraction.coerceIn(0.0, 1.0); break }
            p += weight[s] ?: 0.0
        }
        return p.coerceAtMost(1.0)
    }
}

/** What a running job is doing now (Native "analysisProgress", the video step's progress). */
data class JobProgress(val step: String, val fraction: Double, val detail: String, val fps: Double? = null, val etaS: Double? = null)
