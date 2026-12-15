package dev.llmat.badmintonanalysis.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.util.UnstableApi
import dev.llmat.badmintonanalysis.jobs.AnalysisService
import dev.llmat.badmintonanalysis.jobs.Job
import dev.llmat.badmintonanalysis.jobs.JobProgress
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.jobs.Steps
import java.io.File
import kotlin.math.roundToInt

/**
 * A recording not analysed yet (the iPhone's NightJobView): the progress ring, each step, pause / go on. When the
 * automatic calibration found no court, the person places it; other failures say where it stopped and can be tried again.
 */
@UnstableApi
@Composable
fun JobScreen(job: Job, nav: Nav) {
    val ctx = LocalContext.current
    val store = JobStore.get(ctx)
    val progress by store.progress.collectAsState()
    val p = progress[job.id]
    var confirmRemove by remember { mutableStateOf(false) }
    var showDetail by remember { mutableStateOf(false) }
    fun resume() { store.update(job.id) { it.copy(state = Job.State.QUEUED, error = null) }; AnalysisService.start(ctx) }

    Column(Modifier.fillMaxSize().background(Night.bg).statusBarsPadding()) {
        TopBar(job.displayTitle) { nav.pop() }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(top = 8.dp, bottom = 40.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)) {
            when (job.state) {
                Job.State.MANUAL_COURT -> {
                    Problem(tr("停在「标定球场」"), tr("找不到完整的球场线"), meta(job),
                        tr("程序要先认出球场的边线，才能算每个人的位置和距离。这段录像里它没认出来，常见的原因是底线被挡住，或者球场没有全在画面里。\n\n你可以自己把球场的几个角在画面上拖到位，大约一分钟，然后接着分析。"))
                    NightPrimaryButton(tr("自己标球场，再分析")) { nav.push(Screen.ManualCourt(job.id)) }
                    Remove(tr("删除这段录像")) { confirmRemove = true }
                    Detail(job, p, showDetail) { showDetail = !showDetail }
                }
                Job.State.FAILED -> {
                    Problem(tr("没分析成"), tr("停在「%s」这一步", stepLabel(job.step)), meta(job), job.error ?: tr("出错了，没有更多说明。"))
                    NightPrimaryButton(tr("再试一次")) { resume() }
                    if (File(store.dir(job.id), "court.manual.png").exists()) {
                        NightOutlineButton(tr("自己标球场"), Modifier.fillMaxWidth(), height = 52.dp) { nav.push(Screen.ManualCourt(job.id)) }
                    }
                    Remove(tr("删除这段录像")) { confirmRemove = true }
                    Detail(job, p, showDetail) { showDetail = !showDetail }
                }
                else -> {
                    val overall = Steps.overall(p?.step ?: job.step, p?.fraction ?: 0.0, false)
                    Column(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        Box(contentAlignment = Alignment.Center) {
                            NightRing(overall, 176.dp, 12.dp, if (job.state == Job.State.RUNNING) Night.tint else Night.dim)
                            Row(verticalAlignment = Alignment.Bottom) {
                                Text("${(overall * 100).roundToInt()}", style = Night.num(56.sp).copy(color = Night.text))
                                Text("%", style = Night.text(20.sp, FontWeight.SemiBold, Night.secondary), modifier = Modifier.padding(bottom = 10.dp))
                            }
                        }
                        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(headline(job, p), style = Night.text(22.sp, FontWeight.Bold), textAlign = TextAlign.Center)
                            Text(subline(job), style = Night.text(14.sp, color = Night.secondary), textAlign = TextAlign.Center)
                            Text(meta(job), style = Night.text(13.sp, color = Night.dim), modifier = Modifier.padding(top = 2.dp))
                        }
                    }
                    StepList(job, p)
                    Text(tr("手机发热是正常的。被系统停下的话，回到 App 或者充电时会从停下的地方接着分析。"), style = Night.text(13.sp, color = Night.secondary))
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        when (job.state) {
                            Job.State.RUNNING -> NightOutlineButton(tr("暂停"), Modifier.weight(1f), height = 52.dp) { AnalysisService.stop(ctx, job.id) }
                            Job.State.PAUSED -> NightPrimaryButton(tr("继续"), Modifier.weight(1f), height = 52.dp) { resume() }
                            else -> {}
                        }
                        NightOutlineButton(tr("取消分析"), Modifier.weight(1f), color = Night.red, height = 52.dp) { confirmRemove = true }
                    }
                }
            }
        }
    }
    if (confirmRemove) {
        AlertDialog(
            onDismissRequest = { confirmRemove = false },
            title = { Text(tr("删除这次分析？")) },
            text = { Text(tr("App 里拷的原片和分析到一半的结果都会删掉，相册里的原片不受影响。")) },
            confirmButton = {
                TextButton({
                    confirmRemove = false
                    if (job.state == Job.State.RUNNING) AnalysisService.stop(ctx, job.id)
                    Thread { Thread.sleep(if (job.state == Job.State.RUNNING) 1500 else 0); store.delete(job.id) }.start()
                    nav.pop()
                }) { Text(tr("删除"), color = Night.red) }
            },
            dismissButton = { TextButton({ confirmRemove = false }) { Text(tr("取消")) } },
            containerColor = Night.surface2, titleContentColor = Night.text, textContentColor = Night.soft,
        )
    }
}

