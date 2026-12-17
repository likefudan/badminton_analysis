package dev.llmat.badmintonanalysis.ui.result

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Star
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.engine.Native
import dev.llmat.badmintonanalysis.ui.L10n
import dev.llmat.badmintonanalysis.ui.Nav
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.NightOutlineButton
import dev.llmat.badmintonanalysis.ui.nightCard
import dev.llmat.badmintonanalysis.ui.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * 「AI 教练」 (the iPhone's NightReviewTab / ReviewTab), offline only: nothing is uploaded and there is no sign-in on
 * Android, so the server-written AI report, follow-up questions and quotas are left out. What is here: every
 * player's short coach report (coach.json: one strength, at most two things to improve, each with a drill), and
 * 「复制提示词」 (CoachPrompt) to paste into the person's own AI app.
 */
@Composable
fun ReviewTab(model: ResultModel, nav: Nav) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var copied by remember { mutableStateOf<String?>(null) }
    val lang = L10n.lang
    // the coach report document (CoachReport.document) and the prompt, read off the main thread
    val loaded by produceState<ReviewLoaded?>(null, model.coach, model.movement, model.summary, lang) {
        value = withContext(Dispatchers.IO) {
            val doc = reviewCoachDocument(model, lang)
            ReviewLoaded(doc, reviewPrompt(model, doc))
        }
    }
    val doc = loaded?.doc
    val prompt = loaded?.prompt
    val reports = doc.jObjs("reports")

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.Star, null, tint = Night.secondary, modifier = Modifier.size(14.dp))
            Text("  " + tr("只根据算出来的数字写，没有看视频"), style = Night.text(13.sp, color = Night.secondary))
        }
        if (reports.isNotEmpty()) {
            Text(tr("每位球员一份短报告的草稿：程序从统计数字里选出一个优点、最多两个改进点，各配一条训练。想要更自然的说法，可以复制下面的提示词去问你自己的 AI。"),
                style = Night.text(14.sp, color = Night.soft), modifier = Modifier.nightCard(14.dp, 18.dp))
            for (r in reports) {
                Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    val shown = r.jStr("player_id")?.let { model.name(it) } ?: L10n.name(r.jStr("name") ?: "")
                    Text(shown, style = Night.text(18.sp, FontWeight.Bold))
                    ReviewMarkdown(r.optString("text"))
                }
            }
        }
        if (loaded != null && prompt == null) {
            Text(tr("这段录像没有可以写报告的统计摘要。"), style = Night.text(15.sp, color = Night.secondary), modifier = Modifier.nightCard(16.dp, 20.dp))
        } else if (prompt != null) {
            // 用你自己的 AI: the same prompt, for the person's own AI
            Column(Modifier.nightCard(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(tr("用你自己的 AI"), style = Night.text(18.sp, FontWeight.Bold))
                Text(tr("把提示词（每位球员一份短报告的草稿：一个优点、最多两个改进点和对应的训练，只有文字）复制出来，粘贴到你常用的 AI 里，它会改写成更自然的教练点评，也可以接着追问。"),
                    style = Night.text(14.sp, color = Night.secondary))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    NightOutlineButton(tr("复制提示词")) {
                        scope.launch {
                            // read again: the results may have changed since the page opened
                            val p = withContext(Dispatchers.IO) { reviewPrompt(model, reviewCoachDocument(model, L10n.lang)) }
                            if (p == null) { copied = tr("这段录像没有可以写报告的统计摘要"); return@launch }
                            ctx.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText(tr("复制提示词"), p))
                            copied = tr("已复制（%d 字），粘贴到你的 AI 里就行", p.codePointCount(0, p.length))
                        }
                    }
                    NightOutlineButton(tr("分享…")) {
                        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, prompt)
                        ctx.startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    }
                }
                copied?.let { Text(it, style = Night.text(13.sp, color = Night.secondary)) }
            }
        }
    }
}

private class ReviewLoaded(val doc: JSONObject?, val prompt: String?)

/**
 * The coach report document in the app's language (CoachReport.document(load:lang:)): through the Swift analysis
 * (bridge method "coachDocument"), which also works it out for older results and other languages; without that,
 * the coach.json the analysis wrote (Simplified Chinese only, as on the iPhone).
 */
private fun reviewCoachDocument(model: ResultModel, lang: String): JSONObject? {
    runCatching {
        Native.call("coachDocument", JSONObject().put("dir", model.resultsDir.path).put("stem", model.stem).put("lang", lang))
    }.getOrNull()?.let { d -> if (d.jObjs("reports").isNotEmpty()) return d }
    val c = model.coach ?: return null
    if (lang != "zh-Hans") return null
    val reports = c.jObjs("reports")
    return c.takeIf { reports.isNotEmpty() && reports.all { it.has("allowed") } && c.optString("prompt_all").isNotEmpty() }
}

/** The text 「复制提示词」 copies (ReviewTab.prompt): the coach report's prompt, else the older one (system prompt + statistics summary). */
private fun reviewPrompt(model: ResultModel, doc: JSONObject?): String? {
    doc?.optString("prompt_all")?.takeIf { it.isNotEmpty() }?.let { return it }
    val r = model.file("review.request.json")?.let { f -> runCatching { JSONObject(f.readText()) }.getOrNull() } ?: return null
    val user = r.optString("user").takeIf { it.isNotEmpty() } ?: return null
    return listOf(r.optString("system"), user).filter { it.isNotEmpty() }.joinToString("\n\n")
}
