package io.github.mohammadmrd.earshot.ui

import android.animation.ValueAnimator
import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.spring
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LifecycleResumeEffect
import io.github.mohammadmrd.earshot.App
import io.github.mohammadmrd.earshot.R
import kotlin.math.PI

/** Sea mist and vermilion by day, deep water and ember by night. The same values as the Mac and web apps. */
@Immutable
class Palette(
    val dark: Boolean, val background: Color, val ink: Color, val card: Color, val primary: Color, val onPrimary: Color,
    val secondary: Color, val muted: Color, val accent: Color, val danger: Color, val border: Color, val string: Color, val lit: Color,
)
private val Day = Palette(
    false, Color(0xffeff4f2), Color(0xff0c2623), Color(0xffffffff), Color(0xffcf3a14), Color(0xffffffff),
    Color(0xffdfe9e6), Color(0xff4a6561), Color(0xffdfe9e6), Color(0xffb32c0c), Color(0xffcddad6), Color(0xff0d5a53), Color(0xffffd98f),
)
private val Night = Palette(
    true, Color(0xff071614), Color(0xffe4f0ed), Color(0xff0e2320), Color(0xffff7a56), Color(0xff2a0b02),
    Color(0xff12302b), Color(0xff93b3ad), Color(0xff173b35), Color(0xffff9a7d), Color(0xff1c3b36), Color(0xff7fd6c7), Color(0xff7a4a00),
)
val LocalPalette = staticCompositionLocalOf { Day }
/** The user has turned animations off in the system settings. */
val LocalStill = staticCompositionLocalOf { false }

/** The springs of the Mac app, by response time in seconds and damping. */
object Springs {
    private fun <T> of(response: Double, damping: Float): SpringSpec<T> = spring(damping, (2 * PI / response).let { it * it }.toFloat())
    fun <T> key() = of<T>(0.31, 0.73f)
    fun <T> sink() = of<T>(0.48, 0.92f)
    fun <T> row() = of<T>(0.33, 0.88f)
}

@OptIn(ExperimentalTextApi::class)
private fun family(file: Int) = FontFamily(listOf(400, 430, 500, 600, 700).map { Font(file, FontWeight(it), variationSettings = FontVariation.Settings(FontVariation.weight(it))) })
val Onest = family(R.font.onest)
val Vazirmatn = family(R.font.vazirmatn)

fun type(size: Number, weight: Int = 400, line: Double = 1.4, digits: Boolean = false) = TextStyle(
    fontFamily = Onest, fontSize = size.toFloat().sp, fontWeight = FontWeight(weight), lineHeight = line.em,
    letterSpacing = if (size.toFloat() >= 20) (-0.02).em else 0.em, fontFeatureSettings = if (digits) "tnum" else null,
)

fun isArabic(c: Char) = c in '\u0600'..'\u06ff' || c in '\u0750'..'\u077f' || c in '\ufb50'..'\ufefc'
fun hasArabic(s: String) = s.any(::isArabic)
/** Onest has no Arabic script: those words are set in Vazirmatn. */
fun mixed(s: String): AnnotatedString = if (!hasArabic(s)) AnnotatedString(s) else buildAnnotatedString {
    s.split(' ').forEachIndexed { i, word ->
        if (i > 0) append(' ')
        if (hasArabic(word)) withStyle(SpanStyle(fontFamily = Vazirmatn)) { append(word) } else append(word)
    }
}

@Composable
fun EarshotTheme(content: @Composable () -> Unit) {
    val context = LocalContext.current
    val dark = when ((context.applicationContext as App).model.theme) { "light" -> false; "dark" -> true; else -> isSystemInDarkTheme() }
    val c = if (dark) Night else Day
    // The clock and battery have to be readable on the colours chosen here, not on the system's.
    (context as? ComponentActivity)?.let { window ->
        LaunchedEffect(dark) { SystemBarStyle.auto(Color.Transparent.toArgb(), Color.Transparent.toArgb()) { dark }.let { window.enableEdgeToEdge(it, it) } }
    }
    var still by remember { mutableStateOf(!ValueAnimator.areAnimatorsEnabled()) }
    LifecycleResumeEffect(Unit) { still = !ValueAnimator.areAnimatorsEnabled(); onPauseOrDispose {} }
    val scheme = (if (dark) darkColorScheme() else lightColorScheme()).copy(
        primary = c.primary, onPrimary = c.onPrimary, secondary = c.string, onSecondary = c.background, tertiary = c.string, onTertiary = c.background,
        secondaryContainer = c.secondary, onSecondaryContainer = c.ink, primaryContainer = c.secondary, onPrimaryContainer = c.ink,
        background = c.background, onBackground = c.ink, surface = c.background, onSurface = c.ink, surfaceVariant = c.secondary, onSurfaceVariant = c.muted,
        surfaceTint = Color.Transparent, surfaceContainerLowest = c.card, surfaceContainerLow = c.card, surfaceContainer = c.card,
        surfaceContainerHigh = c.card, surfaceContainerHighest = c.secondary, inverseSurface = c.ink, inverseOnSurface = c.background,
        error = c.danger, onError = c.background, outline = c.muted, outlineVariant = c.border, scrim = Color(0xff030f0e),
    )
    val typography = Typography(
        headlineSmall = type(22, 600), titleLarge = type(22, 600), titleMedium = type(16, 600), bodyLarge = type(16), bodyMedium = type(14.5), bodySmall = type(13),
        labelLarge = type(14.5, 500), labelMedium = type(13, 500), labelSmall = type(12, 500),
    )
    MaterialTheme(scheme, typography = typography) {
        CompositionLocalProvider(
            LocalPalette provides c, LocalStill provides still, LocalContentColor provides c.ink, LocalTextStyle provides type(15),
            // The interface is in English, on phones set to Persian or Arabic too. Transcripts find their own direction.
            LocalLayoutDirection provides LayoutDirection.Ltr, content = content,
        )
    }
}
