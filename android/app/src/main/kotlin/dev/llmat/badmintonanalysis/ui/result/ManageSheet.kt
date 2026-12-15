package dev.llmat.badmintonanalysis.ui.result

import android.content.ContentValues
import android.content.Context
import android.graphics.BitmapFactory
import android.os.Environment
import android.provider.MediaStore
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Place
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.jobs.Steps
import dev.llmat.badmintonanalysis.ui.Fmt
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.Nav
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.NightGroup
import dev.llmat.badmintonanalysis.ui.NightOutlineButton
import dev.llmat.badmintonanalysis.ui.NightRow
import dev.llmat.badmintonanalysis.ui.nightCard
import dev.llmat.badmintonanalysis.ui.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.roundToInt

/**
 * The result page's 「…」 (NightManageSheet.swift): rename, player names, save videos to the gallery, recalculate the
 * statistics, the court calibration pictures, how long the analysis took, delete. Only this phone's things change.
 */
enum class ManageStart { MENU, NAMES }

private enum class ManagePage { NAMES, SAVE, COURT, TIMING }

/** The videos that can be saved, in this order (SaveVideoButton.order). */
private val saveOrder = listOf(
    "combined.mp4" to "羽毛球轨迹 + 骨架", "skeleton.mp4" to "骨架视频",
    "rallies.mp4" to "只有回合的精简版", "longest.mp4" to "最长的几个回合",
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ManageSheet(model: ResultModel, nav: Nav, start: ManageStart, onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    val job = model.job ?: return
    var page by remember { mutableStateOf(if (start == ManageStart.NAMES) ManagePage.NAMES else null) }
    var renaming by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val files = saveOrder.mapNotNull { (name, title) -> model.file(name)?.let { it to tr(title) } }
    val court = listOfNotNull(
        (model.file("court.png") ?: model.file("court.jpg"))?.let { it to tr("绿线应该压在球场的白线上。压得不准的话，位置和距离都会偏，可以「重新分析」。") },
        (model.file("court.rejected.png") ?: model.file("court.rejected.jpg"))?.let { it to tr("自动标定找到的最好结果（红线），没有采用。") },
    )

    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheet, containerColor = Night.bg, contentColor = Night.text,
        dragHandle = null) {
        val p = page
        if (p != null) BackHandler { page = null }
        Column(Modifier.fillMaxSize()) {
            ResultTopBar(
                title = when (p) {
                    ManagePage.NAMES -> tr("球员名字"); ManagePage.SAVE -> tr("存视频到相册")
                    ManagePage.COURT -> tr("球场标定"); ManagePage.TIMING -> tr("分析用了多久"); null -> ""
                },
                onBack = { if (p != null) page = null else onDismiss() },
                action = tr("完成"), onAction = onDismiss,
            )
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(top = 8.dp, bottom = 32.dp),
                verticalArrangement = Arrangement.spacedBy(if (p == null) 20.dp else 14.dp)) {
                when (p) {
                    null -> {
                        Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(job.displayTitle, style = Night.text(24.sp, FontWeight.Bold), maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(meta(model), style = Night.text(13.sp, color = Night.secondary))
                        }
                        NightGroup(listOf(
                            { NightRow(tr("改标题"), icon = Icons.Filled.Edit, onClick = { renaming = true }) },
                            { NightRow(tr("球员名字"), sub = playerList(model), icon = Icons.Filled.Person, onClick = { page = ManagePage.NAMES }) },
                        ))
                        val running = ResultRefinish.running
                        val rows = mutableListOf<@Composable () -> Unit>()
                        if (files.isNotEmpty()) rows += { NightRow(tr("存视频到相册"), sub = L10n.list(files.map { it.second }), icon = Icons.Filled.KeyboardArrowDown, onClick = { page = ManagePage.SAVE }) }
                        if (ResultRefinish.canRefinish(ctx, model.jobId)) rows += {
                            NightRow(
                                if (running == model.jobId) tr("正在重算…") else tr("重算统计"),
                                sub = ResultRefinish.status[model.jobId] ?: tr("用新名字和你标的回合胜负重算，不用原片"),
                                icon = Icons.Filled.Build,
                                onClick = if (running == null) ({ model.markClean(); ResultRefinish.start(ctx, model.jobId) }) else null,
                            ) { if (running == model.jobId) CircularProgressIndicator(Modifier.size(20.dp), color = Night.secondary, strokeWidth = 2.dp) }
                        }
                        if (court.isNotEmpty()) rows += { NightRow(tr("看球场标得准不准"), icon = Icons.Filled.Place, onClick = { page = ManagePage.COURT }) }
                        rows += { NightRow(tr("分析用了多久"), icon = Icons.Filled.DateRange, onClick = { page = ManagePage.TIMING }) }
                        NightGroup(rows)
                        NightGroup(listOf({ NightRow(tr("删除这段录像"), icon = Icons.Filled.Delete, color = Night.red, onClick = { confirmDelete = true }) {} }))
                        Text(tr("删除只删这台手机上的分析结果和回合视频，相册里的原片不受影响。"), style = Night.text(13.sp, color = Night.secondary),
                            modifier = Modifier.padding(horizontal = 4.dp))
                    }
                    ManagePage.NAMES -> PlayersBox(model)
                    ManagePage.SAVE -> {
                        files.forEach { (f, title) ->
                            Column(Modifier.nightCard(16.dp, 20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text(title, style = Night.text(16.sp, FontWeight.SemiBold))
                                SaveVideoButton(f, job.displayTitle)
                            }
                        }
                        Text(tr("存的是剪好的回合视频。原片一直在相册里，App 不留。"), style = Night.text(13.sp, color = Night.secondary))
                    }
                    ManagePage.COURT -> court.forEach { (f, note) ->
                        Column(Modifier.nightCard(12.dp, 20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            ResultImage(f)
                            Text(note, style = Night.text(13.sp, color = Night.secondary))
                        }
                    }
                    ManagePage.TIMING -> Steps(model)
                }
            }
        }
    }

    if (renaming) {
        var title by remember { mutableStateOf(job.title) }
        AlertDialog(
            onDismissRequest = { renaming = false },
            title = { Text(tr("改标题")) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(tr("空着就用文件名 %s。", job.filename))
                    OutlinedTextField(title, { title = it }, placeholder = { Text(job.filename) }, singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), colors = fieldColors())
                }
            },
            confirmButton = { TextButton({ model.rename(title); renaming = false }) { Text(tr("保存")) } },
            dismissButton = { TextButton({ renaming = false }) { Text(tr("取消")) } },
            containerColor = Night.surface2, titleContentColor = Night.text, textContentColor = Night.soft,
        )
    }
    if (confirmDelete) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text(tr("删除这段录像的分析结果？")) },
            text = { Text(tr("结果和回合视频会从这台手机上删掉，不能恢复。相册里的原片不受影响。")) },
            confirmButton = {
                TextButton({
                    confirmDelete = false
                    model.pauseAll()
                    model.markClean()
                    onDismiss()
                    nav.pop()
                    val store = JobStore.get(ctx)
                    Thread { store.delete(model.jobId) }.start()
                }) { Text(tr("删除"), color = Night.red) }
            },
            dismissButton = { TextButton({ confirmDelete = false }) { Text(tr("取消")) } },
            containerColor = Night.surface2, titleContentColor = Night.text, textContentColor = Night.soft,
        )
    }
}