@Composable
fun TopBar(title: String, back: () -> Unit) {
    Row(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(44.dp).clip(CircleShape).clickable(onClick = back), contentAlignment = Alignment.Center) {
            Icon(Icons.AutoMirrored.Filled.ArrowBack, tr("返回"), tint = Night.text)
        }
        Text(title, style = Night.text(17.sp, FontWeight.SemiBold), maxLines = 1, modifier = Modifier.weight(1f).padding(horizontal = 8.dp), textAlign = TextAlign.Center)
        Spacer(Modifier.width(44.dp))
    }
}

private fun meta(job: Job): String {
    val parts = mutableListOf(L10n.singles(job.singles))
    job.meta["duration"]?.let { parts += Fmt.dur(it) }
    job.meta["height"]?.let { h ->
        val w = job.meta["width"] ?: h
        val short = minOf(w, h)
        parts += (if (short >= 2100) "4K" else "${short.toInt()}p") + (job.meta["fps"]?.let { tr(" %d 帧", it.roundToInt()) } ?: "")
    }
    return parts.joinToString(" · ")
}

private fun headline(job: Job, p: JobProgress?): String = when (job.state) {
    Job.State.QUEUED -> tr("排队中")
    Job.State.PAUSED -> tr("暂停了")
    else -> p?.etaS?.let { tr("大约还要 %d 分钟", maxOf(1, (it / 60).roundToInt())) } ?: stepLabel(p?.step ?: job.step)
}

private fun subline(job: Job): String = when (job.state) {
    Job.State.QUEUED -> tr("前面的录像分析完就开始")
    Job.State.PAUSED -> tr("点「继续」从停下的地方接着分析")
    else -> tr("可以锁屏或去用别的 App，通知栏里能看到进度")
}

@Composable
private fun StepList(job: Job, p: JobProgress?) {
    val current = p?.step ?: job.step
    val at = Steps.all.indexOf(current)
    Column(Modifier.nightCard(16.dp, 20.dp)) {
        Steps.all.forEachIndexed { i, s ->
            val status = when {
                i < at -> "done"
                i == at -> if (job.state == Job.State.FAILED) "failed" else "running"
                else -> "pending"
            }
            Row(Modifier.fillMaxWidth().padding(vertical = 7.dp), verticalAlignment = Alignment.Top) {
                Box(Modifier.size(20.dp), contentAlignment = Alignment.Center) {
                    when (status) {
                        "done" -> Icon(Icons.Default.CheckCircle, tr("做完了"), tint = Night.green, modifier = Modifier.size(18.dp))
                        "running" -> NightRing(p?.fraction ?: 0.0, 17.dp, 3.dp, if (job.state == Job.State.RUNNING) Night.tint else Night.dim)
                        "failed" -> Icon(Icons.Default.Close, tr("出错"), tint = Night.red, modifier = Modifier.size(18.dp))
                        else -> Box(Modifier.size(16.dp).clip(CircleShape).background(Night.muted))
                    }
                }
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(stepLabel(s), style = Night.text(15.sp, if (status == "running") FontWeight.SemiBold else FontWeight.Normal,
                        if (status == "pending") Night.dim else Night.text))
                    if (status == "running" && !p?.detail.isNullOrEmpty()) Text(p!!.detail, style = Night.text(13.sp, color = Night.secondary))
                }
                if (status == "done") job.seconds[s]?.takeIf { it >= 1 }?.let { Text(Fmt.dur(it), style = Night.num(13.sp).copy(color = Night.dim, fontWeight = FontWeight.Normal)) }
            }
        }
    }
}

@Composable
private fun Problem(tag: String, title: String, meta: String, text: String) {
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Box(Modifier.padding(top = 8.dp).size(56.dp).clip(CircleShape).background(Night.red.copy(alpha = 0.14f)), contentAlignment = Alignment.Center) {
            Icon(Icons.Default.Warning, null, tint = Night.red)
        }
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(tag, style = Night.text(13.sp, FontWeight.SemiBold, Night.red))
            Text(title, style = Night.text(26.sp, FontWeight.Bold))
            Text(meta, style = Night.text(13.sp, color = Night.dim))
        }
        SelectionContainer { Text(text, style = Night.text(16.sp, color = Night.soft).copy(lineHeight = 22.sp)) }
    }
}

@Composable
private fun Remove(title: String, onClick: () -> Unit) {
    Box(Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Text(title, style = Night.text(16.sp, FontWeight.SemiBold, Night.red))
    }
}

@Composable
private fun Detail(job: Job, p: JobProgress?, open: Boolean, toggle: () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.fillMaxWidth().defaultMinSize(minHeight = 44.dp).clickable(onClick = toggle), contentAlignment = Alignment.Center) {
            Text(tr("看技术细节") + if (open) " ▴" else " ▾", style = Night.text(14.sp, FontWeight.SemiBold, Night.secondary))
        }
        if (open) StepList(job, p)
    }
}
