package dev.llmat.badmintonanalysis

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.media3.common.util.UnstableApi
import dev.llmat.badmintonanalysis.engine.Native
import dev.llmat.badmintonanalysis.jobs.AnalysisService
import dev.llmat.badmintonanalysis.jobs.Job
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.ui.AnalyzeScreen
import dev.llmat.badmintonanalysis.ui.HomeScreen
import dev.llmat.badmintonanalysis.ui.JobScreen
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.ManualCourtScreen
import dev.llmat.badmintonanalysis.ui.MeScreen
import dev.llmat.badmintonanalysis.ui.Nav
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.Screen
import dev.llmat.badmintonanalysis.ui.result.RallyEditScreen
import dev.llmat.badmintonanalysis.ui.result.RallyLabelScreen
import dev.llmat.badmintonanalysis.ui.result.ResultModel
import dev.llmat.badmintonanalysis.ui.result.ResultScreen

/** The app: opens straight into the recordings on this phone (no account). */
@UnstableApi
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(SystemBarStyle.dark(android.graphics.Color.TRANSPARENT), SystemBarStyle.dark(android.graphics.Color.TRANSPARENT))
        super.onCreate(savedInstanceState)
        L10n.init(this)
        Thread { Native.init(this) }.start()
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        }
        // jobs left queued (or cut off) go on
        if (JobStore.get(this).jobs.value.any { it.state == Job.State.QUEUED }) AnalysisService.start(this)
        if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0) DebugSnap.register(this)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(background = Night.bg, surface = Night.surface, primary = Night.accent)) {
                val nav = remember { Nav() }
                key(L10n.lang) { App(nav) }  // the whole UI again in a newly picked language, on the same page
            }
        }
    }
}

@UnstableApi
@Composable
private fun App(nav: Nav) {
    BackHandler(nav.stack.size > 1) { nav.pop() }
    Box(Modifier.fillMaxSize().background(Night.bg)) {
        when (val s = nav.top) {
            Screen.Home -> HomeScreen(nav)
            Screen.Analyze -> AnalyzeScreen(nav)
            Screen.Me -> MeScreen(nav)
            is Screen.Recording -> Recording(s.id, nav)
            is Screen.ManualCourt -> JobOrBack(s.id, nav) { ManualCourtScreen(it, nav) }
            is Screen.RallyLabel -> key(s) { RallyLabelScreen(rememberModel(s.id), nav) }
            is Screen.RallyEdit -> key(s) { RallyEditScreen(rememberModel(s.id), s, nav) }
        }
    }
}

/** One ResultModel per recording while its pages are open. */
private val models = HashMap<String, ResultModel>()

@Composable
fun rememberModel(id: String): ResultModel {
    val ctx = LocalContext.current
    return models.getOrPut(id) { ResultModel(ctx.applicationContext, id) }.also { it.load() }
}

@UnstableApi
@Composable
private fun Recording(id: String, nav: Nav) {
    val store = JobStore.get(LocalContext.current)
    val jobs by store.jobs.collectAsState()
    val job = jobs.firstOrNull { it.id == id }
    when {
        job == null -> { nav.pop() }
        job.state == Job.State.DONE -> {
            val model = rememberModel(id)
            DisposableEffect(id) { onDispose { if (nav.stack.none { it is Screen.Recording && it.id == id }) models.remove(id) } }
            ResultScreen(model, nav)
        }
        else -> JobScreen(job, nav)
    }
}

@Composable
private fun JobOrBack(id: String, nav: Nav, content: @Composable (Job) -> Unit) {
    val store = JobStore.get(LocalContext.current)
    val jobs by store.jobs.collectAsState()
    jobs.firstOrNull { it.id == id }?.let { content(it) } ?: nav.pop()
}

/**
 * Debug builds only: `adb shell am broadcast -a dev.llmat.badmintonanalysis.SNAP --es name x` draws the window into
 * <external files>/snaps/x.png (the headless emulator's own screenshots come out black). Videos are not drawn.
 */
private object DebugSnap {
    fun register(a: ComponentActivity) {
        val r = object : android.content.BroadcastReceiver() {
            override fun onReceive(c: android.content.Context, i: android.content.Intent) {
                val v = a.window.decorView
                val b = android.graphics.Bitmap.createBitmap(v.width, v.height, android.graphics.Bitmap.Config.ARGB_8888)
                v.draw(android.graphics.Canvas(b))
                val dir = java.io.File(a.getExternalFilesDir(null), "snaps").apply { mkdirs() }
                java.io.File(dir, (i.getStringExtra("name") ?: "snap") + ".png").outputStream().use { b.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
            }
        }
        androidx.core.content.ContextCompat.registerReceiver(a, r, android.content.IntentFilter("dev.llmat.badmintonanalysis.SNAP"),
            androidx.core.content.ContextCompat.RECEIVER_EXPORTED)
    }
}
