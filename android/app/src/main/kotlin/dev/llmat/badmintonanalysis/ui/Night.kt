package dev.llmat.badmintonanalysis.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * The app's dark design, as on the iPhone (ios/BadmintonAnalysis/App/Night.swift): a neutral dark ground, the
 * video at the top, colour only on small areas (the main button, small accents, the two sides near / far).
 */
object Night {
    private fun hex(v: Long, a: Float = 1f) = Color(((v shr 16) and 0xFF).toInt(), ((v shr 8) and 0xFF).toInt(), (v and 0xFF).toInt(), (a * 255).toInt())
    val bg = hex(0x0A0A0B)
    val surface = hex(0x151517)
    val surface2 = hex(0x1E1E21)
    val text = hex(0xF4F4F1)
    val soft = hex(0xCFCFCB)
    val secondary = hex(0x9D9DA2)
    val dim = hex(0x84848A)
    val faint = hex(0x5F5F65)
    val muted = hex(0x303034)
    val track = hex(0x242427)
    val chip = hex(0x2B2B2F)
    val band = hex(0x3F3F44)
    val unjudged = hex(0x48484D)
    val court = hex(0x1B2A25)
    val accent = hex(0xF1F0EA)
    val onAccent = hex(0x0E0E0F)
    val tint = hex(0xF1F0EA)
    val near = hex(0xE2D38C)
    val far = hex(0x8FA9C8)
    val onSide = hex(0x0E0E0F)
    val red = hex(0xE08E80)
    val green = hex(0x86C7A8)
    val line = Color.White.copy(alpha = 0.08f)
    val outline = Color.White.copy(alpha = 0.16f)

    fun side(s: String?) = if (s == "far") far else near

    /** Numbers: bold, tabular figures. */
    fun num(size: TextUnit) = TextStyle(fontSize = size, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Default, fontFeatureSettings = "tnum")
    fun text(size: TextUnit, weight: FontWeight = FontWeight.Normal, color: Color = text) = TextStyle(fontSize = size, fontWeight = weight, color = color)
}

fun Modifier.nightCard(padding: Dp = 16.dp, radius: Dp = 24.dp) =
    this.fillMaxWidth().clip(RoundedCornerShape(radius)).background(Night.surface).padding(padding)

/** The main button: an off-white capsule. */
@Composable
fun NightPrimaryButton(text: String, modifier: Modifier = Modifier, height: Dp = 56.dp, icon: ImageVector? = null, enabled: Boolean = true, onClick: () -> Unit) {
    Row(
        modifier.fillMaxWidth().height(height).clip(CircleShape).background(if (enabled) Night.accent else Night.accent.copy(alpha = 0.4f))
            .clickable(enabled = enabled, onClick = onClick),
        horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) { Icon(icon, null, tint = Night.onAccent, modifier = Modifier.size(20.dp)); Spacer(Modifier.width(8.dp)) }
        Text(text, style = Night.text(17.sp, FontWeight.Bold, Night.onAccent))
    }
}

/** A secondary button: an outlined capsule. */
@Composable
fun NightOutlineButton(text: String, modifier: Modifier = Modifier, color: Color = Night.text, height: Dp = 44.dp, onClick: () -> Unit) {
    Box(
        modifier.defaultMinSize(minHeight = height).clip(CircleShape).border(1.dp, Night.outline, CircleShape).clickable(onClick = onClick)
            .padding(horizontal = 14.dp),
        contentAlignment = Alignment.Center,
    ) { Text(text, style = Night.text(14.sp, FontWeight.SemiBold, color)) }
}

/** A big number and a line under it. */
@Composable
fun NightStat(value: String, label: String, modifier: Modifier = Modifier, unit: String? = null, size: TextUnit = 26.sp) {
    Column(modifier) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(value, style = Night.num(size).copy(color = Night.text), maxLines = 1)
            if (unit != null) Text(" $unit", style = Night.text(13.sp, FontWeight.SemiBold, Night.secondary), modifier = Modifier.padding(bottom = 3.dp))
        }
        Text(label, style = Night.text(12.sp, color = Night.secondary))
    }
}

/** A progress ring. */
@Composable
fun NightRing(progress: Double, size: Dp = 34.dp, width: Dp = 4.dp, color: Color = Night.tint) {
    Canvas(Modifier.size(size)) {
        val w = width.toPx()
        drawArc(Night.chip, 0f, 360f, false, topLeft = androidx.compose.ui.geometry.Offset(w / 2, w / 2),
            size = androidx.compose.ui.geometry.Size(this.size.width - w, this.size.height - w), style = Stroke(w))
        drawArc(color, -90f, 360f * progress.coerceIn(0.02, 1.0).toFloat(), false, topLeft = androidx.compose.ui.geometry.Offset(w / 2, w / 2),
            size = androidx.compose.ui.geometry.Size(this.size.width - w, this.size.height - w), style = Stroke(w, cap = StrokeCap.Round))
    }
}

/** A row of a menu or of 「我」: icon, title, a line of explanation, and an arrow or something else on the right. */
@Composable
fun NightRow(title: String, sub: String? = null, icon: ImageVector? = null, color: Color = Night.text, onClick: (() -> Unit)? = null,
             trailing: @Composable () -> Unit = { NightChevron() }) {
    Row(
        Modifier.fillMaxWidth().defaultMinSize(minHeight = 56.dp).let { if (onClick != null) it.clickable(onClick = onClick) else it }
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) {
            Icon(icon, null, tint = if (color == Night.text) Night.secondary else color, modifier = Modifier.size(22.dp))
            Spacer(Modifier.width(12.dp))
        }
        Column(Modifier.weight(1f)) {
            Text(title, style = Night.text(16.sp, FontWeight.SemiBold, color))
            if (!sub.isNullOrEmpty()) Text(sub, style = Night.text(13.sp, color = Night.secondary), maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        Spacer(Modifier.width(8.dp))
        trailing()
    }
}

@Composable
fun NightChevron() = Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = Night.faint, modifier = Modifier.size(20.dp))

/** Rows in one card with a thin line between them. */
@Composable
fun NightGroup(rows: List<@Composable () -> Unit>) {
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(Night.surface)) {
        rows.forEachIndexed { i, r ->
            r()
            if (i < rows.size - 1) Box(Modifier.padding(start = 16.dp).fillMaxWidth().height(1.dp).background(Night.line))
        }
    }
}

@Composable
fun NightSectionTitle(text: String) =
    Text(text, style = Night.text(13.sp, FontWeight.SemiBold, Night.secondary), modifier = Modifier.fillMaxWidth().padding(start = 4.dp))

/** A round floating button (back, more, avatar). */
@Composable
fun NightGlassCircle(size: Dp = 48.dp, onClick: () -> Unit, content: @Composable () -> Unit) {
    Box(
        Modifier.size(size).clip(CircleShape).background(Night.surface2.copy(alpha = 0.85f)).border(1.dp, Night.line, CircleShape).clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) { content() }
}

/** A small tag on a picture. */
@Composable
fun NightTag(text: String, fg: Color, bg: Color, weight: FontWeight = FontWeight.SemiBold) =
    Text(text, style = Night.text(12.sp, weight, fg), modifier = Modifier.clip(CircleShape).background(bg).padding(horizontal = 10.dp, vertical = 4.dp))
