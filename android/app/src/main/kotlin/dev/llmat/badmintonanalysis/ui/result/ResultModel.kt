package dev.llmat.badmintonanalysis.ui.result

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.llmat.badmintonanalysis.jobs.Job
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.Night
import org.json.JSONObject
import java.io.File

/**
 * One recording's result files on this phone (the iPhone's ResultModel): movement.json (overview), technique.json
 * (逐拍分析), points.json + the person's rally calls and hand-set rally spans, strokes.json, spots.json (跑位),
 * coach.json / findings.json (教练报告), cut.json (which rallies the rally videos hold), plus the result videos.
 * Compose state: the result page redraws when any of it changes.
 */
class ResultModel(private val ctx: Context, val jobId: String) {
    enum class Tab { OVERVIEW, STROKES, CARDS, REVIEW }

    private val store = JobStore.get(ctx)
    var tab by mutableStateOf(Tab.OVERVIEW)
    var movement by mutableStateOf<JSONObject?>(null); private set
    var technique by mutableStateOf<JSONObject?>(null); private set
    var points by mutableStateOf<JSONObject?>(null); private set
    var cut by mutableStateOf<JSONObject?>(null); private set
    var strokes by mutableStateOf<JSONObject?>(null); private set
    var spots by mutableStateOf<JSONObject?>(null); private set
    var coach by mutableStateOf<JSONObject?>(null); private set
    var findings by mutableStateOf<JSONObject?>(null); private set
    var summary by mutableStateOf<JSONObject?>(null); private set
    /** Bumped when a time is tapped: the page scrolls back to the player at the top. */
    var seekTick by mutableIntStateOf(0)
    private var loadedKey = ""

    val job: Job? get() = store.jobs.value.firstOrNull { it.id == jobId }
    val resultsDir: File get() = store.results(jobId)
    val stem: String get() = job?.stem ?: ""

    /** A result file by its short name (movement.json, cover.jpg, rallies.mp4, full.mp4 …), or null. */
    fun file(name: String): File? {
        if (name == "full.mp4") return store.full(jobId).takeIf { it.exists() }
        return File(resultsDir, "$stem.$name").takeIf { it.exists() } ?: File(resultsDir, name).takeIf { it.exists() }
    }

    /** The rallies and points with this phone's calls and hand-set spans. */
    val table: RallyTable?
        get() = points?.let { RallyTable(it, job?.rallyWinners ?: emptyMap(), job?.rallyEdits ?: emptyList()) }

    /** Every hit's time (s). */
    val hitTimes: List<Double>
        get() = strokes?.optJSONArray("strokes")?.let { a -> (0 until a.length()).mapNotNull { a.getJSONObject(it).optDouble("time_s").takeIf { t -> !t.isNaN() } } } ?: emptyList()

    /** Names: typed on the result page > baked into the results (「球员 1」, translated). */
    fun names(): Map<String, String> {
        val n = mutableMapOf<String, String>()
        movement?.optJSONArray("players")?.let { a ->
            for (i in 0 until a.length()) {
                val p = a.getJSONObject(i)
                val id = p.optString("id"); val name = p.optString("name")
                if (id.isNotEmpty() && name.isNotEmpty()) n[id] = L10n.name(name)
            }
        }
        job?.names?.forEach { (k, v) -> n[k.toString()] = v }
        return n
    }

    fun name(id: String?): String = id?.let { names()[it] ?: L10n.player(it) } ?: ""

    /** Reads the files again when they changed (results_version, sizes). */
    fun load() {
        val key = (resultsDir.listFiles()?.sortedBy { it.name }?.joinToString("|") { "${it.name}:${it.length()}" } ?: "") + "|" + (job?.resultsVersion ?: 0)
        if (key == loadedKey) return
        loadedKey = key
        fun doc(name: String): JSONObject? = file(name)?.let { runCatching { JSONObject(it.readText()) }.getOrNull() }
        movement = doc("movement.json")
        technique = doc("technique.json")
        points = doc("points.json")
        cut = doc("cut.json")
        strokes = doc("strokes.json")
        spots = doc("spots.json")
        coach = doc("coach.json")
        findings = doc("findings.json")
        summary = doc("review.summary.json")
    }

