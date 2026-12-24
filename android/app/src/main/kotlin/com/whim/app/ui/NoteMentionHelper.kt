package com.whim.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AlternateEmail
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.whim.app.core.WhimNote
import com.whim.app.ui.theme.WhimTheme
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private val mentionBoundaryChars = setOf(
    ' ', '\t', '\n', '\r', '(', '[', '{', '"', '\'',
    '（', '【', '「', '『', '，', '。', '、', '；', '：', '！', '？',
    ',', '.', ';', ':', '!', '?', '-'
)

private val mentionImageRegex = Regex("!\\[[^\\]]*\\]\\([^)]*\\)")
private val mentionWhimLinkRegex = Regex("\\[([^\\]]+)\\]\\(whim://[^)]*\\)")
private val mentionInlineTagRegex = Regex("(^|\\s)#[^\\s#]+")
private val mentionWhitespaceRegex = Regex("\\s+")

/**
 * Generates a concise default display label for a referenced note, matching macOS WhimStoreVM.noteLabel.
 */
fun formatNoteMentionLabel(note: WhimNote): String {
    var text = note.content
    text = mentionImageRegex.replace(text, "")
    text = mentionWhimLinkRegex.replace(text, "$1")
    text = mentionInlineTagRegex.replace(text, " ")
    text = mentionWhitespaceRegex.replace(text, " ")
        .replace("[", "")
        .replace("]", "")
        .trim()
    return when {
        text.isEmpty() -> {
            val fmt = SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.getDefault())
            "Whim ${fmt.format(Date(note.createdAt))}"
        }
        text.length > 28 -> text.take(28) + "…"
        else -> text
    }
}

/**
 * Extracts the active `@<query>` immediately before the cursor, ignoring email addresses like `a@b.com`.
 */
fun extractActiveMentionQuery(value: TextFieldValue): String? {
    if (!value.selection.collapsed) return null
    val cursor = value.selection.end.coerceIn(0, value.text.length)
    val lineStart = value.text.lastIndexOf('\n', startIndex = (cursor - 1).coerceAtLeast(0))
        .let { if (it < 0) 0 else it + 1 }
    val beforeCaret = value.text.substring(lineStart, cursor)
    val atIdx = beforeCaret.lastIndexOf('@')
    if (atIdx < 0) return null
    val tail = beforeCaret.substring(atIdx + 1)
    if (tail.any { it.isWhitespace() }) return null
    if (atIdx > 0 && beforeCaret[atIdx - 1] !in mentionBoundaryChars) return null
    return tail
}

/**
 * Inserts `@` (with a leading space if needed) at the current caret position.
 */
fun insertMentionTrigger(value: TextFieldValue): TextFieldValue {
    val start = value.selection.min.coerceIn(0, value.text.length)
    val end = value.selection.max.coerceIn(start, value.text.length)
    val needsSpace = start > 0 && value.text[start - 1] !in mentionBoundaryChars
    val snippet = if (needsSpace) " @" else "@"
    val updated = value.text.substring(0, start) + snippet + value.text.substring(end)
    return TextFieldValue(text = updated, selection = TextRange(start + snippet.length))
}

/**
 * Replaces the active `@<query>` with `[label](whim://note/<id>)` and selects `label`
 * so the user can immediately type to customize the display text.
 */
fun replaceActiveMentionWithLink(value: TextFieldValue, note: WhimNote): TextFieldValue {
    val cursor = value.selection.end.coerceIn(0, value.text.length)
    val lineStart = value.text.lastIndexOf('\n', startIndex = (cursor - 1).coerceAtLeast(0))
        .let { if (it < 0) 0 else it + 1 }
    val beforeCaret = value.text.substring(lineStart, cursor)
    val atIdxInLine = beforeCaret.lastIndexOf('@')

    val label = formatNoteMentionLabel(note).ifBlank { "笔记链接" }
    val replacement = "[$label](whim://note/${note.id})"

    return if (atIdxInLine >= 0) {
        val replaceStart = lineStart + atIdxInLine
        val updated = value.text.substring(0, replaceStart) + replacement + value.text.substring(cursor)
        TextFieldValue(
            text = updated,
            selection = TextRange(replaceStart + 1, replaceStart + 1 + label.length)
        )
    } else {
        val start = value.selection.min.coerceIn(0, value.text.length)
        val end = value.selection.max.coerceIn(start, value.text.length)
        val updated = value.text.substring(0, start) + replacement + value.text.substring(end)
        TextFieldValue(
            text = updated,
            selection = TextRange(start + 1, start + 1 + label.length)
        )
    }
}

/**
 * Compact note-mention suggestion panel rendered directly above the editor/input bar.
 */
@Composable
fun NoteMentionSuggestionPanel(
    query: String,
    suggestions: List<WhimNote>,
    onSelect: (WhimNote) -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = WhimTheme.colors
    val dateFmt = SimpleDateFormat("MM-dd HH:mm", Locale.getDefault())

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(c.canvas)
            .border(0.9.dp, c.accent.copy(alpha = 0.45f), RoundedCornerShape(10.dp))
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                Icon(
                    Icons.Rounded.AlternateEmail,
                    contentDescription = null,
                    tint = c.accent,
                    modifier = Modifier.size(13.dp)
                )
                Text(
                    text = if (query.isEmpty()) "引用最近笔记（插入后可直接改名）" else "搜索笔记：$query",
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = c.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Icon(
                Icons.Rounded.Close,
                contentDescription = "关闭引用搜索",
                tint = c.textMuted,
                modifier = Modifier
                    .size(16.dp)
                    .clickable(onClick = onDismiss)
            )
        }

        if (suggestions.isEmpty()) {
            Text(
                text = "未找到匹配的笔记",
                fontSize = 12.sp,
                color = c.textMuted,
                modifier = Modifier.padding(horizontal = 6.dp, vertical = 6.dp)
            )
        } else {
            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 180.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                items(suggestions, key = { it.id }) { note ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(7.dp))
                            .clickable { onSelect(note) }
                            .padding(horizontal = 8.dp, vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(7.dp)
                    ) {
                        Icon(
                            Icons.Rounded.Link,
                            contentDescription = null,
                            tint = c.accent,
                            modifier = Modifier.size(13.dp)
                        )
                        Text(
                            text = formatNoteMentionLabel(note),
                            fontSize = 13.sp,
                            color = c.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        Text(
                            text = dateFmt.format(Date(note.createdAt)),
                            fontSize = 11.sp,
                            color = c.textMuted
                        )
                    }
                }
            }
        }
    }
}