@Composable
internal fun fieldColors() = OutlinedTextFieldDefaults.colors(
    focusedTextColor = Night.text, unfocusedTextColor = Night.text, focusedBorderColor = Night.outline, unfocusedBorderColor = Night.line,
    cursorColor = Night.accent, focusedPlaceholderColor = Night.faint, unfocusedPlaceholderColor = Night.faint,
    focusedContainerColor = Night.surface, unfocusedContainerColor = Night.surface,
)

private fun meta(model: ResultModel): String {
    val job = model.job ?: return ""
    val parts = mutableListOf(job.filename)
    job.meta["height"]?.let { h ->
        parts += (if (h >= 2160) "4K" else "${h.roundToInt()}p") + (job.meta["fps"]?.let { tr(" %d 帧", it.roundToInt()) } ?: "")
    }
    parts += L10n.singles(job.singles)
    if (job.region != null) parts += tr("有分析区域")
    return parts.joinToString(" · ")
}

private fun playerList(model: ResultModel): String {
    val who = model.names()
    val a = model.movement?.optJSONArray("players") ?: return ""
    return L10n.list((0 until a.length()).mapNotNull { a.getJSONObject(it).optString("id").ifEmpty { null } }.map { who[it] ?: L10n.player(it) })
}

/** A picture from the results, as wide as the card. */
@Composable
internal fun ResultImage(f: File) {
    val bmp = remember(f.path, f.lastModified()) { runCatching { BitmapFactory.decodeFile(f.path)?.asImageBitmap() }.getOrNull() } ?: return
    Image(bmp, null, Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)), contentScale = ContentScale.FillWidth)
}

