package dev.llmat.badmintonanalysis.ui.result

import dev.llmat.badmintonanalysis.jobs.Job
import org.json.JSONObject
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 回合和得失分 (points.json) with the person's 「谁赢」 calls and hand-set starts and ends applied on the spot:
 * the iPhone's RallyTable (ios/BadmintonAnalysis/Results/RallyTable.swift), the website's applyRallyLabels.
 */
class RallyTable(doc: JSONObject, labels: Map<Int, String>, edits: List<Job.RallyEdit> = emptyList()) {
    class Row(
        val raw: JSONObject?,
        var startS: Double, var endS: Double, var hits: Int, val lastFrame: Int,
        val lastSide: String?, val lastPlayer: String?, val lastType: String, val lastNeedsReview: Boolean,
        val programDead: Boolean, var winnerSide: String?, var confidence: String?, var deadBall: Boolean,
        var labelFrame: Int? = null, var labelWinner: String? = null, var n: Int = 0,
        var ending: String? = null, var errorKind: String? = null, var errorHow: String? = null,
        var editId: String? = null, var programStartS: Double, var programEndS: Double, var programFound: Boolean = true,
    )
    class Player(val raw: JSONObject, val id: String, val side: String?) { var winners = 0; var errors = 0; var unforced = 0; var forced = 0 }
    data class ServeClash(val rally: Int, val next: Int, val nextN: Int, val won: String, val served: String)

    val rows = mutableListOf<Row>()
    val players = mutableListOf<Player>()
    val sides = mutableMapOf("near" to 0, "far" to 0)
    var total = 0; private set
    var judged = 0; private set
    var labelled = 0; private set

    init {
        val fps = doc.optDouble("fps", 30.0).let { if (it.isNaN()) 30.0 else it }
        val rallies = doc.optJSONArray("rallies")?.let { a -> (0 until a.length()).map { a.getJSONObject(it) } } ?: emptyList()
        for (r in rallies) {
            val base = r.optJSONObject("program") ?: r
            val last = r.optJSONObject("last_hit") ?: JSONObject()
            val a = r.optDouble("start_s", 0.0).orZero()
            val b = r.optDouble("end_s").let { if (it.isNaN()) last.optDouble("time_s", a).orElse(a) else it }
            rows += Row(r, a, max(a, b), r.optInt("hits"), last.optInt("frame"), last.str("side"), last.str("player_id"),
                last.optString("type"), last.truthy("needs_review"), base.truthy("dead_ball"), base.str("winner_side"),
                base.str("confidence"), base.truthy("dead_ball"), programStartS = a, programEndS = max(a, b))
        }
        lay(edits, rows, fps)
        for ((frame, winner) in labels) {
            if (rows.isEmpty()) continue
            val best = rows.indices.minBy { abs(rows[it].lastFrame - frame) }
            if (abs(rows[best].lastFrame - frame) > 1.5 * fps) continue
            val edited = rows[best].raw?.optJSONObject("edited")
            if (winner == "none" && (rows[best].editId != null || edited != null)) {
                val byHand = edits.firstOrNull { it.id == rows[best].editId }?.winner ?: edited?.str("winner_side")
                if (byHand == null) continue
            }
            rows[best].apply { labelFrame = frame; labelWinner = winner; confidence = "manual"; deadBall = winner == "none"; winnerSide = if (winner == "none") null else winner }
        }
        for (r in rows) {
            if (r.labelFrame != null) continue
            val w = edits.firstOrNull { it.id == r.editId }?.winner ?: r.raw?.optJSONObject("edited")?.str("winner_side") ?: continue
            r.labelWinner = w; r.confidence = "manual"; r.deadBall = w == "none"; r.winnerSide = if (w == "none") null else w
        }
        var n = 0
        for (r in rows) {
            if (r.deadBall) r.n = 0 else { n += 1; r.n = n }
            val w = r.winnerSide; val side = r.lastSide
            if (!r.deadBall && w != null && side != null) {
                if (w == side) r.ending = "winner" else {
                    r.ending = "error"
                    val orig = rallies.firstOrNull { it.optJSONObject("last_hit")?.optInt("frame") == r.lastFrame }
                    val origErr = orig?.optJSONObject("error")
                    val how = if (origErr != null && orig.str("winner_side") == w) origErr.str("how") else null
                    r.errorKind = r.raw?.str("error_kind_if_lost") ?: origErr?.str("kind") ?: "unforced"
                    r.errorHow = how
                }
            }
        }
        doc.optJSONArray("players")?.let { a -> for (i in 0 until a.length()) a.getJSONObject(i).let { players += Player(it, it.optString("id", "?"), it.str("side")) } }
        for (r in rows) {
            if (r.deadBall) continue
            val w = r.winnerSide ?: continue
            if (r.confidence !in COUNTED) continue
            sides[w] = (sides[w] ?: 0) + 1
            val e = r.ending ?: continue
            val p = players.firstOrNull { it.id == r.lastPlayer } ?: continue
            if (e == "winner") p.winners += 1 else { p.errors += 1; if (r.errorKind == "forced") p.forced += 1 else p.unforced += 1 }
        }
        val real = rows.filter { !it.deadBall }
        total = real.size
        judged = real.count { it.winnerSide != null && it.confidence in COUNTED }
        labelled = rows.count { it.labelFrame != null }
    }

