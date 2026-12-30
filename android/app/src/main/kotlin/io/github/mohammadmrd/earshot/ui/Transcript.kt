package io.github.mohammadmrd.earshot.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import io.github.mohammadmrd.earshot.core.Word
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

/** A paragraph. [from]: the place of its first word in the transcript. */
@Immutable
data class Block(val from: Int, val words: List<Word>, val rtl: Boolean)

private const val LONG = 80
private const val ENDS = ".!?؟。।"

/** The engine marks pauses. Where it does not, a long text is parted after a sentence, so that it stays readable and cheap to draw. */
fun blocks(words: List<Word>, lang: String?, start: Int = 0): List<Block> {
    val out = ArrayList<Block>()
    var from = start
    fun cut(end: Int) {
        if (end > from) out += Block(from, words.subList(from, end).toList(), rightToLeft(words.subList(from, end), lang))
    }
    for (i in start until words.size) {
        val w = words[i]
        if (w.isBreak) { cut(i); from = i + 1 }
        else if (i + 1 - from >= LONG && (w.text.last() in ENDS || i + 1 - from >= 5 * LONG)) { cut(i + 1); from = i + 1 }
    }
    cut(words.size)
    return out
}
/** The paragraphs of a text that grows. Only the last one can change, so only that is read again. */
internal class Blocks {
    private var of = Words()
    private var lang: String? = null
    private var now = emptyList<Block>()
    fun of(words: Words, lang: String?): List<Block> {
        val last = now.lastOrNull()
        now = if (last != null && lang == this.lang && words.continues(of)) now.dropLast(1) + blocks(words, lang, last.from) else blocks(words, lang)
        of = words; this.lang = lang
        return now
    }
}
/** By what most words are written in: speech may change its language, and a Persian sentence may begin with an English name. */
private fun rightToLeft(words: List<Word>, lang: String?): Boolean {
    val letters = words.filter { w -> w.text.any(Char::isLetter) }
    return if (letters.isEmpty()) isRTL(lang) else letters.count { hasArabic(it.text) } * 2 >= letters.size
}

/** How much lies below the screen; without a limit when the last paragraph is not on it. */
private fun LazyListState.rest(): Float {
    val now = layoutInfo
    val end = now.visibleItemsInfo.lastOrNull() ?: return 0f
    return if (!canScrollForward) 0f else if (end.index < now.totalItemsCount - 1) 1e6f else (end.offset + end.size + now.afterContentPadding - now.viewportEndOffset).toFloat()
}

/** Words that arrived together and take ink together. */
private class Batch(val from: Int, val to: Int) { val age = Animatable(0f) }

@Composable
fun TranscriptText(app: AppModel, s: Session, live: Boolean, modifier: Modifier = Modifier) {
    val still = LocalStill.current
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val list = rememberSaveable(s.id, saver = LazyListState.Saver) { LazyListState() }
    val paragraphs = remember(s.id) { Blocks() }
    val blocks = remember(s.words, s.lang) { paragraphs.of(s.words, s.lang) }
    val batches = remember(s.id) { mutableStateListOf<Batch>() }
    val seen = remember(s.id) { intArrayOf(s.words.size) }
    SideEffect {
        val n = s.words.size
        // A whole file at once just appears.
        if (live && !still && n > seen[0] && n - seen[0] <= 200) Batch(seen[0], n).let { b ->
            batches += b
            scope.launch { try { b.age.animateTo(1f, tween(700, easing = LinearEasing)) } finally { batches -= b } }
        }
        seen[0] = n
    }
    val playable = !live && s.audio != null
    val words by rememberUpdatedState(s.words)
    val lit = remember(s.id) { derivedStateOf {
        val t = app.player.time
        if (t < 0) -1 else words.binarySearchBy(t) { it.start }.let { if (it >= 0) it else -it - 2 }.let { i -> if (i > 0 && words.getOrNull(i)?.isBreak == true) i - 1 else i }
    } }

    // Follow the voice, unless the reader has scrolled back.
    var follow by remember(s.id) { mutableStateOf(live) }
    if (live) LaunchedEffect(list, still) {
        launch { list.interactionSource.interactions.collect { if (it is DragInteraction.Start) follow = false } }
        launch { snapshotFlow { list.canScrollForward }.collect { if (!it) follow = true } }
        snapshotFlow { if (follow) list.rest() else 0f }.collect {
            if (it > 1f) if (still || it > 2000) list.scrollBy(it) else list.animateScrollBy(it, Springs.sink())
        }
    }
    // Without a paragraph on the screen, the word being played cannot bring itself into view.
    if (playable) LaunchedEffect(list) {
        snapshotFlow { lit.value }.collectLatest { w ->
            if (w < 0) return@collectLatest
            val i = blocks.indexOfLast { it.from <= w }
            if (i >= 0 && list.layoutInfo.visibleItemsInfo.none { it.index == i }) list.animateScrollToItem(i)
        }
    }

    BoxWithConstraints(modifier.fillMaxSize()) {
        val side = ((maxWidth - 696.dp) / 2).coerceAtLeast(24.dp)
        val size = if (maxWidth >= 600.dp) 22 else 19
        SelectionContainer {
            LazyColumn(Modifier.fillMaxSize(), list, PaddingValues(side, 10.dp, side, 48.dp)) {
                itemsIndexed(blocks, key = { _, b -> b.from }) { i, b ->
                    Paragraph(app, b, size, batches, live && i == blocks.lastIndex, lit::value, if (playable) ({ w -> haptics.performHapticFeedback(HapticFeedbackType.SegmentTick); app.player.play(words[w].start) }) else null)
                }
                if (live && blocks.isEmpty()) item(key = 0) { Paragraph(app, Block(0, emptyList(), isRTL(s.lang)), size, batches, true, { -1 }, null) }
            }
        }
    }
}

