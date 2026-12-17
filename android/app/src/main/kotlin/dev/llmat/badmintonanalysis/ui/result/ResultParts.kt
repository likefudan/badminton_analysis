package dev.llmat.badmintonanalysis.ui.result

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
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
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.ui.Night
import dev.llmat.badmintonanalysis.ui.nightCard
import dev.llmat.badmintonanalysis.ui.tr

// Small pieces the result pages share (ResultParts.swift and the pushed pages' navigation bar).

/** The bar of a pushed page: back on the left, the title in the middle, an action (保存 / 完成) on the right. */
@Composable
fun ResultTopBar(title: String, onBack: () -> Unit, action: String? = null, actionEnabled: Boolean = true, onAction: () -> Unit = {}) {
    Row(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.size(48.dp).clip(CircleShape).clickable(onClick = onBack).semantics { contentDescription = tr("返回") },
            contentAlignment = Alignment.Center,
        ) { Icon(Icons.AutoMirrored.Filled.ArrowBack, null, tint = Night.text) }
        Text(title, style = Night.text(17.sp, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center, modifier = Modifier.weight(1f))
        Box(Modifier.width(72.dp), contentAlignment = Alignment.CenterEnd) {
            if (action != null) {
                Text(action, style = Night.text(16.sp, FontWeight.Bold, if (actionEnabled) Night.tint else Night.faint),
                    modifier = Modifier.clip(CircleShape).clickable(enabled = actionEnabled, onClick = onAction).padding(horizontal = 12.dp, vertical = 10.dp))
            }
        }
    }
}

/** Shown in a tab while there is nothing to show (WaitingNote). */
@Composable
fun WaitingNote() {
    Text(tr("这段录像没有这一项结果。"), style = Night.text(15.sp, color = Night.secondary), modifier = Modifier.nightCard())
}

/** A wide button on a dark card (the label page's 「跳过」, the edit page's 「还原」). */
@Composable
fun ResultPlainButton(title: String, modifier: Modifier = Modifier, color: Color = Night.text, weight: FontWeight = FontWeight.SemiBold,
                      size: Int = 15, minHeight: Int = 52, radius: Int = 16, onClick: () -> Unit) {
    Box(
        modifier.fillMaxWidth().defaultMinSize(minHeight = minHeight.dp).clip(RoundedCornerShape(radius.dp)).background(Night.surface)
            .clickable(onClick = onClick).padding(horizontal = 8.dp),
        contentAlignment = Alignment.Center,
    ) { Text(title, style = Night.text(size.sp, weight, color), textAlign = TextAlign.Center) }
}

@Composable
internal fun HSpace(w: Int) = Spacer(Modifier.width(w.dp))
