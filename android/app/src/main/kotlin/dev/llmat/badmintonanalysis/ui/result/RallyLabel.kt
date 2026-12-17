package dev.llmat.badmintonanalysis.ui.result

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Warning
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.jobs.JobStore
import dev.llmat.badmintonanalysis.ui.Fmt
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.Nav
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.NightOutlineButton
import dev.llmat.badmintonanalysis.ui.NightPrimaryButton
import dev.llmat.badmintonanalysis.ui.Screen
import dev.llmat.badmintonanalysis.ui.tr

/**
 * The rally strip (NightResultView.swift RallyStrip): one cell per rally, as wide as its shots, coloured by who won
 * (pale gold = near, misty blue = far, grey = not judged).
 */
@Composable
fun RallyStrip(table: RallyTable, height: Dp = 28.dp, legend: Boolean = true, current: Int? = null, tap: (RallyTable.Row) -> Unit) {
    val rows = table.rows.filter { !it.deadBall }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        BoxWithConstraints(Modifier.fillMaxWidth().height(height)) {
            val gap = if (rows.size > 60) 1f else 2f
            val total = maxOf(1, rows.sumOf { maxOf(1, it.hits) }).toFloat()
            val free = maxOf(0f, maxWidth.value - gap * maxOf(0, rows.size - 1))
            Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(gap.dp), verticalAlignment = Alignment.CenterVertically) {
                rows.forEach { r ->
                    val on = current == r.lastFrame
                    val shape = RoundedCornerShape(3.dp)
                    Box(
                        Modifier.width(maxOf(2f, free * maxOf(1, r.hits) / total).dp)
                            .height(if (on) height else height - (if (current == null) 0.dp else 8.dp))
                            .clip(shape).background(ResultModel.rallyColor(r))
                            .let { if (on) it.border(1.5.dp, Night.text, shape) else it }
                            .semantics { contentDescription = tr("回合 %d，%d 拍", r.n, r.hits) }
                            .clickable { tap(r) },
                    )
                }
            }
        }
        if (legend) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(tr("一格一个回合，点一下跳过去"), style = Night.text(12.sp, color = Night.secondary), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                LegendDot(Night.near, tr("近端赢"))
                LegendDot(Night.far, tr("远端赢"))
            }
        }
    }
}

/**
 * 补标回合 (NightRallyLabelView.swift): one rally at a time that has no winner yet; its last seconds play by themselves,
 * 「近端赢」 or 「远端赢」 saves and goes to the next. When all have been seen, every rally in a list (each can be changed);
 * those that don't match the serve (the winner didn't serve next) first and marked.
 */
