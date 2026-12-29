package io.github.mohammadmrd.earshot.ui

import android.Manifest
import android.app.NotificationManager
import android.net.Uri
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeLeft
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.mohammadmrd.earshot.App
import io.github.mohammadmrd.earshot.MainActivity
import io.github.mohammadmrd.earshot.core.Problem
import io.github.mohammadmrd.earshot.core.Word
import java.io.File
import java.util.UUID
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** The whole app on a scripted core. */
@RunWith(AndroidJUnit4::class)
class AppTest {
    @get:Rule val ui = createEmptyComposeRule()
    private val test = InstrumentationRegistry.getInstrumentation()
    private val app = test.targetContext.applicationContext as App
    private val root = File(app.cacheDir, "ui-test-${UUID.randomUUID()}").apply { mkdirs() }
    private lateinit var core: FakeCore
    private var window: ActivityScenario<MainActivity>? = null
    private val model get() = app.model

    private fun launch(installed: Boolean = true, persian: Boolean = false, set: FakeCore.() -> Unit = {}) {
        for (p in listOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS)) test.uiAutomation.grantRuntimePermission(app.packageName, p)
        core = FakeCore(root, persian, installed).apply(set)
        app.getSharedPreferences("app", 0).edit().clear().commit()
        test.runOnMainSync { app.model = AppModel(app, core, root) }
        window = ActivityScenario.launch(MainActivity::class.java)
    }
    @After fun end() {
        test.runOnMainSync { if (model.mode != Mode.Idle) { model.stop(); if (model.mode == Mode.File) model.press() } }
        until("idle") { model.mode == Mode.Idle }
        window?.close()
        root.deleteRecursively()
    }
    private fun until(what: String, ms: Long = 10_000, ok: () -> Boolean) {
        val end = System.currentTimeMillis() + ms
        while (!ok()) { if (System.currentTimeMillis() > end) throw AssertionError("Never: $what"); Thread.sleep(30) }
    }
    private fun see(text: String) = ui.waitUntil("shows $text", 10_000) { ui.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }
    private fun tap(label: String) = ui.onNodeWithContentDescription(label).performClick()
    private fun disk() = Transcripts(root).load()
    private fun record(words: Int = 9) {
        tap("Record")
        until("words") { (model.session?.words?.size ?: 0) >= words }
        tap("Stop recording")
        until("text") { model.mode == Mode.Idle && model.session?.audio != null }
        until("saved") { disk().any { it.audio != null } }
    }

    // ---- first run ----
    @Test fun firstRunDownloadsAndIsReady() {
        launch(installed = false) { pace = 60 }
        see("فارسی"); see("Download a language once")
        ui.onNodeWithContentDescription("Download 35.8 MB").assertIsDisplayed().performClick()
        ui.waitUntil(5000) { ui.onAllNodes(hasContentDescription("Downloading Persian", substring = true)).fetchSemanticsNodes().isNotEmpty() }
        see("Persian is ready for offline use."); see("Say something.")
        ui.onNodeWithContentDescription("Record").assertHasClickAction()
        assertEquals("fa", model.lang)
    }
    @Test fun firstRunCanCancelAndFail() {
        launch(installed = false) { pace = 1000 } // Slow enough to be cancelled on any machine.
        tap("Download 35.8 MB"); tap("Cancel download"); see("Download cancelled.")
        core.fail = Problem.Offline; core.pace = 5
        tap("Try the download again"); see("No connection.")
        core.fail = null; core.pace = 5
        tap("Try the download again"); see("Say something.")
    }
    @Test fun firstRunWithAnotherLanguage() {
        launch(installed = false)
        ui.onNodeWithText("Choose another language").performClick()
        ui.onNodeWithContentDescription("Search languages").performTextInput("deutsch")
        ui.onNodeWithContentDescription("Download French, German, 32.3 MB").performClick()
        see("On this device")
        tap("Back"); see("Say something."); assertEquals("auto", model.lang)
    }

    // ---- recording ----
    @Test fun recordShowsWordsAndKeepsThem() {
        launch()
        record()
        see("The new build went out"); see("English")
        val s = disk().single()
        assertTrue(s.words.size >= 9); assertTrue(File(root, s.audio!!).exists()); assertNull(s.missing)
        ui.onNodeWithContentDescription("Copy").performClick(); ui.onNodeWithContentDescription("Copied").assertIsDisplayed()
    }
    @Test fun recordingGoesOnBehindOtherAppsAndStopsFromTheNotification() {
        launch()
        tap("Record"); until("live") { model.mode == Mode.Live }
        val shown = app.getSystemService(NotificationManager::class.java)
        until("notification") { shown.activeNotifications.any { it.notification.extras.getString("android.title") == "Recording" } }
        test.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME)
        val before = model.session!!.words.size
        until("words in the background") { model.session!!.words.size > before + 4 }
        shown.activeNotifications.first().notification.actions.first { it.title == "Stop" }.actionIntent.send()
        until("stopped") { model.mode == Mode.Idle && disk().any { it.audio != null } }
        until("no notification") { shown.activeNotifications.isEmpty() }
    }
    @Test fun rotationKeepsTheRecording() {
        launch()
        tap("Record"); until("live") { model.mode == Mode.Live }
        window!!.recreate()
        ui.onNodeWithContentDescription("Stop recording").assertIsDisplayed()
        assertEquals(1, model.run)
    }
    @Test fun cancelWhileStarting() {
        launch()
        test.runOnMainSync { model.record(); model.stop() }
        see("Say something."); assertEquals(Mode.Idle, model.mode); assertTrue(disk().isEmpty())
    }
    @Test fun incompleteTextIsFinished() {
        launch { missing = 12.0 }
        record()
        see("The text is incomplete: 0:12")
        ui.onNodeWithText("Finish the text").performClick()
        see("The text is complete.")
        until("saved") { disk().single().let { it.missing == null && it.words.size > 60 } }
    }
    @Test fun tapOnAWordPlaysFromThere() {
        launch()
        record(20)
        val text = ui.onNode(SemanticsMatcher("text") { n -> n.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.Text)?.any { it.text.startsWith("The new build") } == true })
        text.performTouchInput { click(androidx.compose.ui.geometry.Offset(width * 0.5f, 20f)) }
        until("playing") { model.player.playing && model.player.time > 0.4 }
        tap("Pause"); assertFalse(model.player.playing)
    }

    // ---- history ----
    @Test fun historySearchesRenamesDeletesAndUndoes() {
        launch(); store("Shopping", "milk and bread"); store("Meeting", "the release on Thursday")
        reload(); tap("Transcripts"); see("Shopping")
        ui.onNodeWithContentDescription("Search transcripts").performTextInput("RELEASE")
        ui.waitUntil(5000) { ui.onAllNodesWithText("Shopping").fetchSemanticsNodes().isEmpty() }
        see("Meeting"); tap("Clear the search"); see("Shopping")

        tap("More for Shopping"); ui.onNodeWithText("Rename").performClick()
        ui.onNode(hasText("Shopping") and androidx.compose.ui.test.hasSetTextAction()).performTextReplacement("Groceries"); ui.onNodeWithText("Save").performClick()
        see("Groceries"); until("renamed") { disk().any { it.title == "Groceries" } }

        tap("More for Groceries"); ui.onNodeWithText("Delete").performClick()
        see("“${isolate("Groceries")}” deleted."); assertEquals(1, model.sessions.size)
        ui.onNodeWithText("Undo").performClick(); until("undone") { model.sessions.size == 2 }; see("Groceries")

        ui.onNodeWithText("Meeting").performTouchInput { swipeLeft() }
        see("“${isolate("Meeting")}” deleted."); tap("Dismiss")
        until("gone from the disk") { disk().map { it.title } == listOf("Groceries") }
        ui.onNodeWithText("Groceries").performClick(); see("milk and bread"); assertEquals(1, model.screens.size)
    }
    private fun store(title: String, text: String) =
        Transcripts(root).save(Session(kind = Kind.File, title = title, words = text.split(' ').mapIndexed { i, w -> Word(w, i * 0.5, i * 0.5 + 0.4) }))
    private fun reload() { test.runOnMainSync { app.model = AppModel(app, core, root) }; window!!.recreate(); until("loaded") { model.sessions.isNotEmpty() } }

    // ---- what goes wrong ----
    @Test fun errorsSayWhatToDo() {
        launch { fail = Problem.MicBusy }
        tap("Record"); see("The microphone gives no sound."); assertEquals(Mode.Idle, model.mode)
        tap("Dismiss message")
        core.fail = Problem.MicDenied
        tap("Record"); see("Microphone access is off."); ui.onNodeWithText("Open settings").assertHasClickAction()
        tap("Dismiss message")
        core.fail = Problem.Decode
        test.runOnMainSync { model.open(Uri.parse("content://nobody/file.mp3")) }
        see("could not be read as audio"); see("The new build") // The text so far is kept.
        until("saved") { disk().single().missing != null }
    }
    @Test fun recordingCutShortIsRecovered() {
        core = FakeCore(root)
        val dir = File(root, "Recordings/${UUID.randomUUID()}")
        core.wav(File(dir, "audio.wav"), 65.0); File(dir, "open").createNewFile()
        launch()
        see("Its 1:05 of audio is safe."); ui.onNodeWithText("Transcribe").performClick()
        see("Recording recovered."); see("The new build")
        until("saved") { disk().singleOrNull()?.let { it.missing == null && File(root, it.audio!!).exists() } == true }
        assertFalse(dir.exists())
    }
    @Test fun sharedFileWaitsForTheFirstLanguage() {
        launch(installed = false)
        test.runOnMainSync { model.open(Uri.parse("content://nobody/voice.ogg")) }
        see("Then this file is transcribed."); tap("Download 35.8 MB")
        see("The new build"); until("done") { model.mode == Mode.Idle }
        assertEquals("voice.ogg", model.session?.title)
    }
}
