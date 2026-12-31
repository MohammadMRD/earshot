package io.github.mohammadmrd.earshot.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp

/** What the record key shows: a circle to record, a square to stop or cancel, a drop while finishing, a check when done. */
enum class Face { Record, Starting, Stop, Finishing, Done }

/** The capsule that offers a download before there is anything to record with. */
data class Capsule(val text: String, val quiet: Boolean)

/** A press belongs to the action it started on: if a file ends while Cancel is held, letting go must not record. */
internal class Press(private val now: State<Any>) {
    private var began: Any? = null
    val valid get() = began.let { it == null || it == now.value }
    val watch = Modifier.pointerInput(Unit) {
        awaitEachGesture {
            awaitFirstDown(false, PointerEventPass.Initial)
            began = now.value
            do { val e = awaitPointerEvent(PointerEventPass.Final) } while (e.changes.any { it.pressed })
            began = null
        }
    }
}
@Composable
internal fun press(action: Any): Press { val now = rememberUpdatedState(action); return remember { Press(now) } }

/** One shape for the whole life of the app: the Download capsule becomes the record key when the language is ready. */
@Composable
fun RecordKey(face: Face, label: String, modifier: Modifier = Modifier, capsule: Capsule? = null, action: Any = face, onClick: () -> Unit) {
    val c = LocalPalette.current
    val still = LocalStill.current
    val calm = capsule?.quiet ?: (face == Face.Finishing || face == Face.Done || face == Face.Starting)
    val wide = LocalDensity.current.fontScale.coerceIn(1f, 1.6f)
    val width by animateDpAsState(if (capsule == null) 84.dp else (if (capsule.quiet) 130.dp else if (capsule.text.length < 12) 150.dp else 220.dp) * wide, Springs.key(), label = "width")
    val height by animateDpAsState(if (capsule == null) 84.dp else 62.dp * wide.coerceAtMost(1.35f), Springs.key(), label = "height")
    val fill by animateColorAsState(if (capsule?.quiet == true) c.secondary else if (calm) c.string else c.primary, tween(300), label = "fill")
    val glow by animateFloatAsState(if (calm) 0f else 0.45f, label = "glow")
    val source = remember { MutableInteractionSource() }
    val down by source.collectIsPressedAsState()
    val focused by source.collectIsFocusedAsState() // Only with a keyboard.
    val scale by animateFloatAsState(if (down && !still) 0.92f else 1f, Springs.key(), label = "scale")
    val press = press(action)
    val shape = RoundedCornerShape(50)
    Box(
        modifier
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .size(width, height)
            .dropShadow(shape, Shadow(radius = 18.dp, color = c.primary, offset = DpOffset(0.dp, 8.dp), alpha = glow))
            .background(fill, shape)
            .then(if (focused) Modifier.border(3.dp, c.ink, shape) else Modifier)
            .then(press.watch)
            .clickable(source, null, enabled = face != Face.Finishing, role = Role.Button) { if (press.valid) onClick() }
            .semantics { contentDescription = label },
        Alignment.Center,
    ) {
        if (capsule != null) Swap(capsule.text, type(17, 600, digits = true).copy(color = if (capsule.quiet) c.ink else c.onPrimary))
        else Lamp(face)
    }
}

@Composable
private fun Lamp(face: Face) {
    val c = LocalPalette.current
    val drop = face == Face.Finishing
    val side by animateDpAsState(when (face) { Face.Done -> 0.dp; Face.Finishing -> 12.dp; Face.Record -> 30.dp; else -> 26.dp }, Springs.key(), label = "lamp")
    val corner by animateDpAsState(if (face == Face.Starting || face == Face.Stop) 7.dp else 15.dp, Springs.key(), label = "corner")
    val color by animateColorAsState(if (drop) c.background else c.onPrimary, label = "lampColor")
    val check by animateFloatAsState(if (face == Face.Done) 1f else 0f, if (face == Face.Done) tween(350, 120) else tween(120), label = "check")
    Box(Modifier.size(36.dp).drawBehind {
        val s = side.coerceAtLeast(0.dp).toPx()
        drawRoundRect(color, Offset((size.width - s) / 2, (size.height - s) / 2), Size(s, s), CornerRadius(corner.toPx().coerceIn(0f, s / 2)))
        if (check > 0f) {
            val k = size.width / 32
            val whole = PathMeasure().apply { setPath(Path().apply { moveTo(7 * k, 17 * k); lineTo(13 * k, 23 * k); lineTo(25 * k, 10 * k) }, false) }
            val part = Path().also { whole.getSegment(0f, whole.length * check, it) }
            drawPath(part, c.background, style = Stroke(3.8.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    })
}

/** A short label that changes: the new one rises, the old one fades. */
@Composable
fun Swap(text: String, style: androidx.compose.ui.text.TextStyle) = AnimatedContent(
    text, Modifier.clearAndSetSemantics {}, { fadeIn(tween(180, 40)) + slideInVertically(Springs.key()) { it / 3 } togetherWith fadeOut(tween(100)) }, Alignment.Center, "swap",
) { Text(it, style = style, maxLines = 1) }