    // the person's calls, saved at once (worked into the statistics by 「重跑后处理」 when the page closes)
    var dirty = false; private set

    fun setWinner(r: RallyTable.Row, winner: String) {
        val frame = r.labelFrame ?: r.lastFrame
        store.update(jobId) { j ->
            j.copy(rallyWinners = j.rallyWinners + (frame to winner),
                rallyEdits = j.rallyEdits.map { if (it.id == r.editId) it.copy(winner = winner) else it })
        }
        dirty = true
    }

    fun saveEdit(e: Job.RallyEdit) {
        store.update(jobId) { j -> j.copy(rallyEdits = j.rallyEdits.filter { it.id != e.id && !(it.startS < e.endS && e.startS < it.endS) } + e) }
        dirty = true
    }

    fun undoEdit(id: String) {
        store.update(jobId) { j -> j.copy(rallyEdits = j.rallyEdits.filter { it.id != id }) }
        dirty = true
    }

    fun setNames(names: Map<Int, String>) {
        store.update(jobId) { j ->
            val was = j.namesWas.toMutableMap()
            for ((id, old) in j.names) if (names[id] != old) was[id] = ((was[id] ?: emptyList()) + old).distinct()
            j.copy(names = names.filterValues { it.isNotBlank() }, namesWas = was)
        }
        dirty = true
    }

    fun rename(title: String) = store.update(jobId) { it.copy(title = title.trim()) }

    /** The calls and names are in the statistics now (「重跑后处理」 started). */
    fun markClean() { dirty = false }

    /** Names as baked into the results (「球员 1」, untranslated). */
    fun bakedNames(): Map<String, String> {
        val n = mutableMapOf<String, String>()
        movement?.optJSONArray("players")?.let { a ->
            for (i in 0 until a.length()) a.getJSONObject(i).let { p -> p.optString("id").takeIf { it.isNotEmpty() }?.let { id -> p.optString("name").takeIf { it.isNotEmpty() }?.let { n[id] = it } } }
        }
        return n
    }

    val fps: Double get() = points?.optDouble("fps", 30.0)?.takeIf { !it.isNaN() && it > 0 } ?: 30.0

    /** Rallies whose call does not match who served next (the winner of a point serves the next one). */
    fun serveClashes(t: RallyTable): List<RallyTable.ServeClash> {
        val hits = strokes?.optJSONArray("strokes")?.let { a ->
            (0 until a.length()).mapNotNull { i -> a.getJSONObject(i).let { h -> h.optDouble("time_s").takeIf { !it.isNaN() }?.let { it to h.str("side") } } }
        } ?: emptyList()
        return t.serveClashes(t.servers(hits, fps))
    }

    // MARK: the main video (the iPhone's ResultModel extension in NightResultView.swift)

    /** The player at the top of the result page (set by the page; other tabs call playMain / seek). */
    var main: ResultPlayer? = null

    /** Which video the top player shows: the whole recording on the phone (full.mp4); else the rally videos. */
    fun mainVideo(): String? = listOf(FULL, "combined.mp4", "skeleton.mp4", "rallies.mp4", "longest.mp4").firstOrNull { file(it) != null }

    /** Second t of the recording in this video: the rally videos only hold the rallies (cut.json), whole videos need no change. */
    fun videoTime(name: String, t: Double): Double {
        val clips = cutClips(name) ?: return maxOf(0.0, t)
        var at = 0.0
        for (c in clips) {
            if (t < c.first) return at
            if (t <= c.second) return at + (t - c.first)
            at += c.second - c.first
        }
        return maxOf(0.0, at - 0.05)
    }

