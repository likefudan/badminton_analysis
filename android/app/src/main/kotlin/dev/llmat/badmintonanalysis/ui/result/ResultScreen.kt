package dev.llmat.badmintonanalysis.ui.result

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.ui.Fmt
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.Nav
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.NightGlassCircle
import dev.llmat.badmintonanalysis.ui.Screen
import dev.llmat.badmintonanalysis.ui.tr

/**
 * 结果页 (NightResultView.swift): the video at the top, under it a timeline (one cell per rally, a line that can be
 * dragged), then the current tab. No top bar: back, the four tabs (概览、击球、跑位、AI 教练) and 「…」 are in a bar
 * floating at the bottom, in reach wherever the page is scrolled.
 */
@Composable
fun ResultScreen(model: ResultModel, nav: Nav) {
    val ctx = LocalContext.current
    val store = JobStore.get(ctx)
    val jobs by store.jobs.collectAsState()
    val job = jobs.firstOrNull { it.id == model.jobId }
    var manage by remember { mutableStateOf<ManageStart?>(null) }
    val scroll = rememberScrollState()

    LaunchedEffect(job?.resultsVersion, job?.state) { if (job != null) model.load() }
    LaunchedEffect(model.seekTick) { if (model.seekTick > 0) scroll.animateScrollTo(0) }

    val mainName = if (job != null) model.mainVideo() else null
    val player = rememberResultPlayer(mainName?.let { model.file(it) })
    DisposableEffect(player) {
        model.main = player
        onDispose { if (model.main === player) model.main = null }
    }
    // left the result page (not for 判谁赢 / 调整起止): names or calls changed → the statistics again
    val currentNav by rememberUpdatedState(nav)
    DisposableEffect(Unit) {
        onDispose {
            model.pauseAll()
            val here = currentNav.stack.any { it is Screen.Recording && it.id == model.jobId }
            if (!here && model.dirty) {
                model.markClean()
                ResultRefinish.start(ctx, model.jobId, tr("名字、回合胜负或起止改了"))
            }
        }
    }

    Box(Modifier.fillMaxSize().background(Night.bg)) {
        if (job == null) {
            Column(Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                Text(tr("找不到这段录像"), style = Night.text(20.sp, FontWeight.Bold))
                Text(tr("可能已经删除"), style = Night.text(15.sp, color = Night.secondary), modifier = Modifier.padding(top = 6.dp))
            }
        } else {
            val table = remember(model.points, job.rallyWinners, job.rallyEdits) { model.table }
            Column(Modifier.fillMaxSize().statusBarsPadding().verticalScroll(scroll).padding(bottom = 24.dp)) {
                Hero(model, player)
                if (table != null && table.rows.isNotEmpty() && mainName != null && player != null) {
                    if (mainName == ResultModel.FULL) {
                        FullTimeline(
                            model.fullSpans(table), player, model.mainDuration(mainName),
                            adjust = { i -> nav.push(Screen.RallyEdit(model.jobId, rowStartS = table.rows[i].startS)) },
                            missed = { at, lo, hi -> nav.push(Screen.RallyEdit(model.jobId, missedAtS = at, afterS = lo, beforeS = hi)) },
                            modifier = Modifier.padding(horizontal = 16.dp).padding(top = 10.dp),
                        )
                    } else {
                        RallyTimeline(model.timelineSpans(table, mainName), player, model.mainDuration(mainName),
                            Modifier.padding(horizontal = 16.dp).padding(top = 4.dp))
                    }
                }
                val status = ResultRefinish.status[model.jobId]
                if (status != null && ResultRefinish.running == model.jobId) {
                    Row(Modifier.padding(horizontal = 16.dp).padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(Modifier.size(14.dp), color = Night.secondary, strokeWidth = 2.dp)
                        Spacer(Modifier.width(8.dp))
                        Text(status, style = Night.text(12.sp, color = Night.secondary), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
                Column(Modifier.padding(horizontal = 16.dp).padding(top = 18.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(job.displayTitle, style = Night.text(24.sp, FontWeight.Bold), maxLines = 2, overflow = TextOverflow.Ellipsis)
                    val parts = mutableListOf(Fmt.short(job.shotAt ?: job.created), L10n.singles(job.singles))
                    job.meta["duration"]?.let { parts += Fmt.dur(it) }
                    Text(parts.joinToString(" · "), style = Night.text(13.sp, color = Night.secondary))
                }
                Box(Modifier.padding(horizontal = 16.dp).padding(top = 14.dp)) {
                    when (model.tab) {
                        ResultModel.Tab.STROKES -> StrokesTab(model, nav)
                        ResultModel.Tab.CARDS -> CardsTab(model, nav)
                        ResultModel.Tab.REVIEW -> ReviewTab(model, nav)
                        ResultModel.Tab.OVERVIEW -> OverviewTab(model, table, label = { nav.push(Screen.RallyLabel(model.jobId)) }, names = { manage = ManageStart.NAMES })
                    }
                }
                Spacer(Modifier.height(72.dp))
                Spacer(Modifier.navigationBarsPadding())
            }
        }
        BottomBar(model, hasJob = job != null, back = { nav.pop() }, more = { manage = ManageStart.MENU }, modifier = Modifier.align(Alignment.BottomCenter))
    }
    manage?.let { start -> ManageSheet(model, nav, start) { manage = null } }
}

@Composable
private fun Hero(model: ResultModel, player: ResultPlayer?) {
    if (player != null) {
        ResultVideoView(player)
    } else {
        Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f).background(Night.surface2), contentAlignment = Alignment.Center) {
            val cover = model.file("cover.jpg")
            val bmp = remember(cover?.path, cover?.lastModified()) { cover?.let { runCatching { android.graphics.BitmapFactory.decodeFile(it.path)?.asImageBitmap() }.getOrNull() } }
            if (bmp != null) Image(bmp, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            else Icon(Icons.Filled.PlayArrow, null, tint = Night.dim, modifier = Modifier.size(30.dp))
        }
    }
}

private val tabs = listOf(ResultModel.Tab.OVERVIEW to "概览", ResultModel.Tab.STROKES to "击球", ResultModel.Tab.CARDS to "tab.cards", ResultModel.Tab.REVIEW to "AI 教练")

/** The floating bar at the bottom: back, the four tabs, more. */
@Composable
private fun BottomBar(model: ResultModel, hasJob: Boolean, back: () -> Unit, more: () -> Unit, modifier: Modifier) {
    Row(modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 12.dp).padding(top = 8.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.semantics { contentDescription = tr("返回") }) {
            NightGlassCircle(52.dp, onClick = back) { Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, null, tint = Night.text, modifier = Modifier.size(26.dp)) }
        }
        if (hasJob) {
            Row(Modifier.weight(1f).clip(CircleShape).background(Night.surface2.copy(alpha = 0.92f)).border(1.dp, Night.line, CircleShape).padding(4.dp)) {
                tabs.forEach { (t, key) ->
                    val on = model.tab == t
                    Box(
                        Modifier.weight(1f).defaultMinSize(minHeight = 44.dp).clip(CircleShape).background(if (on) Night.accent else Night.surface2.copy(alpha = 0f))
                            .semantics { selected = on }
                            .clickable(role = Role.Tab) { model.tab = t }.padding(horizontal = 6.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(tr(key), style = Night.text(if (L10n.lang == "en") 13.sp else 14.sp, if (on) FontWeight.Bold else FontWeight.Medium, if (on) Night.onAccent else Night.soft),
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            Box(Modifier.semantics { contentDescription = tr("更多：改标题、球员名字、存视频、删除") }) {
                NightGlassCircle(52.dp, onClick = more) { Text("•••", style = Night.text(12.sp, FontWeight.Bold)) }
            }
        } else {
            Spacer(Modifier.weight(1f))
        }
    }
}

/** 判谁赢 (NightRallyLabelView). */
@Composable
fun RallyLabelScreen(model: ResultModel, nav: Nav) = RallyLabelPage(model, nav)

/** 调整起止 / 补回合 (RallyEditView). */
@Composable
fun RallyEditScreen(model: ResultModel, start: Screen.RallyEdit, nav: Nav) = RallyEditPage(model, start, nav)