@Composable
private fun Paragraph(app: AppModel, b: Block, size: Int, batches: List<Batch>, open: Boolean, lit: () -> Int, onWord: ((Int) -> Unit)?) {
    val c = LocalPalette.current
    val still = LocalStill.current
    val guess = if (open) app.guess else Guess()
    val rtl = if (b.words.isEmpty() && guess != Guess()) rightToLeft(guess.open + guess.tail, app.session?.lang) else b.rtl
    /** Where each committed word starts and ends in the text. */
    val spans = remember(b) { IntArray(b.words.size * 2) }
    val text = remember(b, guess, rtl, c) {
        buildAnnotatedString {
            var prev: Word? = null
            fun put(w: Word) { append(gap(prev, w)); prev = w }
            b.words.forEachIndexed { i, w -> put(w); spans[2 * i] = length; word(w.text, rtl); spans[2 * i + 1] = length }
            withStyle(SpanStyle(c.muted)) { for (w in guess.open) { put(w); word(w.text, rtl) } }
            withStyle(SpanStyle(c.muted)) { for (w in guess.tail) { put(w); word(w.text, rtl) } }
        }
    }
    val loose = if (guess.tail.isEmpty()) text.length else text.length - plain(guess.tail).length
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val view = remember { BringIntoViewRequester() }
    val mark = remember { Animatable(0f) }
    var marked by remember { mutableIntStateOf(-1) }
    if (onWord != null) LaunchedEffect(b, still) {
        snapshotFlow { lit() - b.from }.collectLatest { i ->
            if (i in b.words.indices) {
                marked = i
                layout?.let { l -> launch { view.bringIntoView(box(l, spans, i).inflate(80f)) } }
                if (still) mark.snapTo(1f) else mark.animateTo(1f, tween(120))
            } else if (still) mark.snapTo(0f) else mark.animateTo(0f, tween(200))
        }
    }
    val blink = if (open && !still) rememberInfiniteTransition("caret").animateFloat(1f, 0.15f, infiniteRepeatable(tween(800), RepeatMode.Reverse), "blink") else null
    fun fresh() = if (b.words.isEmpty()) emptyList() else batches.filter { it.to > b.from && it.from < b.from + b.words.size }

    BasicText(
        text,
        Modifier.fillMaxWidth().padding(bottom = 16.dp).bringIntoViewRequester(view)
            .then(if (onWord == null) Modifier else Modifier
                .pointerInput(b, onWord) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val up = waitForUpOrCancellation() ?: return@awaitEachGesture
                        val l = layout ?: return@awaitEachGesture
                        // Longer is a selection.
                        if (up.uptimeMillis - down.uptimeMillis < viewConfiguration.longPressTimeoutMillis) {
                            val i = b.words.indices.firstOrNull { l.getOffsetForPosition(up.position) in spans[2 * it]..spans[2 * it + 1] && box(l, spans, it).inflate(8f).contains(up.position) }
                            if (i != null) onWord(b.from + i)
                        }
                    }
                }
                .semantics { onClick("Play from this paragraph") { onWord(b.from); true } })
            .drawBehind {
                val l = layout?.takeIf { it.layoutInput.text == text } ?: return@drawBehind
                if (mark.value > 0f && marked in b.words.indices) {
                    val r = box(l, spans, marked)
                    drawRoundRect(c.lit, Offset(r.left - 4.dp.toPx(), r.top), Size(r.width + 8.dp.toPx(), r.height), CornerRadius(7.dp.toPx()), alpha = mark.value)
                }
                val fresh = fresh()
                if (fresh.isNotEmpty()) settle(l, b, spans, fresh, c, if (app.session?.kind == Kind.File) c.muted else c.primary)
                if (loose < text.length) underline(l, loose, text.length, c.muted)
                if (open) {
                    val at = l.getCursorRect(text.length)
                    val h = size.sp.toPx() * 1.25f
                    drawRoundRect(c.primary, Offset(at.left + (if (rtl) -5 else 3).dp.toPx(), at.center.y - h / 2), Size(2.dp.toPx(), h), CornerRadius(1.dp.toPx()), alpha = blink?.value ?: 1f)
                }
            },
        style = remember(size, rtl) {
            type(size, 400, if (rtl) 2.0 else 1.6).copy(letterSpacing = 0.em, textDirection = if (rtl) TextDirection.Rtl else TextDirection.Ltr, lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None))
        },
        onTextLayout = { layout = it },
        // While words settle, all the ink is drawn above.
        color = { if (layout?.layoutInput?.text == text && fresh().isNotEmpty()) Color.Transparent else c.ink },
    )
}

