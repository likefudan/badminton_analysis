package dev.llmat.badmintonanalysis.ui

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.util.UnstableApi
import dev.llmat.badmintonanalysis.jobs.AnalysisService
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.jobs.ModelStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

/**
 * 新分析 (the iPhone's NightAnalyzeSheet): pick one or more recordings (analysed in the order picked), see each one's
 * cover, length, resolution and frame rate, name it, say singles or doubles, and start. The recordings are copied into
 * the app (the picker's permission does not last).
 */
@UnstableApi
@Composable
fun AnalyzeScreen(nav: Nav) {
    val ctx = LocalContext.current
    class Pending(val uri: Uri) {
        var filename by mutableStateOf("")
        var title by mutableStateOf("")
        var singles by mutableStateOf(false)
        var meta by mutableStateOf<Map<String, Double>>(emptyMap())
        var cover by mutableStateOf<Bitmap?>(null)
        var error by mutableStateOf<String?>(null)
    }
    val clips = remember { mutableStateListOf<Pending>() }
    var copying by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val models = remember { ModelStore(ctx).current() }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(20)) { uris ->
        if (uris.isNotEmpty()) { clips.clear(); uris.forEach { clips += Pending(it) } }
    }
    fun openPicker() = pick.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.VideoOnly))

    // read each one's length, size, rate and a cover
    for (c in clips) LaunchedEffect(c.uri) {
        withContext(Dispatchers.IO) {
            runCatching {
                c.filename = JobStore.get(ctx).pickedName(ctx, c.uri)
                MediaMetadataRetriever().use { r ->
                    r.setDataSource(ctx, c.uri)
                    val w = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toDoubleOrNull()
                    val h = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toDoubleOrNull()
                    val rot = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
                    val d = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toDoubleOrNull()?.div(1000)
                    val n = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)?.toDoubleOrNull()
                    c.meta = buildMap {
                        d?.let { put("duration", it) }
                        if (w != null && h != null) { put("width", if (rot % 180 == 0) w else h); put("height", if (rot % 180 == 0) h else w) }
                        if (n != null && d != null && d > 0) put("fps", n / d)
                    }
                    c.cover = r.getFrameAtTime(((d ?: 0.0) * 0.1 * 1e6).toLong(), MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                        ?.let { b -> Bitmap.createScaledBitmap(b, 640, (640.0 * b.height / b.width).roundToInt(), true) }
                }
            }.onFailure { c.error = tr("取不出来：%s", it.message ?: "") }
        }
    }

    Column(Modifier.fillMaxSize().background(Night.bg).statusBarsPadding()) {
        Row(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(tr("取消"), style = Night.text(17.sp, color = Night.tint), modifier = Modifier.clickable { nav.pop() })
            Text(tr("新分析"), style = Night.text(17.sp, FontWeight.SemiBold), modifier = Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            Spacer(Modifier.width(40.dp))
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(top = 8.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(24.dp)) {
            if (clips.isEmpty()) {
                Column(
                    Modifier.fillMaxWidth().defaultMinSize(minHeight = 168.dp).clip(RoundedCornerShape(24.dp)).background(Night.surface)
                        .border(1.5.dp, Night.outline, RoundedCornerShape(24.dp)).clickable { openPicker() }.padding(20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically),
                ) {
                    Icon(Icons.Default.Add, null, tint = Night.tint, modifier = Modifier.size(34.dp))
                    Text(tr("从相册选录像"), style = Night.text(19.sp, FontWeight.Bold))
                    Text(tr("可以一次选几段，按选的顺序一段一段分析"), style = Night.text(14.sp, color = Night.secondary))
                }
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(verticalAlignment = Alignment.Bottom) {
                        Text(if (clips.size > 1) tr("%d 段录像，按这个顺序分析", clips.size) else tr("录像"), style = Night.text(15.sp, FontWeight.SemiBold, Night.secondary), modifier = Modifier.weight(1f))
                        Text(tr("重选"), style = Night.text(15.sp, FontWeight.SemiBold, Night.tint), modifier = Modifier.clickable(enabled = copying == null) { openPicker() })
                    }
                    for (c in clips) ClipCard(c.cover, c.meta, c.error, c.title, { c.title = it }, c.filename.substringBeforeLast('.'), c.singles, { c.singles = it }) { clips.remove(c) }
                }
            }
            Facts()
            if (models == null) ModelCard()
            error?.let { Row { Icon(Icons.Default.Warning, null, tint = Night.red); Spacer(Modifier.width(6.dp)); Text(it, style = Night.text(14.sp, color = Night.red)) } }
        }
        Column(Modifier.navigationBarsPadding().padding(horizontal = 20.dp).padding(top = 12.dp, bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            copying?.let { Text(it, style = Night.text(14.sp, color = Night.secondary)) }
            val ready = clips.filter { it.error == null && it.meta.isNotEmpty() }
            val n = ready.size
            var started by remember { mutableStateOf(false) }
            NightPrimaryButton(if (n > 1) tr("开始分析这 %d 段", n) else tr("开始分析"), enabled = n > 0 && copying == null && !started) {
                started = true
            }
            if (started) LaunchedEffect(Unit) {
                val store = JobStore.get(ctx)
                try {
                    withContext(Dispatchers.IO) {
                        ready.forEachIndexed { i, c ->
                            copying = tr("从相册取原片…") + if (n > 1) " ${i + 1}/$n" else ""
                            val job = store.add(c.uri, c.singles)
                            if (c.title.isNotBlank()) store.update(job.id) { it.copy(title = c.title.trim()) }
                        }
                    }
                    AnalysisService.start(ctx)
                    nav.pop()
                } catch (e: Exception) {
                    error = tr("取不出来：%s", e.message ?: "")
                    started = false
                } finally { copying = null }
            }
        }
    }
}

@Composable
private fun ClipCard(cover: Bitmap?, meta: Map<String, Double>, error: String?, title: String, setTitle: (String) -> Unit, prompt: String,
                     singles: Boolean, setSingles: (Boolean) -> Unit, remove: () -> Unit) {
    Column(Modifier.nightCard(12.dp, 22.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        val ratio = meta["width"]?.let { w -> meta["height"]?.let { h -> if (h > 0) (w / h).toFloat() else null } } ?: (16f / 9f)
        Box(Modifier.fillMaxWidth().aspectRatio(ratio.coerceIn(0.5f, 2.4f)).clip(RoundedCornerShape(14.dp)).background(Night.surface2)) {
            cover?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
            Box(Modifier.align(Alignment.TopEnd).padding(8.dp).size(30.dp).clip(CircleShape).background(Night.surface2.copy(alpha = 0.85f)).clickable(onClick = remove),
                contentAlignment = Alignment.Center) { Icon(Icons.Default.Close, tr("不分析这段"), tint = Night.text, modifier = Modifier.size(16.dp)) }
            meta["duration"]?.let {
                Text(Fmt.clock(it), style = Night.num(13.sp).copy(color = Night.text),
                    modifier = Modifier.align(Alignment.BottomStart).padding(8.dp).clip(CircleShape).background(Night.bg.copy(alpha = 0.55f)).padding(horizontal = 8.dp, vertical = 4.dp))
            }
        }
        if (error != null) {
            Text(error, style = Night.text(13.sp, color = Night.red))
            return@Column
        }
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(tr("名字"), style = Night.text(12.sp, FontWeight.SemiBold, Night.dim))
            Box(Modifier.fillMaxWidth().height(44.dp).clip(RoundedCornerShape(12.dp)).background(Night.surface2).padding(horizontal = 12.dp), contentAlignment = Alignment.CenterStart) {
                if (title.isEmpty()) Text(prompt, style = Night.text(17.sp, FontWeight.SemiBold, Night.faint))
                BasicTextField(title, setTitle, singleLine = true, textStyle = Night.text(17.sp, FontWeight.SemiBold), cursorBrush = SolidColor(Night.tint), modifier = Modifier.fillMaxWidth())
            }
        }
        Row(Modifier.fillMaxWidth().clip(CircleShape).background(Night.surface2).padding(4.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            for ((value, label) in listOf(false to tr("双打"), true to tr("单打"))) {
                val on = singles == value
                Box(Modifier.weight(1f).height(38.dp).clip(CircleShape).background(if (on) Night.accent else Night.surface2).clickable { setSingles(value) }, contentAlignment = Alignment.Center) {
                    Text(label, style = Night.text(15.sp, FontWeight.SemiBold, if (on) Night.onAccent else Night.secondary))
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
            Fact(meta["duration"]?.let { Fmt.clock(it) } ?: "—", tr("时长"), Modifier.weight(1f))
            Box(Modifier.width(1.dp).height(28.dp).background(Night.line))
            val res = meta["width"]?.let { w -> meta["height"]?.let { h -> val s = minOf(w, h); if (s >= 2100) "4K" else "${s.toInt()}p" } } ?: "—"
            Fact(res, tr("分辨率"), Modifier.weight(1f))
            Box(Modifier.width(1.dp).height(28.dp).background(Night.line))
            Fact(meta["fps"]?.let { "${it.roundToInt()}" } ?: "—", tr("帧/秒"), Modifier.weight(1f))
        }
    }
}

@Composable
private fun Fact(value: String, label: String, modifier: Modifier) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        Text(value, style = Night.num(16.sp).copy(color = Night.text), maxLines = 1)
        Text(label, style = Night.text(11.sp, color = Night.secondary), maxLines = 1)
    }
}

@Composable
private fun Facts() {
    Column(Modifier.nightCard(16.dp, 20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        FactRow(Icons.Default.Info, tr("分析要的时间是录像的几倍"), tr("看手机快慢；手机发热会变慢。"))
        FactRow(Icons.Default.Lock, tr("可以锁屏或切到别的 App"), tr("通知栏里能看到进度。被系统停下的话，回到 App 时会从停下的地方接着分析。"))
        FactRow(Icons.Default.Lock, tr("录像和结果只留在这台手机里"), tr("不用登录，也不上传。"))
    }
}

@Composable
private fun FactRow(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, sub: String) {
    Row(verticalAlignment = Alignment.Top) {
        Icon(icon, null, tint = Night.secondary, modifier = Modifier.size(22.dp))
        Spacer(Modifier.width(12.dp))
        Column {
            Text(title, style = Night.text(15.sp, FontWeight.SemiBold))
            Text(sub, style = Night.text(13.sp, color = Night.secondary))
        }
    }
}

@Composable
private fun ModelCard() {
    val s by dev.llmat.badmintonanalysis.jobs.ModelDownload.state.collectAsState()
    Column(Modifier.nightCard(16.dp, 20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(tr("第一次要先下载分析模型"), style = Night.text(15.sp, FontWeight.SemiBold))
        when (s.phase) {
            dev.llmat.badmintonanalysis.jobs.ModelDownload.Phase.DOWNLOADING, dev.llmat.badmintonanalysis.jobs.ModelDownload.Phase.INSTALLING -> {
                androidx.compose.material3.LinearProgressIndicator(progress = { s.fraction.toFloat() }, modifier = Modifier.fillMaxWidth(), color = Night.tint)
                Text(tr("已下载 %d/%d MB", s.received / 1_048_576, s.total / 1_048_576), style = Night.text(13.sp, color = Night.secondary))
            }
            dev.llmat.badmintonanalysis.jobs.ModelDownload.Phase.FAILED -> Text(s.error ?: "", style = Night.text(13.sp, color = Night.red))
            else -> {}
        }
        Text(tr("约 %d MB，建议连 Wi‑Fi。点「开始分析」后自动下载，下完就开始；断了会接着下，以后不用再下。",
            dev.llmat.badmintonanalysis.jobs.ModelDownload.APPROX_BYTES / 1_048_576), style = Night.text(13.sp, color = Night.secondary))
    }
}
