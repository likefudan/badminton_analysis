package dev.llmat.badmintonanalysis.ui.result

import android.graphics.BitmapFactory
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.nightCard
import dev.llmat.badmintonanalysis.ui.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

// Small bits the 击球 / 跑位 / AI 教练 tabs share: JSON reading like the iPhone's JSONValue, the person chips,
// the 「这些数字是怎么算的」 card, the WaitingNote, and a result picture.

/** A JSON value as text, like JSONValue.string: numbers without ".0" when whole (player ids are numbers). */
internal fun jStr(v: Any?): String? = when (v) {
    is String -> v
    is Number -> v.toDouble().let { d -> if (d.isFinite() && d == Math.rint(d)) d.toLong().toString() else v.toString() }
    else -> null
}

/** A JSON value as a finite number (JSONValue.double). */
internal fun jNum(v: Any?): Double? = when (v) {
    is Number -> v.toDouble().takeIf { it.isFinite() }
    is String -> v.toDoubleOrNull()?.takeIf { it.isFinite() }
    else -> null
}

internal fun jTruthy(v: Any?): Boolean = when (v) {
    is Boolean -> v
    is Number -> v.toDouble().let { it != 0.0 && !it.isNaN() }
    is String -> v.isNotEmpty()
    is JSONArray -> v.length() > 0
    is JSONObject -> v.length() > 0
    else -> false
}

internal fun JSONArray?.jItems(): List<Any?> = this?.let { a -> (0 until a.length()).map { a.opt(it) } } ?: emptyList()
internal fun JSONObject?.jList(key: String): List<Any?> = this?.optJSONArray(key).jItems()
internal fun JSONObject?.jObjs(key: String): List<JSONObject> = jList(key).filterIsInstance<JSONObject>()
internal fun JSONObject?.jObj(key: String): JSONObject? = this?.optJSONObject(key)
internal fun JSONObject?.jNum(key: String): Double? = this?.opt(key).let(::jNum)
internal fun JSONObject?.jStr(key: String): String? = this?.opt(key).let(::jStr)
internal fun JSONObject?.jInt(key: String): Int? = jNum(key)?.toInt()
internal fun JSONObject?.jKeys(): List<String> = this?.keys()?.asSequence()?.toList() ?: emptyList()

/** A row of pickable capsules (NightChips: picking a person). */
@Composable
internal fun StrokesChips(items: List<Pair<String, String>>, selection: String, pick: (String) -> Unit) {
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for ((id, label) in items) {
            val on = id == selection
            Box(Modifier.defaultMinSize(minHeight = 44.dp).clickable(role = Role.Tab) { pick(id) }.semantics { selected = on },
                contentAlignment = Alignment.Center) {
                Box(
                    Modifier.height(36.dp).clip(CircleShape).background(if (on) Night.text else Color.Transparent)
                        .let { if (on) it else it.border(1.dp, Night.outline, CircleShape) }.padding(horizontal = 14.dp),
                    contentAlignment = Alignment.Center,
                ) { Text(label, style = Night.text(14.sp, FontWeight.SemiBold, if (on) Night.bg else Night.text), maxLines = 1) }
            }
        }
    }
}

/** 「这些数字是怎么算的」: a card that opens to an explanation. */
@Composable
internal fun StrokesHowCard(text: String) {
    var show by remember { mutableStateOf(false) }
    Column(Modifier.nightCard(16.dp, 20.dp).animateContentSize()) {
        Row(Modifier.fillMaxWidth().defaultMinSize(minHeight = 44.dp).clickable { show = !show }, verticalAlignment = Alignment.CenterVertically) {
            Text(tr("这些数字是怎么算的"), style = Night.text(16.sp, FontWeight.SemiBold), modifier = Modifier.weight(1f))
            Icon(if (show) Icons.Filled.KeyboardArrowUp else Icons.Filled.KeyboardArrowDown, null, tint = Night.faint, modifier = Modifier.size(20.dp))
        }
        if (show) Text(text, style = Night.text(13.sp, color = Night.secondary), modifier = Modifier.padding(bottom = 10.dp))
    }
}

/** Shown in a tab while there is nothing to show (WaitingNote). */
@Composable
internal fun StrokesWaitingNote() {
    Text(tr("这段录像没有这一项结果。"), style = Night.text(15.sp, color = Night.secondary), modifier = Modifier.nightCard())
}

/** A result picture, full width at its own aspect ratio (RemoteImage), decoded off the main thread and scaled down. */
@Composable
internal fun StrokesFileImage(file: File, modifier: Modifier = Modifier, description: String? = null, maxWidth: Int = 1600) {
    val bmp by produceState<ImageBitmap?>(null, file.path, file.length()) {
        value = withContext(Dispatchers.IO) {
            runCatching {
                val b = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(file.path, b)
                var sample = 1
                while (b.outWidth / (sample * 2) >= maxWidth) sample *= 2
                BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()
            }.getOrNull()
        }
    }
    val b = bmp
    if (b != null) {
        Image(b, description, modifier.fillMaxWidth().aspectRatio(b.width.toFloat() / b.height.coerceAtLeast(1)), contentScale = ContentScale.FillWidth)
    } else {
        Spacer(modifier.fillMaxWidth().aspectRatio(16f / 9f).background(Night.surface2))
    }
}

/** Jump the main video to a time (the iPhone's model.seek(video, t): plays from 1.5 s before, the page scrolls up to it). */
internal fun strokesSeek(model: ResultModel, t: Double) = model.seek(t)
