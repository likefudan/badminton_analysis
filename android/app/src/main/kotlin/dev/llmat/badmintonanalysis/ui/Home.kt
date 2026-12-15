package dev.llmat.badmintonanalysis.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.jobs.Job
import dev.llmat.badmintonanalysis.jobs.JobProgress
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.jobs.Steps
import dev.llmat.badmintonanalysis.ui.result.RallyTable
import org.json.JSONObject
import java.io.File
import kotlin.math.roundToInt

/**
 * 首页 (the iPhone's NightHomeView): the newest recording on top with its score, the ones being analysed next,
 * then a list of the earlier ones, and a floating main button. 「我」 from the avatar top right. All on this phone.
 */
@Composable
fun HomeScreen(nav: Nav) {
    val store = JobStore.get(LocalContext.current)
    val jobs by store.jobs.collectAsState()
    val progress by store.progress.collectAsState()
    val done = jobs.filter { it.state == Job.State.DONE }.sortedByDescending { it.finished ?: it.created }
    val unfinished = jobs.filter { it.state != Job.State.DONE }.sortedBy { it.created }
    val empty = done.isEmpty() && unfinished.isEmpty()
    Box(Modifier.fillMaxSize().background(Night.bg)) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).statusBarsPadding().padding(horizontal = 20.dp).padding(top = 4.dp, bottom = 110.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Box(Modifier.fillMaxWidth().height(48.dp), contentAlignment = Alignment.CenterStart) {
                Text(tr("录像"), style = Night.text(34.sp, FontWeight.Bold))
            }
            if (empty) {
                EmptyHome { nav.push(Screen.Analyze) }
            } else {
                done.firstOrNull()?.let { f -> FeaturedCard(f, store) { nav.push(Screen.Recording(f.id)) } }
                if (unfinished.isNotEmpty()) Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    unfinished.forEach { j -> JobRow(j, progress[j.id]) { nav.push(Screen.Recording(j.id)) } }
                }
                val earlier = done.drop(1)
                if (earlier.isNotEmpty()) Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Row(verticalAlignment = Alignment.Bottom) {
                        Text(tr("更早的"), style = Night.text(20.sp, FontWeight.Bold), modifier = Modifier.weight(1f))
                        Text(tr("%d 段", earlier.size), style = Night.text(14.sp, color = Night.secondary))
                    }
                    earlier.forEach { v -> VideoRow(v, store) { nav.push(Screen.Recording(v.id)) } }
                }
            }
        }
        Box(Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(end = 20.dp, top = 2.dp)) {
            NightGlassCircle(onClick = { nav.push(Screen.Me) }) { Icon(Icons.Default.Person, tr("我：账号、存储空间、帮助"), tint = Night.text) }
        }
        if (!empty) {
            Row(
                Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 12.dp).shadow(16.dp, CircleShape)
                    .clip(CircleShape).background(Night.accent).clickable { nav.push(Screen.Analyze) }.padding(horizontal = 26.dp).height(54.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Default.Add, null, tint = Night.onAccent)
                Spacer(Modifier.width(8.dp))
                Text(tr("分析新录像"), style = Night.text(17.sp, FontWeight.Bold, Night.onAccent))
            }
        }
    }
}

/** A picture of the results folder, loaded once (small). */
@Composable
fun ResultPicture(file: File?, modifier: Modifier, contentScale: ContentScale = ContentScale.Crop) {
    val bmp = remember(file?.path, file?.lastModified()) {
        file?.let { f -> BitmapFactory.decodeFile(f.path, BitmapFactory.Options().apply { inSampleSize = 1 })?.asImageBitmap() }
    }
    if (bmp != null) Image(bmp, null, modifier, contentScale = contentScale) else Box(modifier.background(Night.surface2))
}

/** The numbers of a match (score, rallies, longest rally), for the home page's newest card. */
data class MatchInfo(val near: Int, val far: Int, val judged: Int, val total: Int, val longest: Int)

fun matchInfo(store: JobStore, job: Job): MatchInfo? {
    val dir = store.results(job.id)
    val pts = File(dir, "${job.stem}.points.json").takeIf { it.exists() }
    if (pts != null) {
        val t = runCatching { RallyTable(JSONObject(pts.readText()), job.rallyWinners, job.rallyEdits) }.getOrNull() ?: return null
        return MatchInfo(t.sides["near"] ?: 0, t.sides["far"] ?: 0, t.judged, t.total, t.rows.filter { !it.deadBall }.maxOfOrNull { it.hits } ?: 0)
    }
    val mv = File(dir, "${job.stem}.movement.json").takeIf { it.exists() } ?: return null
    val n = runCatching { JSONObject(mv.readText()).optJSONArray("rallies")?.length() ?: 0 }.getOrDefault(0)
    return MatchInfo(0, 0, 0, n, 0)
}

