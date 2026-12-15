package dev.llmat.badmintonanalysis.ui.result

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.llmat.badmintonanalysis.ui.Night

/** Headings, lists, quotes, bold and inline code (the iPhone's MarkdownView, like the website's renderMarkdown). */
@Composable
internal fun ReviewMarkdown(text: String, color: Color = Night.text) {
    val body = Night.text(16.sp, color = color)
    val secondary = Night.secondary
    SelectionContainer {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (b in reviewBlocks(text)) {
                when (b) {
                    is ReviewBlock.Heading -> Text(reviewInline(b.text), style = Night.text(if (b.level <= 2) 17.sp else 15.sp, FontWeight.SemiBold, color),
                        modifier = Modifier.padding(top = 4.dp))
                    is ReviewBlock.Item -> Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(b.marker, style = body.copy(color = secondary))
                        Text(reviewInline(b.text), style = body)
                    }
                    is ReviewBlock.Quote -> Row(Modifier.height(IntrinsicSize.Min)) {
                        Box(Modifier.width(3.dp).fillMaxHeight().background(secondary.copy(alpha = 0.4f)))
                        Text(reviewInline(b.text), style = body.copy(color = secondary), modifier = Modifier.padding(start = 10.dp))
                    }
                    is ReviewBlock.Paragraph -> Text(reviewInline(b.text), style = body)
                }
            }
        }
    }
}

internal sealed interface ReviewBlock {
    data class Heading(val text: String, val level: Int) : ReviewBlock
    data class Item(val marker: String, val text: String) : ReviewBlock
    data class Quote(val text: String) : ReviewBlock
    data class Paragraph(val text: String) : ReviewBlock
}

internal fun reviewBlocks(text: String): List<ReviewBlock> {
    val out = mutableListOf<ReviewBlock>()
    var para: String? = null
    fun flush() { para?.let { out.add(ReviewBlock.Paragraph(it)) }; para = null }
    val heading = Regex("""^(#{1,4})\s+(.*)$""")
    val item = Regex("""^(?:[-*]|(\d+)[.、)])\s+(.*)$""")
    val quote = Regex("""^>\s?(.*)$""")
    for (raw in text.split("\n")) {
        val line = raw.trim()
        if (line.isEmpty()) { flush(); continue }
        val h = heading.find(line); val i = item.find(line); val q = quote.find(line)
        val last = out.lastOrNull()
        when {
            h != null -> { flush(); out.add(ReviewBlock.Heading(h.groupValues[2], h.groupValues[1].length)) }
            i != null -> { flush(); out.add(ReviewBlock.Item(i.groupValues[1].takeIf { it.isNotEmpty() }?.let { "$it." } ?: "•", i.groupValues[2])) }
            q != null -> { flush(); out.add(ReviewBlock.Quote(q.groupValues[1])) }
            raw.firstOrNull()?.isWhitespace() == true && last is ReviewBlock.Item && para == null ->
                out[out.size - 1] = ReviewBlock.Item(last.marker, last.text + " " + line)   // continuation of a list item
            else -> para = para?.let { it + "\n" + line } ?: line
        }
    }
    flush()
    return out
}

/** **bold**, *italic* / _italic_ and `code` inside a line. */
internal fun reviewInline(s: String): AnnotatedString = buildAnnotatedString {
    val re = Regex("""\*\*(.+?)\*\*|`([^`]+)`|(?<![*\w])\*(?!\s)(.+?)(?<!\s)\*(?!\*)|(?<!\w)_(?!\s)(.+?)(?<!\s)_(?!\w)""")
    var at = 0
    for (m in re.findAll(s)) {
        append(s.substring(at, m.range.first))
        val g = m.groupValues
        when {
            g[1].isNotEmpty() -> withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(g[1]) }
            g[2].isNotEmpty() -> withStyle(SpanStyle(fontFamily = FontFamily.Monospace)) { append(g[2]) }
            g[3].isNotEmpty() -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(g[3]) }
            else -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(g[4]) }
        }
        at = m.range.last + 1
    }
    append(s.substring(at))
}