private fun AnnotatedString.Builder.word(s: String, rtl: Boolean) {
    // Digits and signs of a Persian sentence, too.
    if (hasArabic(s) || rtl && s.none { it in 'A'..'Z' || it in 'a'..'z' }) withStyle(SpanStyle(fontFamily = Vazirmatn, fontSize = 1.08.em, fontWeight = FontWeight(430))) { append(s) } else append(s)
}

private fun box(l: TextLayoutResult, spans: IntArray, word: Int): Rect {
    val from = spans[2 * word]
    val to = spans[2 * word + 1]
    if (to <= from || to > l.layoutInput.text.length) return Rect.Zero
    val line = l.getLineForOffset(from)
    var left = Float.MAX_VALUE
    var right = -Float.MAX_VALUE
    for (i in from until to) if (l.getLineForOffset(i) == line) l.getBoundingBox(i).let { left = minOf(left, it.left); right = maxOf(right, it.right) }
    val mid = (l.getLineTop(line) + l.getLineBottom(line)) / 2
    val half = l.layoutInput.style.fontSize.value * l.layoutInput.density.density * l.layoutInput.density.fontScale * 0.78f
    return Rect(left, mid - half, right, mid + half)
}

/** New words take ink: they rise a little, and go from the colour of the voice to that of the text. */
private fun DrawScope.settle(l: TextLayoutResult, b: Block, spans: IntArray, fresh: List<Batch>, c: Palette, voice: Color) {
    fun char(word: Int, end: Boolean) = (word - b.from).coerceIn(0, b.words.size).let { i -> if (end) (if (i == 0) 0 else spans[2 * i - 1]) else if (i == b.words.size) spans[2 * i - 1] else spans[2 * i] }
    var at = 0
    for (f in fresh.sortedBy { it.from }) {
        val from = char(f.from, false)
        val to = char(f.to, true)
        if (from > at) clipPath(l.getPathForRange(at, from)) { drawText(l, c.ink) }
        if (to > from) {
            val k = ((f.age.value - 0.2f) / 0.8f).coerceIn(0f, 1f)
            val ease = 1 - (1 - k) * (1 - k) * (1 - k)
            val rise = 1 - (f.age.value * 2.4f).coerceAtMost(1f)
            translate(top = rise * rise * 7.dp.toPx()) { clipPath(l.getPathForRange(from, to)) { drawText(l, lerp(voice, c.ink, ease), alpha = 1 - rise * 0.8f) } }
        }
        at = maxOf(at, to)
    }
    val end = spans.lastOrNull() ?: 0
    if (end > at) clipPath(l.getPathForRange(at, end)) { drawText(l, c.ink) }
}

private fun DrawScope.underline(l: TextLayoutResult, from: Int, to: Int, color: Color) {
    val dots = PathEffect.dashPathEffect(floatArrayOf(1.5.dp.toPx(), 2.5.dp.toPx()))
    for (line in l.getLineForOffset(from)..l.getLineForOffset(to - 1)) {
        val y = (l.getLineTop(line) + l.getLineBottom(line)) / 2 + l.layoutInput.style.fontSize.toPx() * 0.72f
        // Words of both directions can lie in several pieces of the line.
        clipPath(l.getPathForRange(maxOf(from, l.getLineStart(line)), minOf(to, l.getLineEnd(line, true)))) { drawLine(color, Offset(0f, y), Offset(size.width, y), 1.5.dp.toPx(), pathEffect = dots) }
    }
}