/** 球员是谁 (ResultParts.swift PlayersBox, editing): the numbered picture, a field per player, save. */
@Composable
private fun PlayersBox(model: ResultModel) {
    val ctx = LocalContext.current
    val a = model.movement?.optJSONArray("players")
    val list = a?.let { (0 until it.length()).map { i -> it.getJSONObject(i) } } ?: emptyList()
    val pic = model.file("players.png") ?: model.file("players.jpg")
    if (pic == null && list.isEmpty()) return
    val inputs = remember { mutableStateMapOf<String, String>().apply { model.job?.names?.forEach { (k, v) -> put(k.toString(), v) } } }
    var note by remember { mutableStateOf<String?>(null) }
    val baked = model.bakedNames()
    Column(Modifier.nightCard(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(tr("球员是谁"), style = Night.text(20.sp, FontWeight.Bold))
        if (pic != null) ResultImage(pic)
        if (list.isNotEmpty()) {
            Text(tr("照着上面图里的编号填名字，空着就还叫「球员 N」。名字只属于这一段录像。"), style = Night.text(13.sp, color = Night.secondary))
            list.forEach { p ->
                val id = p.optString("id", "?")
                val side = p.str("side")?.let { L10n.side(it) } ?: ""
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("%s 号", id) + (if (side.isEmpty()) "" else " · $side"), style = Night.text(15.sp), maxLines = 1,
                        modifier = Modifier.width(if (L10n.lang == "en") 124.dp else 90.dp))
                    OutlinedTextField(inputs[id] ?: "", { inputs[id] = it.take(20) }, singleLine = true, modifier = Modifier.weight(1f),
                        placeholder = { Text(baked[id]?.let { L10n.name(it) } ?: L10n.player(id)) }, colors = fieldColors())
                }
            }
            NightOutlineButton(tr("保存名字")) {
                val names = mutableMapOf<Int, String>()
                for (p in list) {
                    val id = p.optString("id")
                    val v = (inputs[id] ?: "").trim()
                    if (v.isNotEmpty()) id.toIntOrNull()?.let { names[it] = v }
                }
                model.setNames(names)
                note = if (ResultRefinish.canRefinish(ctx, model.jobId)) {
                    model.markClean()
                    ResultRefinish.start(ctx, model.jobId, tr("球员名字改了"))
                    tr("已保存，正在用新名字重画卡片。")
                } else tr("已保存。这台手机上没有这段录像的逐帧结果了，卡片图片上的名字不会变。")
            }
            val status = if (note != null) ResultRefinish.status[model.jobId] ?: note else null
            if (status != null) Text(status, style = Night.text(13.sp, color = Night.secondary))
        }
    }
}

/** 存到相册 (SaveVideoButton): a copy in the phone's gallery (Movies), named after the recording. */
@Composable
private fun SaveVideoButton(f: File, title: String) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var state by remember { mutableStateOf<String?>(null) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        NightOutlineButton(if (busy) tr("正在存…") else tr("存到相册（%s）", Fmt.bytes(f.length())), height = 36.dp) {
            if (busy) return@NightOutlineButton
            busy = true
            scope.launch {
                state = withContext(Dispatchers.IO) {
                    runCatching { saveToGallery(ctx, f, title) }.fold({ tr("已存到相册") }, { tr("没存上：%s", it.message ?: "") })
                }
                busy = false
            }
        }
        Spacer(Modifier.width(8.dp))
        state?.let { Text(it, style = Night.text(12.sp, color = Night.secondary), modifier = Modifier.widthIn(max = 200.dp)) }
    }
}

private fun saveToGallery(ctx: Context, f: File, title: String) {
    val stem = title.replace(Regex("""[\\/:*?"<>|]+"""), " ")
    val values = ContentValues().apply {
        put(MediaStore.Video.Media.DISPLAY_NAME, "${stem}_${f.name.split('.').takeLast(2).joinToString(".")}")
        put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
        if (android.os.Build.VERSION.SDK_INT >= 29) {
            put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_MOVIES)
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }
    }
    val resolver = ctx.contentResolver
    val collection = if (android.os.Build.VERSION.SDK_INT >= 29) MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    else MediaStore.Video.Media.EXTERNAL_CONTENT_URI
    val uri = resolver.insert(collection, values) ?: error("MediaStore")
    try {
        resolver.openOutputStream(uri)?.use { out -> f.inputStream().use { it.copyTo(out) } } ?: error("MediaStore")
        if (android.os.Build.VERSION.SDK_INT >= 29) resolver.update(uri, ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }, null, null)
    } catch (e: Exception) {
        resolver.delete(uri, null, null)
        throw e
    }
}

/** 分析用了多久 (StepsView): each step's time, and the whole. */
@Composable
private fun Steps(model: ResultModel) {
    val job = model.job ?: return
    val secs = job.seconds
    val order = Steps.all.filter { it in secs } + secs.keys.filter { it !in Steps.all }
    Column(Modifier.nightCard(16.dp, 20.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(tr("分析用时 %s", Fmt.dur(secs.values.sum())) + (job.meta["duration"]?.let { tr("（录像 %s）", Fmt.dur(it)) } ?: ""),
            style = Night.text(13.sp, color = Night.secondary))
        order.forEach { s ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("✓", style = Night.text(15.sp, color = Night.green), modifier = Modifier.width(22.dp))
                Text(stepName(s), style = Night.text(15.sp), modifier = Modifier.weight(1f))
                Text(Fmt.dur(secs[s] ?: 0.0), style = Night.text(12.sp, color = Night.secondary).copy(fontFeatureSettings = "tnum"))
            }
        }
        if (order.isEmpty()) Spacer(Modifier.height(1.dp).background(Night.line))
    }
}

/** DeviceStep.label. */
private fun stepName(s: String): String = when (s) {
    "calibrate" -> tr("标定球场"); "background" -> tr("准备找球"); "frames" -> tr("逐帧找人和球"); "people" -> tr("跑动和站位")
    "shuttle" -> tr("球的轨迹"); "strokes" -> tr("击球和类型"); "points" -> tr("回合得失分"); "technique" -> tr("击球动作")
    "shots" -> tr("逐拍截图"); "pictures" -> tr("封面和卡片"); "video" -> tr("剪回合视频"); else -> s
}