@Composable
private fun FeaturedCard(job: Job, store: JobStore, onClick: () -> Unit) {
    val info = remember(job.id, job.resultsVersion, job.rallyWinners, job.rallyEdits) { matchInfo(store, job) }
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(Night.surface).clickable(onClick = onClick)) {
        Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f)) {
            ResultPicture(store.picture(job, "cover.jpg") ?: store.picture(job, "frame.jpg"), Modifier.fillMaxSize())
            Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.5f to Night.bg.copy(alpha = 0f), 1f to Night.bg.copy(alpha = 0.88f))))
            Row(Modifier.padding(14.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                NightTag(tr("最新"), Night.onAccent, Night.accent, FontWeight.Bold)
                NightTag(L10n.singles(job.singles), Night.text, Night.bg.copy(alpha = 0.7f))
            }
            Column(Modifier.align(Alignment.BottomStart).padding(horizontal = 16.dp).padding(bottom = 12.dp)) {
                Text(job.displayTitle, style = Night.text(22.sp, FontWeight.Bold), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(meta(job), style = Night.text(13.sp, color = Night.soft), maxLines = 1)
            }
        }
        if (info != null && info.total > 0) {
            Row(Modifier.padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (info.judged > 0) Column(Modifier.weight(1f)) {
                    Row {
                        Text("${info.near}", style = Night.num(26.sp).copy(color = Night.near))
                        Text(" : ", style = Night.num(26.sp).copy(color = Night.dim))
                        Text("${info.far}", style = Night.num(26.sp).copy(color = Night.text))
                    }
                    Text(tr("判出的比分"), style = Night.text(12.sp, color = Night.secondary))
                }
                NightStat("${info.total}", tr("回合"), Modifier.weight(1f))
                if (info.longest > 0) NightStat("${info.longest}", tr("最长回合"), Modifier.weight(1f), unit = tr("拍"))
            }
        }
    }
}

private fun meta(job: Job): String {
    val parts = mutableListOf(Fmt.short(job.shotAt ?: job.created))
    job.meta["duration"]?.let { parts += Fmt.dur(it) }
    return parts.joinToString(" · ")
}

@Composable
private fun VideoRow(job: Job, store: JobStore, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().height(63.dp).clickable(onClick = onClick), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.width(112.dp).height(63.dp).clip(RoundedCornerShape(12.dp))) {
            ResultPicture(store.picture(job, "cover.jpg"), Modifier.fillMaxSize())
            job.meta["duration"]?.let {
                Text(Fmt.clock(it), style = Night.num(11.sp).copy(color = Night.text),
                    modifier = Modifier.align(Alignment.BottomEnd).padding(5.dp).clip(RoundedCornerShape(6.dp)).background(Night.bg.copy(alpha = 0.75f)).padding(horizontal = 5.dp, vertical = 1.dp))
            }
        }
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(job.displayTitle, style = Night.text(16.sp, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(listOf(Fmt.short(job.shotAt ?: job.created), L10n.singles(job.singles)).joinToString(" · "), style = Night.text(13.sp, color = Night.secondary), maxLines = 1)
        }
        NightChevron()
    }
}

/** The label of a step (the iPhone's DeviceStep.label). */
fun stepLabel(s: String): String = when (s) {
    "calibrate" -> tr("标定球场"); "background" -> tr("准备找球"); "frames" -> tr("逐帧找人和球"); "people" -> tr("跑动和站位")
    "shuttle" -> tr("球的轨迹"); "strokes" -> tr("击球和类型"); "points" -> tr("回合得失分"); "technique" -> tr("击球动作")
    "shots" -> tr("逐拍截图"); "pictures" -> tr("封面和卡片"); "video" -> tr("剪回合视频"); else -> s
}

val Job.needsAttention: Boolean get() = state == Job.State.FAILED || state == Job.State.MANUAL_COURT

fun statusLine(job: Job, p: JobProgress?): String = when (job.state) {
    Job.State.MANUAL_COURT -> tr("没找到球场线，要你标一下")
    Job.State.QUEUED -> tr("排队，前面的分析完就开始")
    Job.State.FAILED -> job.error?.let { tr("没分析成：%s", it) } ?: tr("没分析成")
    Job.State.DONE -> tr("分析完了")
    Job.State.PAUSED -> tr("暂停在「%s」", stepLabel(job.step))
    Job.State.RUNNING -> {
        var s = stepLabel(p?.step ?: job.step)
        p?.etaS?.let { s += tr(" · 约剩 %d 分钟", maxOf(1, (it / 60).roundToInt())) }
        s
    }
}

