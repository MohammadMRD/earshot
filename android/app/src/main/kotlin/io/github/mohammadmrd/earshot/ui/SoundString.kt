package io.github.mohammadmrd.earshot.ui

import androidx.compose.animation.core.withInfiniteAnimationFrameNanos
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The recording waveform. Flat and still when idle. While recording, the voice leaves the key and travels to
 * the edges. While the app works, small waves run inwards; for files and downloads it fills left to right. The rings of
 * the key are drawn here too, so that nothing but this canvas changes with the level.
 */
class StringMotion {
    sealed interface Mode {
        data object Idle : Mode
        data object Live : Mode
        data object Busy : Mode
        data class Progress(val done: Float) : Mode
    }
    var mode: Mode = Mode.Idle
        set(value) { if (field != value) { field = value; wake() } }
    /** Something moves, so frames are needed. */
    internal var awake by mutableStateOf(false)
        private set
    /** Read while drawing: a change draws again, and composes nothing. */
    internal var frame by mutableIntStateOf(0)
        private set
    private var target = 0f
    private val past = FloatArray(SPAN)
    private var head = 0
    private var env = 0f
    private var swing = 0f
    private var busy = 0f
    private var mix = 0f
    private var fill = 0f
    private var shown = 0f
    private var t = 0.0
    private var debt = 0.0
    private var last = 0L
    private var width = 1000f

    fun level(rms: Float) {
        val v = min(1f, sqrt(max(0f, rms)) * 1.7f)
        val changed = (v * 60).toInt() != (target * 60).toInt()
        target = v
        if (changed && !awake) frame++
    }
    /** One soft swing: something just finished. */
    fun pluck() { swing = 0.5f; wake() }
    private fun wake() { frame++; if (!awake) { last = 0; awake = true } }

    /** With animations off nothing runs; every change is drawn as it is. */
    internal fun rest() {
        past.fill(0f); swing = 0f; busy = 0f; awake = false; frame++
    }
    internal fun advance(now: Long) {
        debt = min(0.1, debt + if (last == 0L) STEP else (now - last) / 1e9)
        last = now
        while (debt >= STEP) { tick(); debt -= STEP }
        val seen = min(SPAN, (width / 2 / SPEED / STEP).toInt() + 2)
        val loud = (0 until seen).any { past[(head + it) % SPAN] > 0.004f }
        if (mode == Mode.Idle && !loud && swing < 0.01f && busy < 0.01f && mix < 0.01f && fill < 0.01f) {
            past.fill(0f); env = 0f; swing = 0f; busy = 0f; mix = 0f; fill = 0f; shown = 0f; awake = false
        }
        frame++
    }
    private fun tick() { // Fixed step: the same motion on every display.
        t += STEP
        val live = mode == Mode.Live
        val to = (mode as? Mode.Progress)?.done
        swing *= 0.95f
        head = (head + SPAN - 1) % SPAN
        val goal = max(swing, if (live) target else 0f)
        env += (goal - env) * if (goal > env) (if (swing > 0.02f) 0.1f else 0.2f) else 0.09f
        past[head] = env
        busy += ((if (mode == Mode.Busy) 1f else 0f) - busy) * 0.08f
        mix += ((if (live) 1f else 0f) - mix) * 0.08f
        fill += ((if (to != null) 1f else 0f) - fill) * 0.1f
        if (to != null) shown += (to - shown) * 0.12f else if (fill < 0.02f) shown = 0f
    }

    private val path = Path()
    private var brush: Brush? = null
    private var brushOf: Triple<Float, Int, Palette>? = null
    /** Transparent at the edges; the voice's colour at the key. */
    private fun paint(w: Float, mix: Float, c: Palette): Brush {
        val key = Triple(w, (mix * 32).toInt(), c)
        if (key != brushOf) {
            brushOf = key
            brush = Brush.horizontalGradient(
                0f to c.string.copy(alpha = 0f), 0.1f to c.string.copy(alpha = 0.7f), 0.5f to lerp(c.string, c.primary, mix),
                0.9f to c.string.copy(alpha = 0.7f), 1f to c.string.copy(alpha = 0f), endX = w,
            )
        }
        return brush!!
    }

