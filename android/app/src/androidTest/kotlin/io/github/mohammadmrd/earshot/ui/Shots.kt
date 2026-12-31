package io.github.mohammadmrd.earshot.ui

import android.Manifest
import android.accessibilityservice.AccessibilityServiceInfo
import android.view.accessibility.AccessibilityNodeInfo
import android.graphics.Bitmap
import android.net.Uri
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.mohammadmrd.earshot.App
import io.github.mohammadmrd.earshot.MainActivity
import io.github.mohammadmrd.earshot.core.Problem
import io.github.mohammadmrd.earshot.core.Word
import java.io.File
import org.junit.Test
import org.junit.runner.RunWith

/** Pictures of the main screens, for looking at. Run with -e name <prefix>, and -e persian true for Persian text. */
@RunWith(AndroidJUnit4::class)
class Shots {
    private val test = InstrumentationRegistry.getInstrumentation()
    private val app = test.targetContext.applicationContext as App
    private val args = InstrumentationRegistry.getArguments()
    private val root = File(app.cacheDir, "shots-data").apply { deleteRecursively(); mkdirs() }

    private fun shot(name: String, wait: Long = 900) {
        Thread.sleep(wait)
        val to = File(app.getExternalFilesDir(null), "${args.getString("name") ?: "shot"}-$name.png")
        to.outputStream().use { test.uiAutomation.takeScreenshot().compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
    /** The first thing with this text that can be pressed, in any window. */
    private fun press(label: String) {
        val ui = test.uiAutomation
        ui.serviceInfo = ui.serviceInfo.apply { flags = flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS }
        val seen = StringBuilder()
        fun find(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            seen.append(node.text ?: node.contentDescription ?: "").append('|')
            if (node.text?.startsWith(label) == true || node.contentDescription?.startsWith(label) == true) {
                var up: AccessibilityNodeInfo? = node
                while (up != null && !up.isClickable) up = up.parent
                if (up != null) return up
            }
            for (i in 0 until node.childCount) find(node.getChild(i) ?: continue)?.let { return it }
            return null
        }
        repeat(50) {
            seen.clear()
            for (root in ui.windows.mapNotNull { it.root } + listOfNotNull(ui.rootInActiveWindow)) find(root)?.let { it.performAction(AccessibilityNodeInfo.ACTION_CLICK); return }
            Thread.sleep(100)
        }
        error("Nothing to press: $label among $seen")
    }
    private fun act(f: AppModel.() -> Unit) = test.runOnMainSync { app.model.f() }
    private fun until(m: Mode) { while (app.model.mode != m) Thread.sleep(30) }
    private fun idle() = until(Mode.Idle)

    /** A recording with a pause. With -e theme dark for the night colours. */
    @Test fun pause() {
        if (args.getString("name") == null) return
        for (p in listOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS)) test.uiAutomation.grantRuntimePermission(app.packageName, p)
        app.getSharedPreferences("app", 0).edit().clear().commit()
        test.runOnMainSync { app.model = AppModel(app, FakeCore(root, args.getString("persian") == "true"), root).apply { appearance(args.getString("theme") ?: "light") } }
        ActivityScenario.launch(MainActivity::class.java).use {
            Thread.sleep(1000)
            act { record() }; until(Mode.Live); shot("1-recording", 6500)
            act { pause() }; until(Mode.Paused); shot("2-paused", 1500)
            act { resume() }; until(Mode.Live); shot("3-resumed", 4500)
            act { stop() }; idle(); shot("4-finished", 2200)
        }
        act { appearance("system") }
    }
    /** The list of transcripts over some days. */
    @Test fun list() {
        if (args.getString("name") == null) return
        app.getSharedPreferences("app", 0).edit().clear().commit()
        val noon = java.time.LocalDate.now().atTime(12, 0).atZone(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()
        fun add(hours: Double, kind: Kind, title: String?, seconds: Double, text: String) = Transcripts(root).save(Session(
            at = noon + (hours * 3_600_000).toLong(), kind = kind, title = title, lang = "en", seconds = seconds,
            words = Words(text.split(' ').mapIndexed { i, w -> Word(w, i * 0.4, i * 0.4 + 0.3) })))
        add(-2.4, Kind.Dictation, null, 48.0, "Remember to water the plants on the balcony and call the bike shop about the new wheel.")
        add(-3.7, Kind.Dictation, "Ideas for the garden", 312.0, "Two raised beds along the wall, tomatoes on the left, herbs close to the kitchen door.")
        add(-20.5, Kind.File, "interview.m4a", 1845.0, "Thank you for taking the time today. Could you tell us how the project began?")
        add(-26.0, Kind.Dictation, "Trip to the lake", 126.0, "We meet at the station at nine and take the slow train, so everybody can bring a bike.")
        add(-51.3, Kind.Dictation, null, 35.0, "The library closes earlier on Thursday, so bring the books back in the morning.")
        add(-73.0, Kind.File, "lecture-04.mp3", 3120.0, "Last week we looked at how rivers shape a valley. Today we follow the water to the sea.")
        test.runOnMainSync { app.model = AppModel(app, FakeCore(root), root).apply { appearance(args.getString("theme") ?: "light") } }
        ActivityScenario.launch(MainActivity::class.java).use {
            while (!app.model.loaded) Thread.sleep(30)
            act { go(Screen.History) }; shot("list", 2000)
        }
        act { appearance("system") }
    }
    @Test fun all() {
        if (args.getString("name") == null) return
        val persian = args.getString("persian") == "true"
        for (p in listOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS)) test.uiAutomation.grantRuntimePermission(app.packageName, p)
        app.getSharedPreferences("app", 0).edit().clear().commit()
        val core = FakeCore(root, persian, installed = false).apply { pace = 40 }
        test.runOnMainSync { app.model = AppModel(app, core, root) }
        ActivityScenario.launch(MainActivity::class.java).use {
            shot("01-first-run", 1500)
            act { install("fa.tzf") }; shot("02-download", 1800)
            while (!app.model.ready) Thread.sleep(5)
            shot("03-ready-morph", 60); shot("04-idle", 1200)
            core.packs.value = core.packs.value.map { if (it.file == "en-ru-uk.tzf") it.copy(installed = true) else it }
            act { dismissToast(); if (!persian) choose("en"); record() }; shot("05-recording", 6200)
            shot("06-recording", 700)
            act { stop() }; idle(); shot("07-done", 250); shot("08-transcript", 2000)
            act { player.play(session!!.words[6].start) }; shot("09-playing", 700); act { player.pause() }
            act { open(Uri.parse("content://io.github.mohammadmrd.earshot.lender/file/1/interview.m4a")) }; shot("10-file", 2200); idle(); Thread.sleep(300)
            act { go(Screen.History) }; shot("11-history")
            press("More for"); shot("12-menu"); press("Delete"); shot("12-delete"); press("Delete"); shot("12-undo")
            act { dismissToast(); show(sessions[0]) }; act { delete(session!!) }; shot("12-undo-main")
            act { dismissToast(); home(); go(Screen.Settings) }; shot("13-settings"); act { go(Screen.Languages); install("fr-de.tzf") }; shot("13-languages", 1500)
            act { back(); go(Screen.About) }; shot("14-about"); act { home() }
            core.fail = Problem.MicDenied; act { record() }; shot("15-error", 1200)
        }
    }
}
