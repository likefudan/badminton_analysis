package dev.llmat.badmintonanalysis.jobs

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.media3.common.util.UnstableApi
import dev.llmat.badmintonanalysis.MainActivity
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.tr
import dev.llmat.badmintonanalysis.engine.Native
import dev.llmat.badmintonanalysis.engine.Outputs
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

/**
 * Runs the queued jobs one after another, in a foreground service (type mediaProcessing), so the analysis goes on
 * with the screen off or the app in the background. Each job: Native "analysisRun" (court, background, frames,
 * statistics; resumable from checkpoint.json), then Outputs (pictures, stroke clips, full.mp4, rally videos), then
 * Native "analysisDone". A job the system stops (timeout, the person) is PAUSED and goes on where it stopped.
 */
@UnstableApi
class AnalysisService : Service() {
    private val stop = AtomicBoolean(false)
    @Volatile private var current: String? = null
    private var worker: Thread? = null
    private var wake: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                val id = intent.getStringExtra(EXTRA_ID)
                if (id == null || id == current) {
                    stop.set(true)
                    current?.let { Native.call("analysisStop", JSONObject().put("dir", JobStore.get(this).dir(it).path)) }
                }
                return START_NOT_STICKY
            }
        }
        startInForeground(notification(tr("准备分析"), null))
        if (worker?.isAlive != true) {
            stop.set(false)
            worker = thread(name = "analysis") { loop() }
        }
        return START_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        // mediaProcessing: at most 6 hours a day; pause, it goes on when the app is opened again
        stop.set(true)
        current?.let { Native.call("analysisStop", JSONObject().put("dir", JobStore.get(this).dir(it).path)) }
    }

    private fun startInForeground(n: Notification) {
        val type = if (Build.VERSION.SDK_INT >= 35) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING
        else if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0
        // not ServiceCompat: it drops the media-processing type it does not know of, and Android 14+ then refuses
        if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIF_ID, n, type) else startForeground(NOTIF_ID, n)
    }

    private fun loop() {
        val store = JobStore.get(this)
        Native.init(this)
        L10n.init(this)
        wake = (getSystemService(POWER_SERVICE) as PowerManager).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ba:analysis").apply { acquire(6 * 3600_000L) }
        try {
            while (!stop.get()) {
                val job = store.jobs.value.filter { it.state == Job.State.QUEUED }.minByOrNull { it.created } ?: break
                runJob(store, job)
            }
        } finally {
            wake?.takeIf { it.isHeld }?.release()
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    private fun runJob(store: JobStore, job0: Job) {
        current = job0.id
        store.update(job0.id) { it.copy(state = Job.State.RUNNING, error = null) }
        val dir = store.dir(job0.id)
        val source = store.source(job0)
        if (source == null) {
            store.update(job0.id) { it.copy(state = Job.State.FAILED, error = tr("找不到录像，请重新添加")) }
            current = null
            return
        }
        // no models yet: download them first, shown on the first step. A new analysis also takes a newer version from
        // the server; one that already started goes on with the models it has.
        val fresh = !java.io.File(dir, "checkpoint.json").exists()
        var models = ModelStore(this).current()
        if (models == null || (fresh && models.dir.parentFile == ModelStore(this).root)) {
            val watch = thread(name = "models.progress") {
                try {
                    while (true) {
                        val s = ModelDownload.state.value
                        val text = if (s.phase == ModelDownload.Phase.INSTALLING) tr("在手机上准备分析模型（只有第一次）")
                            else tr("下载分析模型 %d%%（%d/%d MB）", (s.fraction * 100).toInt(), s.received / 1_048_576, s.total / 1_048_576)
                        val jp = JobProgress("calibrate", 0.0, text)
                        store.setProgress(job0.id, jp)
                        notify(job0, jp)
                        Thread.sleep(1000)
                    }
                } catch (_: InterruptedException) {}
            }
            try {
                ModelDownload.ensureReady(this, update = fresh, stopped = { stop.get() })
            } catch (_: InterruptedException) {
                store.update(job0.id) { it.copy(state = Job.State.PAUSED) }; current = null; return
            } catch (e: Exception) {
                store.update(job0.id) { it.copy(state = Job.State.FAILED, error = e.message) }; current = null; return
            } finally { watch.interrupt() }
            models = ModelStore(this).current() ?: run {
                store.update(job0.id) { it.copy(state = Job.State.FAILED, error = tr("还没有下载分析模型")) }; current = null; return
            }
        }
        val arg = analysisArg(this, job0, dir, source, models)
        val watcher = thread(name = "analysis.progress") {
            try {
                while (true) {
                    Thread.sleep(1000)
                    val p = Native.call("analysisProgress", JSONObject().put("dir", dir.path))
                    if (!p.optBoolean("running")) continue
                    val jp = JobProgress(p.optString("step"), p.optDouble("fraction", 0.0), p.optString("detail"),
                        p.optDouble("fps").takeIf { !it.isNaN() }, p.optDouble("eta_s").takeIf { !it.isNaN() })
                    store.setProgress(job0.id, jp)
                    if (store.get(job0.id)?.step != jp.step && jp.step.isNotEmpty()) store.update(job0.id) { it.copy(step = jp.step) }
                    notify(job0, jp)
                }
            } catch (_: InterruptedException) {}
        }
        try {
            val r = Native.call("analysisRun", arg)
            watcher.interrupt()
            when {
                r.optBoolean("stopped") -> { store.update(job0.id) { it.copy(state = Job.State.PAUSED) }; return }
                r.has("manual_court") -> {
                    store.update(job0.id) { it.copy(state = Job.State.MANUAL_COURT, error = r.getJSONObject("manual_court").optString("message")) }
                    return
                }
            }
            val t0 = System.nanoTime()
            Outputs(this, dir, source, job0.stem, stop, Refinish::rallyLabel, progress = { step, f, detail ->
                val jp = JobProgress(step, f, detail)
                store.setProgress(job0.id, jp)
                if (store.get(job0.id)?.step != step) store.update(job0.id) { it.copy(step = step) }
                notify(job0, jp)
            }).run()
            val done = Native.call("analysisDone", JSONObject(arg.toString()).put("video_seconds", (System.nanoTime() - t0) / 1e9))
            val seconds = done.optJSONObject("seconds")?.let { s -> s.keys().asSequence().associateWith { s.getDouble(it) } } ?: emptyMap()
            source.delete()  // full.mp4 stays (as on the iPhone): the result page plays it
            store.update(job0.id) { it.copy(state = Job.State.DONE, seconds = seconds, finished = System.currentTimeMillis()) }
        } catch (e: InterruptedException) {
            store.update(job0.id) { it.copy(state = Job.State.PAUSED) }
        } catch (e: Exception) {
            store.update(job0.id) { it.copy(state = Job.State.FAILED, error = e.message ?: e.toString()) }
        } finally {
            watcher.interrupt()
            store.setProgress(job0.id, null)
            current = null
        }
    }

    private fun notify(job: Job, p: JobProgress) {
        val nm = getSystemService(NotificationManager::class.java)
        nm.notify(NOTIF_ID, notification(job.filename, p))
    }

    private fun notification(title: String, p: JobProgress?): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, tr("分析通知"), NotificationManager.IMPORTANCE_LOW))
        }
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val stopIntent = PendingIntent.getService(this, 1, Intent(this, AnalysisService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(p?.detail ?: "")
            .setOngoing(true).setOnlyAlertOnce(true)
            .setProgress(1000, ((p?.fraction ?: 0.0) * 1000).toInt(), p == null)
            .setContentIntent(open)
            .addAction(0, tr("暂停"), stopIntent)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    companion object {
        const val CHANNEL = "analysis"
        const val NOTIF_ID = 1
        const val ACTION_STOP = "stop"
        const val EXTRA_ID = "id"

        /** The argument of Native "analysisRun" / "analysisRefinish" / "analysisDone" for a job. */
        fun analysisArg(ctx: Context, job: Job, dir: java.io.File, video: java.io.File, models: ModelStore.Set?): JSONObject = JSONObject()
            .put("dir", dir.path).put("video", video.path).put("filename", job.filename).put("singles", job.singles)
            .put("names", JSONObject().apply { job.names.forEach { (k, v) -> put(k.toString(), v) } })
            .put("rally_winners", JSONObject().apply { job.rallyWinners.forEach { (k, v) -> put(k.toString(), v) } })
            .put("rally_edits", org.json.JSONArray().apply {
                job.rallyEdits.forEach { e -> put(JSONObject().put("start_s", e.startS).put("end_s", e.endS).apply { e.winner?.let { w -> put("winner", w) } }) }
            })
            .put("device", Build.MANUFACTURER + " " + Build.MODEL + " (Android " + Build.VERSION.RELEASE + ")")
            .put("app_version", ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: "?")
            .put("models", models?.let { ModelStore(ctx).argument(it) } ?: JSONObject().put("tracknet", "").put("detector", "").put("pose_b1", "").put("pose_b4", ""))
            .apply { job.region?.let { put("region", it) } }

        fun start(ctx: Context) = ContextCompat.startForegroundService(ctx, Intent(ctx, AnalysisService::class.java))
        fun stop(ctx: Context, id: String?) =
            ctx.startService(Intent(ctx, AnalysisService::class.java).setAction(ACTION_STOP).putExtra(EXTRA_ID, id))
    }
}