@Composable
fun RallyLabelPage(model: ResultModel, nav: Nav) {
    val ctx = LocalContext.current
    val jobs by JobStore.get(ctx).jobs.collectAsState()
    val job = jobs.firstOrNull { it.id == model.jobId }
    val table = remember(model.points, job?.rallyWinners, job?.rallyEdits) { model.table }
    var at by remember { mutableStateOf<Int?>(null) }
    var skipped by remember { mutableStateOf(setOf<Int>()) }
    var started by remember { mutableStateOf(false) }
    val mainName = model.mainVideo()
    val player = rememberResultPlayer(mainName?.let { model.file(it) })
    val full = mainName == ResultModel.FULL
    val fps = model.fps

    fun judged(r: RallyTable.Row) = r.deadBall || (r.winnerSide != null && r.confidence in RallyTable.COUNTED)
    /** Still to call: not judged by the program, and not a dead ball by the program. */
    fun todo(t: RallyTable) = t.rows.filter { !judged(it) && !(it.programDead && it.labelFrame == null) }
    fun next(t: RallyTable, after: Int?): Int? {
        val rest = todo(t).filter { it.lastFrame !in skipped && it.lastFrame != after }
        if (after != null) rest.firstOrNull { it.lastFrame > after }?.let { return it.lastFrame }
        return rest.firstOrNull()?.lastFrame
    }
    /** The rally's last 4 seconds, stopping 2 s after its last hit. */
    fun replay(r: RallyTable.Row) {
        val name = mainName ?: return
        val p = player ?: return
        val end = r.lastFrame / fps
        p.stopAt(model.videoTime(name, end + 2))
        p.seek(model.videoTime(name, maxOf(r.startS, end - 4)), exact = true)
        p.play()
    }
    fun go(frame: Int?) {
        at = frame
        val r = frame?.let { f -> model.table?.rows?.firstOrNull { it.lastFrame == f } }
        if (r == null) { player?.clearStop(); player?.pause(); return }
        // a rally the video does not hold is not played: it would show some other rally
        if (mainName != null && !model.inMainVideo(mainName, r.lastFrame / fps)) { player?.clearStop(); player?.pause(); return }
        replay(r)
    }
    fun label(r: RallyTable.Row, winner: String) {
        model.setWinner(r, winner)
        model.table?.let { go(next(it, r.lastFrame)) }
    }

    LaunchedEffect(Unit) { model.load() }
    LaunchedEffect(table != null, player) {
        val t = table
        if (!started && t != null && (player != null || mainName == null)) { started = true; go(next(t, null)) }
    }
    DisposableEffect(Unit) { onDispose { player?.clearStop() } }

    Column(Modifier.fillMaxSize().background(Night.bg).statusBarsPadding().navigationBarsPadding()) {
        ResultTopBar(tr("谁赢了这一分"), onBack = { nav.pop() })
        val t = table
        val r = t?.rows?.firstOrNull { it.lastFrame == at }
        when {
            t != null && r != null -> Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
                LabelPage(model, t, r, todo(t).size, player, full, fps, mainName,
                    isTodo = todo(t).any { it.lastFrame == r.lastFrame },
                    go = ::go, replay = { replay(r) }, label = { label(r, it) },
                    skip = { skipped = skipped + r.lastFrame; go(next(t, r.lastFrame)) },
                    adjust = { player?.clearStop(); player?.pause(); nav.push(Screen.RallyEdit(model.jobId, rowStartS = r.startS)) },
                    playWhole = {
                        player?.let { p -> p.stopAt(r.endS + 1); p.seek(maxOf(0.0, r.startS - 0.5), exact = true); p.play() }
                    },
                    missedAfter = {
                        player?.clearStop(); player?.pause()
                        val hi = t.rows.filter { !it.deadBall }.firstOrNull { it.startS >= r.endS + 0.01 }?.startS ?: (r.endS + 30)
                        nav.push(Screen.RallyEdit(model.jobId, missedAtS = r.endS + 4, afterS = r.endS, beforeS = hi))
                    },
                )
            }
            t != null && started -> Done(model, t, todo(t).size, go = ::go,
                again = { skipped = emptySet(); go(next(t, null)) }, finish = { nav.pop() })
            else -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = Night.secondary) }
        }
    }
}