@Composable
private fun JobRow(job: Job, p: JobProgress?, onClick: () -> Unit) {
    Row(Modifier.nightCard(12.dp, 20.dp).clickable(onClick = onClick), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(56.dp).clip(RoundedCornerShape(14.dp)).background(Night.surface2), contentAlignment = Alignment.Center) {
            if (job.needsAttention) Icon(Icons.Default.Warning, null, tint = Night.red)
            else NightRing(Steps.overall(p?.step ?: job.step, p?.fraction ?: 0.0, false), color = if (job.state == Job.State.RUNNING) Night.tint else Night.dim)
        }
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(job.displayTitle, style = Night.text(16.sp, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(statusLine(job, p), style = Night.text(13.sp, color = if (job.needsAttention) Night.red else Night.secondary), maxLines = 2)
        }
        NightChevron()
    }
}

/** The first time: how to film, and a button to pick a recording. */
@Composable
private fun EmptyHome(start: () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(22.dp)) {
        PhoneBehindCourt(Modifier.fillMaxWidth().height(206.dp))
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(tr("拍一段球，看清自己怎么打的"), style = Night.text(24.sp, FontWeight.Bold))
            Text(tr("录像在这台手机上分析，不用登录，也不上传。"), style = Night.text(15.sp, color = Night.secondary))
        }
        FilmingTips()
        NightPrimaryButton(tr("选一段录像来分析"), Modifier.padding(top = 8.dp), icon = Icons.Default.Add, onClick = start)
    }
}

/** How to film: three tips (home when empty, and 「我」). */
@Composable
fun FilmingTips() {
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        listOf(
            Triple(1, "手机横着放在底线正后方", "架得越高越好，至少到胸口"),
            Triple(2, "整块球场都在画面里", "四条边线和球网都要看得到"),
            Triple(3, "用 4K 60 帧拍", "1080p 也能分析，球会更难找"),
        ).forEach { (n, t, s) ->
            Row(verticalAlignment = Alignment.Top) {
                Box(Modifier.size(28.dp).clip(CircleShape).background(Night.surface2), contentAlignment = Alignment.Center) {
                    Text("$n", style = Night.num(15.sp).copy(color = Night.tint))
                }
                Spacer(Modifier.width(14.dp))
                Column {
                    Text(tr(t), style = Night.text(16.sp, FontWeight.SemiBold))
                    Text(tr(s), style = Night.text(14.sp, color = Night.secondary))
                }
            }
        }
    }
}

/** A court and a phone right behind the baseline. */
@Composable
fun PhoneBehindCourt(modifier: Modifier) {
    Canvas(modifier.clip(RoundedCornerShape(24.dp)).background(Night.surface)) {
        val sx = size.width / 350f; val sy = size.height / 206f
        fun p(x: Float, y: Float) = Offset(x * sx, y * sy)
        val court = Path().apply { moveTo(125 * sx, 34 * sy); lineTo(225 * sx, 34 * sy); lineTo(287 * sx, 158 * sy); lineTo(63 * sx, 158 * sy); close() }
        drawPath(court, Night.court)
        drawPath(court, Night.text.copy(alpha = 0.6f), style = Stroke(1.5f * sx))
        drawLine(Night.text.copy(alpha = 0.6f), p(175f, 34f), p(175f, 158f), 1.5f * sx)
        drawLine(Night.text.copy(alpha = 0.6f), p(103f, 78f), p(247f, 78f), 1.5f * sx)
        drawLine(Night.text.copy(alpha = 0.6f), p(82f, 120f), p(268f, 120f), 1.5f * sx)
        drawLine(Night.text, p(94f, 96f), p(256f, 96f), 2.5f * sx)
        val dash = PathEffect.dashPathEffect(floatArrayOf(4 * sx, 5 * sx))
        drawLine(Night.tint, p(175f, 186f), p(72f, 150f), 1.5f * sx, pathEffect = dash)
        drawLine(Night.tint, p(175f, 186f), p(278f, 150f), 1.5f * sx, pathEffect = dash)
        drawRoundRect(Night.tint, p(159f, 176f), Size(32 * sx, 18 * sy), CornerRadius(4 * sx))
        drawCircle(Night.onSide, 4 * sx, p(175f, 185f))
    }
}

@Suppress("unused") private val unusedColor = Color.Unspecified
