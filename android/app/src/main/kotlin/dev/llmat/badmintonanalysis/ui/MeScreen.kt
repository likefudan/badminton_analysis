package dev.llmat.badmintonanalysis.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Star
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.jobs.Job
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.jobs.ModelStore
import java.io.File

/**
 * 「我」 (the iPhone's NightMeView, without the account: nothing needs signing in): storage (per recording, delete),
 * the analysis models, the default mode, how to film, the language, about.
 */
@Composable
fun MeScreen(nav: Nav) {
    val ctx = LocalContext.current
    var page by remember { mutableStateOf<String?>(null) }
    BackHandler(page != null) { page = null }
    val prefs = remember { ctx.getSharedPreferences("settings", android.content.Context.MODE_PRIVATE) }
    var mode by remember { mutableStateOf(prefs.getString("mode", "doubles") ?: "doubles") }
    val store = JobStore.get(ctx)
    val jobs by store.jobs.collectAsState()
    val models = remember { ModelStore(ctx).current() }

    Column(Modifier.fillMaxSize().background(Night.bg).statusBarsPadding()) {
        TopBar(when (page) { "storage" -> tr("存储空间"); "models" -> tr("分析模型"); "filming" -> tr("拍摄指南"); "about" -> tr("关于"); else -> tr("我") }) {
            if (page != null) page = null else nav.pop()
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(top = 8.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(24.dp)) {
            when (page) {
                "storage" -> Storage(store, jobs)
                "models" -> Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    NightGroup(listOf(
                        { NightRow(tr("版本"), trailing = { Text(models?.version ?: "—", style = Night.text(15.sp, color = Night.secondary)) }) },
                        { NightRow(tr("占用空间"), trailing = { Text(models?.let { Fmt.bytes(size(it.dir)) } ?: "—", style = Night.text(15.sp, color = Night.secondary)) }) },
                    ))
                    Text(tr("录像在这台手机上分析，用的就是这一套分析模型。它不在安装包里，第一次分析前要下载一次。"), style = Night.text(13.sp, color = Night.secondary), modifier = Modifier.padding(horizontal = 4.dp))
                }
                "filming" -> Column(Modifier.nightCard(16.dp, 20.dp)) { FilmingTips() }
                "about" -> Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    NightGroup(listOf(
                        { NightRow(tr("版本"), trailing = { Text(ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: "", style = Night.text(15.sp, color = Night.secondary)) }) },
                    ))
                    Text(tr("录像在这台手机上分析，不用登录，也不上传。"), style = Night.text(13.sp, color = Night.secondary), modifier = Modifier.padding(horizontal = 4.dp))
                }
                else -> {
                    Column(Modifier.nightCard(16.dp, 20.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(tr("不登录就能用"), style = Night.text(22.sp, FontWeight.Bold))
                        Text(tr("录像和分析结果都留在这台手机里。"), style = Night.text(15.sp, color = Night.secondary))
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        NightSectionTitle(tr("录像和分析"))
                        var modeMenu by remember { mutableStateOf(false) }
                        NightGroup(listOf(
                            { NightRow(tr("存储空间"), icon = Icons.Default.Delete, onClick = { page = "storage" }, trailing = {
                                Text(Fmt.bytes(size(store.root) + (models?.let { size(it.dir) } ?: 0)), style = Night.text(15.sp, color = Night.secondary)); NightChevron() }) },
                            { NightRow(tr("分析模型"), icon = Icons.Default.Star, onClick = { page = "models" }, trailing = {
                                Text(models?.version ?: tr("还没有下载分析模型"), style = Night.text(15.sp, color = Night.secondary), maxLines = 1); NightChevron() }) },
                            { Box { NightRow(tr("默认打法"), icon = Icons.Default.Person, onClick = { modeMenu = true }, trailing = {
                                Text(if (mode == "singles") tr("单打") else tr("双打"), style = Night.text(15.sp, color = Night.secondary)) })
                                DropdownMenu(modeMenu, { modeMenu = false }) {
                                    for ((v, l) in listOf("doubles" to tr("双打"), "singles" to tr("单打"))) DropdownMenuItem({ Text(l) }, {
                                        mode = v; prefs.edit().putString("mode", v).apply(); modeMenu = false })
                                }
                            } },
                        ))
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        NightSectionTitle(tr("帮助"))
                        NightGroup(listOf({ NightRow(tr("拍摄指南"), icon = Icons.Default.Info, onClick = { page = "filming" }) }))
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        NightSectionTitle(tr("其他"))
                        var langMenu by remember { mutableStateOf(false) }
                        NightGroup(listOf(
                            { Box { NightRow(tr("语言"), icon = Icons.Default.Settings, onClick = { langMenu = true }, trailing = {
                                Text(languageName(L10n.choice), style = Night.text(15.sp, color = Night.secondary)) })
                                DropdownMenu(langMenu, { langMenu = false }) {
                                    for (c in listOf(L10n.SYSTEM, "zh-Hans", "en", "zh-Hant")) DropdownMenuItem({ Text(languageName(c)) }, { L10n.pick(c); langMenu = false })
                                }
                            } },
                            { NightRow(tr("关于"), icon = Icons.Default.Info, onClick = { page = "about" }) },
                        ))
                    }
                }
            }
        }
    }
}

private fun languageName(c: String) = when (c) { "zh-Hans" -> "简体中文"; "en" -> "English"; "zh-Hant" -> "繁體中文"; else -> tr("跟随系统") }

fun size(f: File): Long = if (f.isFile) f.length() else f.listFiles()?.sumOf { size(it) } ?: 0

@Composable
private fun Storage(store: JobStore, jobs: List<Job>) {
    var confirm by remember { mutableStateOf<Job?>(null) }
    NightSectionTitle(tr("按录像清理"))
    if (jobs.isEmpty()) Text(tr("这台手机上没有录像。"), style = Night.text(15.sp, color = Night.secondary), modifier = Modifier.padding(horizontal = 4.dp))
    else NightGroup(jobs.map { j -> {
        NightRow(j.displayTitle, sub = Fmt.short(j.shotAt ?: j.created), onClick = { confirm = j }, trailing = {
            Text(Fmt.bytes(size(store.dir(j.id))), style = Night.text(15.sp, color = Night.secondary)) })
    } })
    Text(tr("删掉一段，它的分析结果和回合视频就从这台手机上没了，不能恢复。相册里的原片不算在内，也不会被 App 删掉，以后可以再分析一次。"),
        style = Night.text(13.sp, color = Night.secondary), modifier = Modifier.padding(horizontal = 4.dp))
    confirm?.let { j ->
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text(j.displayTitle) },
            text = { Text(tr("分析结果和回合视频会从这台手机上删掉，不能恢复。相册里的原片不受影响。")) },
            confirmButton = { TextButton({ store.delete(j.id); confirm = null }) { Text(tr("删除"), color = Night.red) } },
            dismissButton = { TextButton({ confirm = null }) { Text(tr("取消")) } },
            containerColor = Night.surface2, titleContentColor = Night.text, textContentColor = Night.soft,
        )
    }
}

@Suppress("unused") private fun unusedClick(m: Modifier) = m.clickable {}