    internal fun draw(on: DrawScope, c: Palette, still: Boolean, rings: Boolean, clearing: Dp) = with(on) {
        val u = density // Everything below is in dp.
        val w = size.width / u
        val mid = size.height / 2
        val h = size.height / u
        val cx = w / 2
        width = w
        fun at(x: Float, y: Float) = Offset(x * u, mid + y * u)
        val live = mode == Mode.Live
        val progress = (mode as? Mode.Progress)?.done
        if (still) {
            drawLine(paint(size.width, if (live) 1f else 0f, c), at(0f, 0f), at(w, 0f), 1.5f * u, alpha = 0.7f)
            if (live && target > 0.01f) drawLine(c.primary, at(cx * (1 - target), 0f), at(cx * (1 + target), 0f), 6 * u, alpha = 0.9f)
        } else {
            val wavy = env > 0.004f || busy > 0.01f || past.any { it > 0.004f }
            val q = 2 * PI / 170
            val clear = clearing.value
            for (k in 0 until if (wavy) 5 else 1) {
                val side = if (wavy) (k - 2) / 2f else 0f
                path.rewind()
                var x = 0f
                while (x <= w + 4) {
                    val d = abs(x - cx)
                    val free = ((d - clear) / 70).coerceIn(0f, 1f)
                    val ease = free * free * (3 - 2 * free)
                    val a = past[(head + min(SPAN - 1, (d / SPEED / STEP).toInt())) % SPAN] * ease * (1 - 0.3f * d / cx) * h * 0.44f
                    val wave = q * (d - SPEED * t)
                    val y = a * (side * sin(wave) + 0.55 * (1 - abs(side)) * sin(wave * 1.7 + 1)) + busy * ease * 7 * side * sin(q * 1.6 * (d + SPEED * 0.8 * t))
                    val p = at(x, (if (x < cx) -y else y).toFloat())
                    if (x == 0f) path.moveTo(p.x, p.y) else path.lineTo(p.x, p.y)
                    x += if (wavy) 4f else w + 4
                }
                drawPath(path, paint(size.width, mix, c), if (wavy) 0.95f - abs(side) * 0.5f else 0.8f, Stroke((if (side == 0f) 1.75f else 1.25f) * u, join = StrokeJoin.Round))
            }
        }
        val full = if (still) (if (progress != null) 1f else 0f) else fill
        if (full > 0.01f) {
            val from = w * 0.04f
            val tip = from + w * 0.92f * (if (still) progress!! else shown)
            path.rewind()
            path.moveTo(from * u, mid)
            var x = from
            while (x < tip) {
                val near = (tip - x) / 40
                val y = if (still) 0.0 else 6 * exp(-near * near) * sin((x - t * 220) / 9) * min(1f, (tip - x) / 14)
                val p = at(x, y.toFloat())
                path.lineTo(p.x, p.y); x += 3
            }
            path.lineTo(tip * u, mid)
            drawPath(path, c.primary, full, Stroke(3 * u, cap = StrokeCap.Round, join = StrokeJoin.Round))
            drawCircle(c.primary, 4.5f * u, at(tip, 0f), full)
        }
        if (rings) {
            val e = if (still) 0f else env
            val middle = at(cx, 0f)
            drawCircle(c.primary, 44 * (1 + e * 0.62f) * u, middle, if (mode == Mode.Idle && e < 0.01f) 0f else 0.2f)
            drawCircle(c.background, 52 * (1 + e * 0.16f) * u, middle)
            drawCircle(c.string, 52 * (1 + e * 0.16f) * u, middle, 0.25f, Stroke(u))
        }
    }
    private companion object { const val STEP = 1.0 / 60; const val SPEED = 340f; const val SPAN = 240 }
}

/** [clearing]: half the width of what sits on the string. */
@Composable
fun SoundString(motion: StringMotion, rings: Boolean, modifier: Modifier = Modifier, clearing: Dp = if (rings) 46.dp else 100.dp) {
    val c = LocalPalette.current
    val still = LocalStill.current
    LaunchedEffect(motion, motion.awake, still) {
        if (still) motion.rest() else while (motion.awake) withInfiniteAnimationFrameNanos(motion::advance)
    }
    Canvas(modifier) { motion.frame; motion.draw(this, c, still, rings, clearing) }
}

/** The string curled into an ear around the key, as on the app icon. */
@Composable
fun Mark(modifier: Modifier = Modifier) {
    val c = LocalPalette.current
    Canvas(modifier) {
        val k = size.width / 24
        val ear = Path().apply {
            moveTo(1.92f * k, 11.34f * k)
            cubicTo(6.66f * k, 11.34f * k, 3.85f * k, 1.71f * k, 13.18f * k, 1.71f * k)
            cubicTo(18.47f * k, 1.71f * k, 22.08f * k, 5.43f * k, 22.08f * k, 10.28f * k)
            cubicTo(22.08f * k, 14.54f * k, 18.76f * k, 15.42f * k, 17.09f * k, 19.28f * k)
            cubicTo(15.04f * k, 23.91f * k, 8.37f * k, 22.93f * k, 7.57f * k, 18.12f * k)
        }
        drawPath(ear, c.string, style = Stroke(3.43f * k, cap = StrokeCap.Round))
        drawCircle(c.primary, 4.3f * k, Offset(13.18f * k, 10.5f * k))
    }
}
