package io.github.mohammadmrd.earshot

import android.app.Application
import io.github.mohammadmrd.earshot.core.LiveCore
import io.github.mohammadmrd.earshot.core.SpeechCore
import io.github.mohammadmrd.earshot.ui.AppModel
import io.github.mohammadmrd.earshot.ui.githubReleases
import kotlin.concurrent.thread

class App : Application() {
    /** One for the whole process. */
    val core: SpeechCore by lazy { LiveCore(this) }
    /** Reads its files while the first window is made. */
    override fun onCreate() { super.onCreate(); thread { core } }
    private var made: AppModel? = null
    var model: AppModel
        get() = made ?: AppModel(this, core, noBackupFilesDir, fetch = ::githubReleases).also { made = it }
        /** For the tests, before the first window. */
        set(value) { made = value }
}
