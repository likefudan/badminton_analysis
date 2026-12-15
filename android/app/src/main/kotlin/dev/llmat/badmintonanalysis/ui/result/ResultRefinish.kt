package dev.llmat.badmintonanalysis.ui.result

import android.content.Context
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.util.UnstableApi
import dev.llmat.badmintonanalysis.jobs.Job
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.jobs.Refinish
import dev.llmat.badmintonanalysis.ui.tr
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * 「重跑后处理」 from the result page (the iPhone's DeviceJobs.refinish / refinishIfNeeded): which recording it is
 * running for and a line of status per recording, as Compose state. Runs off the main thread; when the names or calls
 * change while it runs, it runs again.
 */
object ResultRefinish {
    var running by mutableStateOf<String?>(null); private set
    val status = mutableStateMapOf<String, String>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** The frame pass's logs are still on this phone. */
    fun canRefinish(ctx: Context, id: String): Boolean {
        val store = JobStore.get(ctx)
        val job = store.get(id) ?: return false
        if (job.state != Job.State.DONE) return false
        val dir = store.dir(id)
        return listOf("people.log", "frames.json", "${job.stem}.court.json").all { File(dir, it).exists() }
    }

    @OptIn(UnstableApi::class)
    fun start(ctx: Context, id: String, why: String = "") {
        if (running != null || !canRefinish(ctx, id)) return
        val app = ctx.applicationContext
        val store = JobStore.get(app)
        running = id
        status[id] = if (why.isEmpty()) tr("重跑后处理") else tr("重跑后处理（%s）", why)
        scope.launch {
            fun inputs() = store.get(id)?.let { Triple(it.rallyEdits, it.rallyWinners, it.names) }
            val before = inputs()
            var again = false
            val line = try {
                val ok = Refinish.run(app, id) { p -> scope.launch(Dispatchers.Main) { status[id] = tr("重跑后处理：%s", p) } }
                again = ok && inputs() != before
                if (ok) tr("重跑后处理完成，%d 个结果已更新", store.results(id).listFiles()?.size ?: 0)
                else tr("重跑后处理没成功：%s", "")
            } catch (e: Exception) {
                tr("重跑后处理没成功：%s", e.message ?: e.javaClass.simpleName)
            }
            withContext(Dispatchers.Main) {
                status[id] = line
                running = null
                if (again) start(app, id, why)
            }
        }
    }
}