    /** Each rally's server (side of its first hit, where the serve was seen), by the rally's last hit's frame. */
    fun servers(hits: List<Pair<Double, String?>>, fps: Double): Map<Int, String> {
        val sorted = hits.sortedBy { it.first }
        val out = mutableMapOf<Int, String>()
        for (r in rows) {
            if (r.deadBall || r.hits <= 0 || r.raw?.truthy("serve_seen") != true) continue
            val last = r.lastFrame / max(1.0, fps)
            val first = sorted.firstOrNull { it.first >= r.startS - 0.3 && it.first <= last + 0.01 } ?: continue
            out[r.lastFrame] = first.second ?: continue
        }
        return out
    }

    /** Rallies whose (counted) winner is not the side that served the next rally, within serveGapS. */
    fun serveClashes(servers: Map<Int, String>): List<ServeClash> {
        val real = rows.filter { !it.deadBall }
        return real.zipWithNext().mapNotNull { (a, b) ->
            val won = a.winnerSide ?: return@mapNotNull null
            if (a.confidence !in COUNTED) return@mapNotNull null
            val served = servers[b.lastFrame] ?: return@mapNotNull null
            if (b.startS - a.endS > SERVE_GAP_S || won == served) null else ServeClash(a.lastFrame, b.lastFrame, b.n, won, served)
        }
    }

    companion object {
        val COUNTED = setOf("high", "manual")
        const val SERVE_GAP_S = 60.0

        /** Hand-set starts and ends shown at once, before 「重跑后处理」 works them into points.json (RallyTable.lay). */
        fun lay(edits: List<Job.RallyEdit>, rows: MutableList<Row>, fps: Double) {
            for (e in edits.sortedBy { it.startS }) {
                val baked = rows.indexOfFirst { r ->
                    val ed = r.raw?.optJSONObject("edited")
                    ed != null && abs(ed.optDouble("start_s", -9.0) - e.startS) < 0.01 && abs(ed.optDouble("end_s", -9.0) - e.endS) < 0.01
                }
                if (baked >= 0) {
                    rows[baked].editId = e.id
                    e.programStartS?.let { rows[baked].programStartS = it }
                    e.programEndS?.let { rows[baked].programEndS = it }
                    rows[baked].programFound = e.programStartS != null
                    continue
                }
                fun overlap(r: Row) = min(r.endS, e.endS) - max(r.startS, e.startS)
                val touching = rows.indices.filter { overlap(rows[it]) > 0 || (rows[it].startS == rows[it].endS && e.startS <= rows[it].startS && rows[it].startS <= e.endS) }
                val main = touching.maxWithOrNull(compareBy<Int>({ if (!rows[it].deadBall) 1 else 0 }, { overlap(rows[it]) }))
                if (main != null) {
                    val drop = mutableListOf<Int>()
                    for (i in touching) {
                        if (i == main) continue
                        val mid = (rows[i].startS + rows[i].endS) / 2
                        if (e.startS <= mid && mid <= e.endS) { rows[main].hits += rows[i].hits; drop += i }
                        else if (rows[i].startS < e.startS) rows[i].endS = e.startS else rows[i].startS = e.endS
                    }
                    rows[main].apply { startS = e.startS; endS = e.endS; editId = e.id; programFound = e.programStartS != null; deadBall = false }
                    for (i in drop.sortedDescending()) rows.removeAt(i)
                } else {
                    rows += Row(null, e.startS, e.endS, 0, (e.endS * fps).roundToInt(), null, null, "", false, false, null, null, false,
                        editId = e.id, programStartS = e.programStartS ?: e.startS, programEndS = e.programEndS ?: e.endS, programFound = false)
                }
            }
            rows.sortBy { it.startS }
        }
    }
}

internal fun JSONObject.str(k: String): String? = if (has(k) && !isNull(k)) optString(k) else null
internal fun JSONObject.truthy(k: String): Boolean = when (val v = opt(k)) { null, JSONObject.NULL -> false; is Boolean -> v; is Number -> v.toDouble() != 0.0; is String -> v.isNotEmpty(); else -> true }
private fun Double.orZero() = if (isNaN()) 0.0 else this
private fun Double.orElse(d: Double) = if (isNaN()) d else this