    /** The parts of the recording a rally video is made of ([start, end] s); null for a whole video (RallyCut.plan). */
    fun cutClips(name: String): List<Pair<Double, Double>>? {
        if (name != "rallies.mp4" && name != "longest.mp4") return null
        fun spans(a: org.json.JSONArray?, pair: (Any?) -> Pair<Double, Double>?) = a?.let { (0 until it.length()).mapNotNull { i -> pair(it.opt(i)) } } ?: emptyList()
        var all = spans(movement?.optJSONArray("rallies")) { r ->
            (r as? JSONObject)?.let { o -> o.optDouble("start_s").takeIf { !it.isNaN() }?.let { a -> o.optDouble("end_s").takeIf { !it.isNaN() }?.let { a to it } } }
        }
        var post = CUT_POST_S
        var duration = movement?.optDouble("duration_s")?.takeIf { !it.isNaN() }
        val c = cut
        if (c != null && c.optString("schema") == "badminton.cut/1") {
            all = spans(c.optJSONArray("rallies")) { r ->
                (r as? org.json.JSONArray)?.takeIf { it.length() == 2 }?.let { p -> p.optDouble(0).takeIf { !it.isNaN() }?.let { a -> p.optDouble(1).takeIf { !it.isNaN() }?.let { a to it } } }
            }
            post = c.optDouble("post_s").takeIf { !it.isNaN() } ?: CUT_POST_S
            duration = c.optDouble("duration_s").takeIf { !it.isNaN() }
        }
        if (name == "longest.mp4") {
            val idx = all.indices.sortedWith(compareBy<Int>({ all[it].first - all[it].second }, { it })).take(CUT_TOP).sorted()
            return cutPlan(idx.map { all[it] }, duration, post)
        }
        return cutPlan(all, duration, post)
    }

    /** Whether second t of the recording is in this video (old rally videos left some rallies out). */
    fun inMainVideo(name: String, t: Double): Boolean = cutClips(name)?.any { it.first <= t && t <= it.second } ?: true

    /** How long the main video is, about (before the player has read it). */
    fun mainDuration(name: String): Double =
        cutClips(name)?.sumOf { it.second - it.first } ?: movement?.optDouble("duration_s")?.takeIf { !it.isNaN() } ?: job?.meta?.get("duration") ?: 0.0

    /** Plays the top video from second t of the recording; the page scrolls back up to it. */
    fun playMain(t: Double) {
        val name = mainVideo() ?: return
        val p = main ?: return
        p.seek(videoTime(name, t), exact = true)
        p.play()
        seekTick += 1
    }

    /** 「点时间跳到视频」: from 1.5 s before. */
    fun seek(t: Double) = playMain(t - 1.5)

    fun pauseAll() { main?.pause() }

    /** The rallies on the whole-recording timeline (dead-ball runs left out). */
    fun fullSpans(t: RallyTable): List<FullSpan> = t.rows.indices.mapNotNull { i ->
        val r = t.rows[i]
        if (r.deadBall) null
        else FullSpan(i, r.n, r.hits, r.startS, maxOf(r.endS, r.startS + 0.3), rallyColor(r, Night.unjudged), r.editId != null)
    }

    /** The cells of the rally-video timeline: each rally's start in the top video. */
    fun timelineSpans(t: RallyTable, name: String): List<TimelineSpan> =
        t.rows.filter { !it.deadBall }.map { r -> TimelineSpan(r.n, r.hits, videoTime(name, r.startS - 1), rallyColor(r, Night.unjudged)) }

    companion object {
        const val FULL = "full.mp4"
        private const val CUT_PRE_S = 2.0
        private const val CUT_POST_S = 1.0
        private const val CUT_MERGE_GAP_S = 1.0
        private const val CUT_TOP = 3

        /** RallyCut.plan: pad each rally and join clips that touch. */
        fun cutPlan(rallies: List<Pair<Double, Double>>, durationS: Double?, postS: Double): List<Pair<Double, Double>> {
            val items = rallies.withIndex().sortedWith(compareBy({ it.value.first }, { it.index })).map { it.value }
            val clips = mutableListOf<Pair<Double, Double>>()
            for (r in items) {
                val a = maxOf(0.0, r.first - CUT_PRE_S)
                var b = r.second + postS
                if (durationS != null) b = minOf(b, durationS)
                if (b <= a) continue
                val last = clips.lastOrNull()
                if (last != null && a - last.second < CUT_MERGE_GAP_S) clips[clips.size - 1] = last.first to maxOf(last.second, b)
                else clips += a to b
            }
            return clips
        }

        /** A rally's colour: who won (counted calls only), else `none`. */
        fun rallyColor(r: RallyTable.Row, none: androidx.compose.ui.graphics.Color = Night.muted): androidx.compose.ui.graphics.Color {
            val w = r.winnerSide ?: return none
            return if (r.confidence in RallyTable.COUNTED) Night.side(w) else none
        }
    }
}