@Composable
private fun LabelPage(
    model: ResultModel, t: RallyTable, r: RallyTable.Row, left: Int, player: ResultPlayer?, full: Boolean, fps: Double, mainName: String?,
    isTodo: Boolean, go: (Int?) -> Unit, replay: () -> Unit, label: (String) -> Unit, skip: () -> Unit,
    adjust: () -> Unit, playWhole: () -> Unit, missedAfter: () -> Unit,
) {
    val who = model.names()
    if (player != null) {
        Box {
            ResultVideoView(player)
            Box(
                Modifier.align(Alignment.BottomEnd).padding(8.dp).size(44.dp).clip(CircleShape).background(Night.bg.copy(alpha = 0.72f))
                    .clickable(onClick = replay).semantics { contentDescription = tr("再看一遍") },
                contentAlignment = Alignment.Center,
            ) { Icon(Icons.Filled.Refresh, null, tint = Night.text, modifier = Modifier.size(20.dp)) }
        }
    }
    Box(Modifier.padding(horizontal = 16.dp).padding(top = 12.dp)) {
        RallyStrip(t, height = 22.dp, legend = false, current = r.lastFrame) { go(it.lastFrame) }
    }
    Column(Modifier.padding(horizontal = 16.dp).padding(top = 22.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(tr("回合 %d · %s 开始", r.n, Fmt.clock(r.startS)) + (if (left > 0) tr(" · 还剩 %d 个没判", left) else ""),
            style = Night.text(13.sp, color = Night.secondary))
        Text(headline(r, who), style = Night.text(24.sp, FontWeight.Bold))
        Text(why(model, r, mainName, fps), style = Night.text(14.sp, color = Night.secondary))
        model.serveClashes(t).firstOrNull { it.rally == r.lastFrame }?.let { c ->
            ClashLabel(clashText(c), 14, Modifier.padding(top = 4.dp))
        }
    }
    Row(Modifier.padding(horizontal = 16.dp).padding(top = 22.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        listOf("near" to tr("近端赢"), "far" to tr("远端赢")).forEach { (side, title) ->
            val on = r.labelWinner == side
            val color = Night.side(side)
            val names = t.players.filter { it.side == side }.map { who[it.id] ?: L10n.player(it.id) }
            val shape = RoundedCornerShape(20.dp)
            Column(
                Modifier.weight(1f).defaultMinSize(minHeight = 76.dp).clip(shape).background(if (on) color else Color.Transparent)
                    .border(1.5.dp, color, shape).clickable { label(side) }.padding(8.dp),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
            ) {
                Text(title, style = Night.text(18.sp, FontWeight.Bold, if (on) Night.onSide else color))
                if (names.isNotEmpty()) Text(L10n.list(names), style = Night.text(13.sp, color = if (on) Night.onSide.copy(alpha = 0.8f) else Night.secondary),
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
    if (full) {
        Row(Modifier.padding(horizontal = 16.dp).padding(top = 12.dp).fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(Night.surface).padding(14.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(if (r.editId == null) tr("开头或结尾切得不对？") else tr("开始和结束是你调过的"), style = Night.text(15.sp, FontWeight.Bold))
                Text(tr("漏了发球、结束太早，或者其实是两个回合"), style = Night.text(12.sp, color = Night.secondary), maxLines = 2)
            }
            Spacer(Modifier.width(4.dp))
            Box(Modifier.defaultMinSize(minHeight = 44.dp).clip(CircleShape).background(Night.accent).clickable(onClick = adjust).padding(horizontal = 14.dp),
                contentAlignment = Alignment.Center) {
                Text(tr("调整起止"), style = Night.text(14.sp, FontWeight.Bold, Night.onAccent))
            }
        }
    }
    Row(Modifier.padding(horizontal = 16.dp).padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        ResultPlainButton(if (r.labelWinner == "none") tr("已标成不算") else tr("这不算一个回合"), Modifier.weight(1f)) { label("none") }
        if (isTodo) ResultPlainButton(tr("跳过，看下一个"), Modifier.weight(1f), onClick = skip)
        else ResultPlainButton(tr("回到全部回合"), Modifier.weight(1f)) { go(null) }
    }
    if (full) {
        Row(Modifier.padding(horizontal = 16.dp).padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            ResultPlainButton(tr("从头放这个回合"), Modifier.weight(1f), weight = FontWeight.Normal, onClick = playWhole)
            ResultPlainButton(tr("这里漏了一个回合"), Modifier.weight(1f), weight = FontWeight.Normal, onClick = missedAfter)
        }
    }
}

@Composable
private fun ClashLabel(text: String, size: Int, modifier: Modifier = Modifier) {
    Row(modifier, verticalAlignment = Alignment.Top) {
        Icon(Icons.Filled.Warning, null, tint = Night.red, modifier = Modifier.padding(top = 2.dp).size(size.dp))
        Spacer(Modifier.width(6.dp))
        Text(text, style = Night.text(size.sp, FontWeight.SemiBold, Night.red))
    }
}

/** All seen: the score, the rallies that don't match the serve, then every rally (tap one to change it). */
@Composable
private fun Done(model: ResultModel, t: RallyTable, todoN: Int, go: (Int?) -> Unit, again: () -> Unit, finish: () -> Unit) {
    val clashes = model.serveClashes(t)
    val real = t.rows.filter { !it.deadBall }
    val flagged = clashes.map { it.rally }.toSet()
    Column(Modifier.fillMaxSize()) {
        Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Icon(if (clashes.isEmpty()) Icons.Filled.CheckCircle else Icons.Filled.Warning, null,
                tint = if (clashes.isEmpty()) Night.green else Night.red, modifier = Modifier.padding(top = 20.dp).size(44.dp))
            Text(if (todoN == 0) tr("都标完了") else tr("这一轮看完了"), style = Night.text(24.sp, FontWeight.Bold))
            Row {
                Text("${t.sides["near"] ?: 0}", style = Night.num(44.sp).copy(color = Night.near))
                Text(" : ", style = Night.num(44.sp).copy(color = Night.dim))
                Text("${t.sides["far"] ?: 0}", style = Night.num(44.sp).copy(color = Night.far))
            }
            Text(tr("%d 个回合里判出 %d 个", t.total, t.judged) + (if (todoN == 0) "" else tr("，还有 %d 个跳过了", todoN)),
                style = Night.text(14.sp, color = Night.secondary))
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(Night.surface).padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(if (clashes.isEmpty()) tr("和发球都对得上") else tr("有 %d 个回合和发球对不上", clashes.size),
                    style = Night.text(16.sp, FontWeight.Bold, if (clashes.isEmpty()) Night.text else Night.red))
                Text(tr("赢了一分的一方，下一回合由他们发球。对不上的排在最前面，值得再看一眼：可能是标错了，也常常是程序把发球方认反了；隔了 1 分钟以上的（可能换了场地）不比。"),
                    style = Night.text(12.sp, color = Night.secondary))
            }
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(tr("点一个回合可以看录像、改输赢"), style = Night.text(13.sp, color = Night.secondary), modifier = Modifier.fillMaxWidth())
                (real.filter { it.lastFrame in flagged } + real.filter { it.lastFrame !in flagged }).forEach { r ->
                    RallyRow(r, clashes.firstOrNull { it.rally == r.lastFrame }) { go(r.lastFrame) }
                }
            }
        }
        Column(Modifier.padding(horizontal = 20.dp).padding(top = 8.dp, bottom = 20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (todoN > 0) NightOutlineButton(tr("再看一遍跳过的"), Modifier.fillMaxWidth(), height = 52.dp, onClick = again)
            NightPrimaryButton(tr("完成"), onClick = finish)
        }
    }
}

/** A rally in the list: its number, start time, shots, who won; a clash with the serve written out. */
@Composable
private fun RallyRow(r: RallyTable.Row, clash: RallyTable.ServeClash?, onClick: () -> Unit) {
    val w = if (r.confidence in RallyTable.COUNTED) r.winnerSide else null
    val shape = RoundedCornerShape(16.dp)
    Column(
        Modifier.fillMaxWidth().clip(shape).background(Night.surface).let { if (clash != null) it.border(1.5.dp, Night.red, shape) else it }
            .clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("${r.n}", style = Night.num(17.sp).copy(color = Night.text), modifier = Modifier.widthIn(min = 28.dp))
            Spacer(Modifier.width(10.dp))
            Text(tr("%s · %d 拍", Fmt.clock(r.startS), r.hits), style = Night.text(14.sp, color = Night.secondary), modifier = Modifier.weight(1f))
            Text(
                w?.let { if (it == "far") tr("远端赢") else tr("近端赢") } ?: tr("没判"),
                style = Night.text(13.sp, FontWeight.Bold, if (w == null) Night.secondary else Night.onSide),
                modifier = Modifier.clip(CircleShape).background(w?.let { Night.side(it) } ?: Night.unjudged).padding(horizontal = 10.dp, vertical = 5.dp),
            )
            Spacer(Modifier.width(10.dp))
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = Night.dim, modifier = Modifier.size(16.dp))
        }
        if (clash != null) ClashLabel(clashText(clash), 13)
    }
}

private fun clashText(c: RallyTable.ServeClash) =
    if (c.won == "far") tr("可能标错了：标的是远端赢，但下一回合（第 %d 个）看起来是近端发球", c.nextN)
    else tr("可能标错了：标的是近端赢，但下一回合（第 %d 个）看起来是远端发球", c.nextN)

private fun headline(r: RallyTable.Row, who: Map<String, String>): String {
    val id = r.lastPlayer ?: return tr("%d 拍", r.hits)
    val name = who[id] ?: L10n.player(id)
    return if (r.lastNeedsReview || r.lastType.isEmpty()) tr("%d 拍，最后一拍是%s打的", r.hits, name)
    else tr("%d 拍，最后一拍是%s的%s", r.hits, name, L10n.term(r.lastType))
}

private fun why(model: ResultModel, r: RallyTable.Row, mainName: String?, fps: Double): String {
    if (mainName != null && !model.inMainVideo(mainName, r.lastFrame / fps)) {
        return if (mainName == "longest.mp4") tr("回合精简版没有剪成，现在只有最长几个回合的集锦，里面没有这个回合，放不出来。")
        else tr("这段回合视频是旧办法剪的，里面没有这个回合，放不出来。重新分析这段录像后就有了。")
    }
    if (r.labelFrame != null || r.confidence == "manual") return tr("这个回合你标过了，可以改。")
    if (r.winnerSide != null && r.confidence in RallyTable.COUNTED) return tr("程序看到了捡球，判了这个结果，已经算进比分；不对可以改。")
    if (r.winnerSide != null) return tr("程序猜了一个结果，但把握不大，所以没算进比分。")
    return tr("程序没看到有人捡球，所以没判。")
}
