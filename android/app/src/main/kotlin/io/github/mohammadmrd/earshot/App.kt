package io.github.mohammadmrd.earshot

import android.app.Application
import io.github.mohammadmrd.earshot.core.LiveCore
import io.github.mohammadmrd.earshot.core.SpeechCore
import io.github.mohammadmrd.earshot.ui.AppModel

class App : Application() {
    /** One for the whole process. */
    val core: SpeechCore by lazy { LiveCore(this) }
    private var made: AppModel? = null
    var model: AppModel
        get() = made ?: AppModel(this, core, noBackupFilesDir).also { made = it }
        /** For the tests, before the first window. */
        set(value) { made = value }
}
