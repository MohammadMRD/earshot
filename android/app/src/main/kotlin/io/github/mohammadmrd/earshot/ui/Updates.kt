package io.github.mohammadmrd.earshot.ui

import android.content.SharedPreferences
import androidx.compose.runtime.*
import androidx.core.content.edit
import java.io.IOException
import java.io.InputStream
import java.net.CookieHandler
import java.net.HttpURLConnection
import java.net.URL
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONTokener

private const val releases = "https://github.com/MohammadMRD/earshot/releases/"
private const val day = 86_400_000L
private const val limit = 512 * 1024
private val tag = Regex("""v(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})""")

internal data class Version(val major: Int, val minor: Int, val patch: Int) : Comparable<Version> {
    override fun compareTo(other: Version) = compareValuesBy(this, other, Version::major, Version::minor, Version::patch)
    override fun toString() = "$major.$minor.$patch"
}

internal fun version(value: String): Version? {
    val (a, b, c) = tag.matchEntire(value)?.destructured ?: return null
    return Version(a.toInt(), b.toInt(), c.toInt())
}

internal data class Release(val version: Version, val download: String, val page: String?, val notes: String)

private fun address(value: Any?, prefix: String): String? {
    val url = value as? String ?: return null
    if (url.length > 2048 || !url.startsWith(prefix)) return null
    val path = url.removePrefix(prefix)
    if (!path.matches(Regex("[a-zA-Z0-9_+./-]+")) || path.split('/').any { it.isEmpty() || it == "." || it == ".." }) return null
    return url
}

internal fun latest(input: InputStream): Release? {
    val bytes = ByteArray(limit + 1)
    var size = 0
    while (size <= limit) {
        val n = input.read(bytes, size, bytes.size - size)
        if (n < 0) break
        size += n
    }
    require(size <= limit)
    val json = JSONTokener(bytes.decodeToString(0, size, throwOnInvalidSequence = true))
    val list = try { json.nextValue() as? JSONArray } catch (_: StackOverflowError) { null }
    require(list != null && json.nextClean() == 0.toChar())
    var best: Release? = null
    for (i in 0 until list.length()) {
        val item = list.getJSONObject(i)
        if (item.opt("draft") != false) continue
        val number = version(item.opt("tag_name") as? String ?: continue) ?: continue
        if (best != null && number <= best.version) continue
        val assets = item.optJSONArray("assets") ?: continue
        for (j in 0 until assets.length()) {
            val file = assets.optJSONObject(j) ?: continue
            val url = address(file.opt("browser_download_url"), releases + "download/") ?: continue
            if (!url.endsWith(".apk") || !(file.opt("name") as? String).orEmpty().endsWith(".apk")) continue
            val notes = (item.opt("body") as? String).orEmpty().take(240).lineSequence().take(3).joinToString("\n").trim()
            best = Release(number, url, address(item.opt("html_url"), releases), notes)
            break
        }
    }
    return best
}

internal suspend fun githubReleases(): Release? = withContext(Dispatchers.IO) {
    check(CookieHandler.getDefault() == null)
    val connection = URL("https://api.github.com/repos/MohammadMRD/earshot/releases?per_page=10")
        .openConnection() as HttpURLConnection
    try {
        connection.useCaches = false
        connection.instanceFollowRedirects = false
        connection.connectTimeout = 8000
        connection.readTimeout = 8000
        connection.setRequestProperty("Accept", "application/vnd.github+json")
        connection.setRequestProperty("User-Agent", "Earshot")
        ensureActive()
        if (connection.responseCode != 200) throw IOException()
        connection.inputStream.use(::latest)
    } finally {
        connection.disconnect()
    }
}

internal fun remaining(now: Long, last: Long) = if (last == 0L) 0L else (day - (now - last)).coerceIn(0L, day)

internal class Updates(
    private val prefs: SharedPreferences,
    private val scope: CoroutineScope,
    val installed: String,
    private val fetch: (suspend () -> Release?)?,
) {
    var daily by mutableStateOf(prefs.getBoolean("dailyUpdates", true))
        private set
    var offered by mutableStateOf<Release?>(null)
        private set
    var status by mutableStateOf<String?>(null)
        private set
    var checking by mutableStateOf(false)
        private set
    var available by mutableStateOf(false)
        private set
    private var timer: Job? = null
    private var request: Job? = null

    fun enable(value: Boolean) {
        daily = value
        prefs.edit { putBoolean("dailyUpdates", value) }
        schedule()
    }

    fun later() {
        val release = offered ?: return
        prefs.edit { putString("later", "v${release.version}") }
        offered = null
        status = "You chose to skip Earshot ${release.version}."
    }

    fun active(idleAndVisible: Boolean) {
        available = idleAndVisible
        if (!available) {
            request?.cancel()
            checking = false
        }
        schedule()
    }

    private fun schedule() {
        timer?.cancel()
        if (!daily || !available || fetch == null) return
        timer = scope.launch {
            delay(maxOf(5000L, remaining(System.currentTimeMillis(), prefs.getLong("lastUpdateCheck", 0))))
            checkNow(automatic = true)
        }
    }

    fun checkNow(automatic: Boolean = false) {
        if (fetch == null || !available || checking || automatic && !daily) return
        val now = System.currentTimeMillis()
        if (automatic && remaining(now, prefs.getLong("lastUpdateCheck", 0)) > 0) return schedule()
        prefs.edit { putLong("lastUpdateCheck", now) }
        schedule()
        checking = true
        status = null
        request = scope.launch {
            try {
                val newest = fetch()
                ensureActive()
                val skipped = version(prefs.getString("later", null).orEmpty())
                status = when {
                    newest == null -> "No Android release was found on GitHub."
                    newest.version <= requireNotNull(version("v$installed")) -> "You have the newest version"
                    skipped != null && newest.version <= skipped -> "You chose to skip Earshot $skipped."
                    else -> { offered = newest; null }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (!automatic) status = if (e is IOException) "Could not reach GitHub. Check your connection and try again."
                    else "Could not read the release list from GitHub."
            } finally {
                if (isActive) checking = false
            }
        }
    }
}
