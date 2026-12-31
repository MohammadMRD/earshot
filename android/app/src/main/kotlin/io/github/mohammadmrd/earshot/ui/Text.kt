package io.github.mohammadmrd.earshot.ui

import android.content.Context
import android.text.format.DateFormat
import io.github.mohammadmrd.earshot.core.Pack
import io.github.mohammadmrd.earshot.core.Word
import io.github.mohammadmrd.earshot.core.base
import java.text.Normalizer
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.roundToLong

// Each language by its own name, as in the Mac and web apps (web/public/packs.js).
private val names = mapOf(
    "en" to "English", "ru" to "Русский", "uk" to "Українська", "es" to "Español", "it" to "Italiano", "pt" to "Português",
    "uz" to "Oʻzbekcha", "fa" to "فارسی", "km" to "ខ្មែរ", "ar" to "العربية", "id" to "Bahasa Indonesia", "ms" to "Bahasa Melayu",
    "fr" to "Français", "de" to "Deutsch", "zh" to "中文", "tr" to "Türkçe", "az" to "Azərbaycan dili", "hi" to "हिन्दी",
    "mr" to "मराठी", "ur" to "اردو", "pl" to "Polski", "cs" to "Čeština", "sk" to "Slovenčina", "bg" to "Български", "sr" to "Српски",
    "sr_latn" to "Srpski (Latinica)", "hr" to "Hrvatski", "bs" to "Bosanski", "sl" to "Slovenščina", "mk" to "Македонски",
    "gu" to "ગુજરાતી", "bn" to "বাংলা", "pa" to "ਪੰਜਾਬੀ", "si" to "සිංහල", "or" to "ଓଡ଼ିଆ", "as" to "অসমীয়া", "ta" to "தமிழ்",
    "te" to "తెలుగు", "kn" to "ಕನ್ನಡ", "ml" to "മലയാളം", "hu" to "Magyar", "fi" to "Suomi", "et" to "Eesti", "ro" to "Română",
    "sq" to "Shqip", "el" to "Ελληνικά", "ka" to "ქართული", "hy" to "Հայերեն", "yue" to "廣東話", "lt" to "Lietuvių", "lv" to "Latviešu",
    "ku" to "Kurdî", "kmr" to "Kurmancî", "ckb" to "کوردیی ناوەندی", "tt" to "Татарча", "ba" to "Башҡортса", "mn" to "Монгол",
    "tg" to "Тоҷикӣ", "tk" to "Türkmençe", "am" to "አማርኛ", "be" to "Беларуская",
)

/** Keeps a name whole among text and numbers of the other direction. */
fun isolate(s: String) = "\u2068$s\u2069"

fun langName(code: String): String {
    val own = base(code)
    val name = names[own] ?: Locale.forLanguageTag(own).let { it.getDisplayLanguage(it) }.replaceFirstChar { it.titlecase() }.ifEmpty { code }
    val parts = code.split('-').drop(1)
    if (parts.isEmpty()) return name
    return isolate(name) + parts.joinToString(", ", " (", ")") { p ->
        when (p.length) {
            4 -> Locale.Builder().setScript(p).build().getDisplayScript(Locale.ENGLISH)
            2 -> Locale.Builder().setRegion(p).build().getDisplayCountry(Locale.ENGLISH)
            else -> ""
        }.ifEmpty { p.replaceFirstChar { it.titlecase() } }
    }
}

fun isRTL(code: String?) = code != null && (base(code) in setOf("ar", "fa", "he", "ur", "ckb") || code == "ku-Sorani")

/** Each language once: "العربية" stands for its dialects. */
val Pack.nativeNames get() = langs.map { langName(base(it)) }.distinct()
val Pack.title get() = nativeNames.let { if (it.size > 1) it.joinToString(", ", transform = ::isolate) else it[0] }
fun Pack.matches(query: String) = fold((listOf(name) + langs + langs.map(::langName)).joinToString(" ")).contains(fold(query))

private val marks = Regex("\\p{Mn}+")
/** For searching: no case, no accents. */
fun fold(s: String) = Normalizer.normalize(s.trim(), Normalizer.Form.NFD).replace(marks, "").lowercase(Locale.ROOT)
fun megabytes(n: Long): String = String.format(Locale.ROOT, if (n < 100_000_000) "%.1f MB" else "%.0f MB", n / 1e6)
fun clock(seconds: Double): String {
    val t = seconds.toLong().coerceAtLeast(0)
    return if (t < 3600) String.format(Locale.ROOT, "%d:%02d", t / 60, t % 60) else String.format(Locale.ROOT, "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
}
/** In words, because it stands beside a time of day. As in the Mac app. */
fun length(seconds: Double): String {
    val t = seconds.roundToLong()
    val h = t / 3600
    val m = t % 3600 / 60
    return if (h > 0 && m > 0) "$h h $m min" else if (h > 0) "$h h" else if (m > 0) "$m min" else "${maxOf(1, t)} s"
}
private fun local(at: Long) = Instant.ofEpochMilli(at).atZone(ZoneId.systemDefault())
fun day(at: Long): LocalDate = local(at).toLocalDate()
fun dayName(day: LocalDate, today: LocalDate = LocalDate.now()): String = when {
    day == today -> "Today"
    day == today.minusDays(1) -> "Yesterday"
    day < today && day > today.minusDays(7) -> day.format(DateTimeFormatter.ofPattern("EEEE", Locale.ENGLISH))
    else -> day.format(DateTimeFormatter.ofPattern(if (day.year == today.year) "MMM d" else "MMM d, yyyy", Locale.ENGLISH))
}
fun timeOfDay(context: Context, at: Long): String = local(at).format(DateTimeFormatter.ofPattern(if (DateFormat.is24HourFormat(context)) "HH:mm" else "h:mm a", Locale.ENGLISH))
/** [exact]: the date, for text that is read on another day. */
fun dayAndTime(context: Context, at: Long, exact: Boolean = false) =
    "${if (exact) day(at).format(DateTimeFormatter.ofPattern("MMMM d, yyyy", Locale.ENGLISH)) else dayName(day(at))}, ${timeOfDay(context, at)}"

val Word.isBreak get() = text.isNotEmpty() && text.all { it == '\n' }
/** What goes between two words. */
fun gap(prev: Word?, w: Word) = if (prev == null || w.join || w.isBreak || prev.isBreak) "" else " "
fun plain(words: List<Word>) = buildString {
    var prev: Word? = null
    for (w in words) { append(gap(prev, w)).append(w.text); prev = w }
}.trim()
