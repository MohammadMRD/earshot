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
    private fun idle() { while (app.model.mode != Mode.Idle) Thread.sleep(30) }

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
