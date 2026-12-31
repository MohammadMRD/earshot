package io.github.mohammadmrd.earshot.ui

import android.Manifest
import android.app.NotificationManager
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertWidthIsAtLeast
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
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.mohammadmrd.earshot.App
import io.github.mohammadmrd.earshot.MainActivity
import io.github.mohammadmrd.earshot.RecordingService
import io.github.mohammadmrd.earshot.core.Problem
import io.github.mohammadmrd.earshot.core.Word
import java.io.File
import java.util.UUID
import org.json.JSONObject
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

    private fun launch(installed: Boolean = true, persian: Boolean = false, fetch: (suspend () -> Release?)? = null, set: FakeCore.() -> Unit = {}) {
        for (p in listOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS)) test.uiAutomation.grantRuntimePermission(app.packageName, p)
        core = FakeCore(root, persian, installed).apply(set)
        app.getSharedPreferences("app", 0).edit().clear().commit()
        test.runOnMainSync { app.model = AppModel(app, core, root, fetch = fetch) }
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
    /** What a new process would find. Only read: loading would also clean up. */
    private class Saved(json: JSONObject) {
        val title: String? = json.optString("title").ifEmpty { null }
        val words = json.getJSONArray("words").length()
        val audio: String? = json.optString("audio").ifEmpty { null }
        val missing: Double? = if (json.has("missing")) json.getDouble("missing") else null
        val cut = json.getBoolean("cut")
        val seconds = json.getDouble("seconds")
        val pauses = json.optJSONArray("pauses")?.let { a -> List(a.length(), a::getDouble) }.orEmpty()
    }
    private fun disk() = File(root, "Transcripts").listFiles().orEmpty().filter { it.extension == "json" }
        .mapNotNull { try { Saved(JSONObject(it.readText())) } catch (_: java.io.FileNotFoundException) { null } } // Deleted since it was listed.
    private fun lent(kind: String, name: String = "voice.ogg") = Uri.parse("content://io.github.mohammadmrd.earshot.lender/$kind/${UUID.randomUUID()}/$name")
    private fun act(f: AppModel.() -> Unit) = test.runOnMainSync { model.f() }
    /** As after the process has ended. */
    private fun restart() { act { player.pause() }; test.runOnMainSync { app.model = AppModel(app, core, root) }; window!!.recreate(); until("loaded") { model.loaded } }
    private fun record(words: Int = 9) {
        tap("Record")
        until("words", 20_000) { (model.session?.words?.size ?: 0) >= words } // They are spoken in real time.
        tap("Stop recording")
        until("text") { model.mode == Mode.Idle && model.session?.audio != null }
        until("saved") { disk().any { it.audio != null && !it.cut } }
    }

    @Test fun updatesInAbout() {
        var calls = 0
        var number = Version(9, 0, 0)
        launch(fetch = {
            calls++
            if (calls == 1) throw java.io.IOException()
            Release(number, "https://github.com/MohammadMRD/earshot/releases/download/v9.0.0/test.apk", null, "Changes")
        })
        tap("Settings")
        ui.onNodeWithText("Check for updates once a day").performClick()
        assertFalse(model.updates.daily)
        ui.onNodeWithText("About").performClick()
        fun check() = ui.onNodeWithText("Check for updates").performClick()
        check()
        see("Could not reach GitHub")
        check()
        see("Earshot 9.0.0 is available.")
        ui.onNodeWithText("Later").performClick()
        check()
        see("You chose to skip")
        assertNull(model.updates.offered)
        number = Version(9, 1, 0)
        check()
        see("Earshot 9.1.0 is available.")
        act { home(); say("Another message") }
        see("Another message")
        act { closeNotice() }
        see("Earshot 9.1.0 is available.")
        act { record(); updates.checkNow() }
        assertEquals(4, calls)
        act { stop() }
    }

    @Test fun appearanceIsChosenAndKept() {
        launch()
        tap("Settings"); ui.onNodeWithText("Dark").performClick()
        assertEquals("dark", model.theme)
        test.runOnMainSync { app.model = AppModel(app, core, root) }
        assertEquals("dark", model.theme)
        act { appearance("system") }
    }

    @Test fun automaticUpdates() {
        var calls = 0
        launch(fetch = { calls++; throw java.io.IOException() })
        until("daily check") { calls == 1 }
        assertNull(model.updates.status)
        window!!.recreate()
        Thread.sleep(5500)
        assertEquals(1, calls)
    }

    // ---- first run ----
    @Test fun firstRunDownloadsAndIsReady() {
        launch(installed = false) { pace = 60 }
        see("فارسی"); see("Download a language once")
        ui.onNodeWithContentDescription("Download 35.8 MB").assertIsDisplayed().performClick()
        ui.waitUntil(5000) { ui.onAllNodes(hasContentDescription("Downloading Persian", substring = true)).fetchSemanticsNodes().isNotEmpty() }
        see("Say something."); assertNull(model.toast) // The Record key says it.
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
        assertTrue(s.words >= 9); assertTrue(File(root, s.audio!!).exists()); assertNull(s.missing)
        ui.onNodeWithContentDescription("Copy").performClick(); ui.onNodeWithContentDescription("Copied").assertIsDisplayed()
        test.runOnMainSync { assertEquals(model.session!!.text, app.getSystemService(ClipboardManager::class.java).primaryClip!!.getItemAt(0).text) }
    }
    @Test fun recordingGoesOnBehindOtherAppsAndStopsFromTheNotification() {
        launch()
        tap("Record"); until("live") { model.mode == Mode.Live }
        val shown = app.getSystemService(NotificationManager::class.java)
        until("notification") { shown.activeNotifications.any { it.notification.extras.getString("android.title") == "Recording" } }
        test.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME)
        until("out of sight") { !model.visible }
        assertTrue(model.guarded)
        val before = model.session!!.words.size
        until("words in the background") { model.session!!.words.size > before + 4 }
        shown.activeNotifications.first().notification.actions.first { it.title == "Stop" }.actionIntent.send()
        until("stopped") { model.mode == Mode.Idle && disk().any { it.audio != null && !it.cut } }
        until("no notification") { shown.activeNotifications.isEmpty() }
    }
    @Test fun rotationKeepsTheRecording() {
        launch()
        tap("Record"); until("live") { model.mode == Mode.Live }
        window!!.recreate()
        ui.onNodeWithContentDescription("Stop recording").assertIsDisplayed()
        assertEquals(1, model.run)
    }

    // ---- pause ----
    private fun words(more: Int) { val n = model.session!!.words.size; until("more words") { model.session!!.words.size >= n + more } }
    private fun pause() { tap("Pause recording"); until("paused") { model.mode == Mode.Paused } }
    private fun resume() { tap("Resume recording"); until("live") { model.mode == Mode.Live } }
    @Test fun pausesKeepOneRecording() {
        launch()
        tap("Record"); until("live") { model.mode == Mode.Live }; words(8)
        val at = List(2) {
            pause()
            assertFalse(core.listening)
            val time = model.pausedAt!!
            ui.onNodeWithContentDescription("Resume recording").assertHasClickAction()
            ui.onNodeWithContentDescription("Finish recording").assertHasClickAction()
            see("Paused at ${clock(time)}")
            until("saved as a whole transcript") { disk().singleOrNull()?.let { !it.cut && it.seconds == time && it.missing == null } == true }
            val said = model.session!!.words
            Thread.sleep(1600)
            assertEquals(time, model.pausedAt!!, 0.0); assertEquals(said, model.session!!.words); assertEquals(Guess(), model.guess)
            ui.onNodeWithContentDescription("Recorded ${clock(time)}").assertIsDisplayed()
            resume()
            assertEquals(time, (android.os.SystemClock.elapsedRealtime() - model.startedAt!!) / 1000.0, 0.8) // On from where it stood.
            words(8)
            time
        }
        tap("Stop recording")
        until("saved") { model.mode == Mode.Idle && disk().singleOrNull()?.let { !it.cut && it.words > 20 } == true }
        assertEquals(at, disk().single().pauses)
        ui.onNodeWithContentDescription("Record").assertHasClickAction() // Never "New recording".
        for (t in at) see("Paused at ${clock(t)}")
        val s = model.session!!
        assertFalse("Paused" in s.text); assertTrue(s.seconds > at[1])
        assertTrue(s.words.zipWithNext().all { (a, b) -> a.start < b.start })
        restart(); act { show(sessions.single()) }; see("Paused at ${clock(at[0])}")
        assertEquals(at, model.session!!.pauses); assertNull(model.notice)
        act { go(Screen.History) }; see("The new build")
        ui.onNodeWithContentDescription("Search transcripts").performTextInput("Paused"); see("Nothing matches.")
    }
    @Test fun finishedWhilePaused() {
        launch()
        tap("Record"); until("live") { model.mode == Mode.Live }; words(8); pause()
        val time = model.pausedAt!!
        Thread.sleep(600); tap("Finish recording")
        until("saved") { model.mode == Mode.Idle && disk().singleOrNull()?.let { !it.cut && it.audio != null } == true }
        assertEquals(time, model.session!!.seconds, 0.001)
        assertTrue(disk().single().pauses.isEmpty()) // Nothing comes after it.
        val first = model.session!!.id
        tap("Record"); until("another") { model.mode == Mode.Live }; assertTrue(model.session!!.id != first)
    }
    @Test fun pausedInTheNotification() {
        launch()
        val shown = app.getSystemService(NotificationManager::class.java)
        fun action(name: String) = shown.activeNotifications.firstNotNullOfOrNull { n -> n.notification.actions?.firstOrNull { it.title == name } }?.actionIntent
        fun press(name: String) { until(name) { action(name) != null }; Thread.sleep(600); action(name)!!.send() }
        tap("Record"); until("live") { model.mode == Mode.Live && model.guarded }
        test.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME)
        until("out of sight") { !model.visible }
        words(4)
        press("Pause"); until("paused") { model.mode == Mode.Paused }
        val old = action("Resume")
        until("said") { shown.activeNotifications.any { it.notification.extras.getString("android.title") == "Paused" && it.notification.actions.map { a -> a.title } == listOf("Resume", "Finish") } }
        Thread.sleep(1000); assertTrue(model.guarded); assertEquals(Mode.Paused, model.mode)
        press("Resume"); until("live") { model.mode == Mode.Live }; words(4)
        press("Pause"); until("paused") { model.mode == Mode.Paused }
        press("Finish"); until("stopped") { model.mode == Mode.Idle && disk().singleOrNull()?.let { !it.cut && it.pauses.size == 1 } == true }
        until("no notification") { shown.activeNotifications.isEmpty() }
        old?.send(); Thread.sleep(500); assertEquals(Mode.Idle, model.mode)
    }
    @Test fun endedWhilePausedIsAWholeTranscript() {
        launch()
        tap("Record"); until("live") { model.mode == Mode.Live }; words(8); pause()
        until("saved") { disk().singleOrNull()?.let { !it.cut && it.words > 0 } == true }
        val before = model
        val said = model.session!!.words
        core = FakeCore(root); restart()
        assertNull(model.notice)
        model.sessions.single().let { assertFalse(it.cut); assertNull(it.missing); assertEquals(said, it.words); assertTrue(it.pauses.isEmpty()); assertTrue(it.seconds > 0) }
        // Ended after going on: there is sound without text.
        test.runOnMainSync { before.resume() }; until("cut", 20_000) { disk().singleOrNull()?.cut == true }
        core = FakeCore(root); restart(); see("A recording was cut short")
        test.runOnMainSync { before.stop() }; until("over") { before.mode == Mode.Idle }
    }
    @Test fun speechAfterAPauseIsNoticedWithoutItsText() {
        launch()
        val id = UUID.randomUUID()
        // Ended after going on, and only the pause had been written down.
        core.wav(File(root, "Recordings/$id/audio.wav"), 9.0)
        Transcripts(root).save(Session(kind = Kind.Dictation, audio = "Recordings/$id/audio.wav", seconds = 5.0, words = Words(listOf(Word("Before", 0.0, 1.0)))))
        restart(); see("A recording was cut short")
        model.sessions.single().let { assertTrue(it.cut); assertEquals(9.0, it.seconds, 0.01); assertEquals(listOf(5.0), it.pauses) }
    }
    @Test fun pausingLastsUntilAllIsSaved() {
        launch()
        tap("Record"); until("live") { model.mode == Mode.Live }; words(4)
        val gate = kotlinx.coroutines.Job(); core.hold = gate
        tap("Pause recording"); until("closed") { !core.listening }
        see("Pausing"); Thread.sleep(500); assertEquals(Mode.Pausing, model.mode); assertTrue(disk().single().cut)
        gate.complete()
        var cut: Boolean? = null // On the disk by the time it says so.
        until("at rest") { test.runOnMainSync { if (model.mode == Mode.Paused) cut = disk().single().cut }; cut != null }
        assertEquals(false, cut)
        ui.onNodeWithText("Paused").assertIsDisplayed()
        resume(); words(4)
        val folder = File(root, "Transcripts").apply { setWritable(false) }
        try { pause(); see("could not be saved"); assertTrue(model.trouble!!.contains("could not be saved")) } finally { folder.setWritable(true) }
        ui.onNodeWithText("Try again").performClick(); until("saved") { model.unsaved.isEmpty() && disk().singleOrNull()?.cut == false }
    }
    @Test fun explicitPressesAreNeverLost() {
        launch()
        act { record() }; until("live") { model.mode == Mode.Live }; words(2)
        val what = "run/${model.run}"
        act { pause(what) }; until("paused") { model.mode == Mode.Paused }
        act { resume(what) }
        // In the same moment in which the recording goes on.
        until("live") { var live = false; test.runOnMainSync { live = model.mode == Mode.Live; if (live) model.pause(what) }; live }
        until("paused") { model.mode == Mode.Paused }
        act { resume(what); pause(what) } // And while it is about to.
        until("paused again") { model.mode == Mode.Paused && model.session!!.pauses.size == 3 }
        Thread.sleep(500); assertFalse(core.listening)
        act { resume("run/0"); pause("run/0") }; assertEquals(Mode.Paused, model.mode)
    }
    @Test fun theLastPressWins() {
        launch { closing = 1000 }
        act { record() }; until("live") { model.mode == Mode.Live }; words(2)
        act { pause(); resume(); pause() } // While the microphone closes.
        until("paused") { model.mode == Mode.Paused }
        Thread.sleep(500); assertEquals(Mode.Paused, model.mode); assertEquals(0, core.reopened)
        act { resume(); pause(); resume() }; until("live") { model.mode == Mode.Live }
        Thread.sleep(1500); assertEquals(Mode.Live, model.mode); assertEquals(1, core.reopened)
        // Going on waits until the last words are there, and Finish does not.
        val gate = kotlinx.coroutines.Job(); core.hold = gate; words(2)
        act { pause(); resume() }; until("closed") { !core.listening }
        Thread.sleep(500); assertEquals(Mode.Pausing, model.mode); assertEquals(1, core.reopened)
        gate.complete(); until("live") { model.mode == Mode.Live }; assertEquals(2, core.reopened)
        core.hold = kotlinx.coroutines.Job()
        act { pause(); resume() }; until("closed") { !core.listening }
        act { stop() }; until("finished") { model.mode == Mode.Idle }; assertEquals(2, core.reopened)
        until("saved") { disk().singleOrNull()?.let { !it.cut && it.pauses.size == 2 } == true }
    }
    /** Ended while a call still holds the microphone: nothing was said, so there is nothing to recover. */
    @Test fun endedBeforeThereIsNewSound() {
        launch()
        act { record() }; until("live") { model.mode == Mode.Live }; words(4); pause()
        core.slow = 60_000
        val before = model
        act { resume() }; assertEquals(Mode.Resuming, model.mode); Thread.sleep(500)
        core = FakeCore(root); restart()
        assertNull(model.notice); assertFalse(model.sessions.single().cut)
        test.runOnMainSync { before.stop() }; until("over") { before.mode == Mode.Idle }
    }
    @Test fun failedResumeIsSaidInTheNotification() {
        launch()
        val shown = app.getSystemService(NotificationManager::class.java)
        fun note() = shown.activeNotifications.firstOrNull()?.notification
        fun title() = note()?.extras?.getString("android.title")
        act { record() }; until("live") { model.mode == Mode.Live && model.guarded }; words(2); pause()
        test.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME)
        until("out of sight") { !model.visible }; until("said") { title() == "Paused" }
        core.fail = Problem.MicBusy; core.slow = 1500
        note()!!.actions.first { it.title == "Resume" }.actionIntent.send()
        until("resuming") { title() == "Resuming" }
        until("reason") { title() == "Paused" && note()!!.extras.getCharSequence("android.text")!!.contains("still paused") }
        assertEquals(listOf("Resume", "Finish"), note()!!.actions.map { it.title })
    }
    /** Held on Pause while the notification pauses: letting go must not finish. */
    @Test fun aPressBelongsToTheKeyItBeganOn() {
        launch()
        act { record() }; until("live") { model.mode == Mode.Live }; words(2)
        ui.onNodeWithContentDescription("Pause recording").performTouchInput { down(center) }
        act { pause("run/$run") }; until("paused") { model.mode == Mode.Paused }
        Thread.sleep(700)
        ui.onNodeWithContentDescription("Finish recording").performTouchInput { up() }
        ui.waitForIdle(); assertEquals(Mode.Paused, model.mode)
        tap("Finish recording"); until("finished") { model.mode == Mode.Idle }
    }
    @Test fun failedResumeStaysPaused() {
        launch()
        tap("Record"); until("live") { model.mode == Mode.Live }; words(8); pause()
        val time = model.pausedAt!!
        core.fail = Problem.MicBusy
        repeat(2) {
            tap("Resume recording"); see("The recording is still paused.")
            until("paused") { model.mode == Mode.Paused }; assertEquals(time, model.pausedAt!!, 0.0)
            until("saved") { disk().singleOrNull()?.cut == false }
        }
        core.fail = null
        resume(); assertNull(model.notice); words(4)
        assertEquals(listOf(time), model.session!!.pauses)
        pause(); core.fail = Problem.MicBusy; tap("Resume recording"); see("still paused"); Thread.sleep(600)
        tap("Finish recording"); until("saved") { model.mode == Mode.Idle && disk().singleOrNull()?.let { !it.cut && it.pauses == listOf(time) } == true }
    }
    @Test fun fastPresses() {
        launch()
        act { record(); pause(); pressFinish() }; assertEquals(Mode.Starting, model.mode) // Nothing to pause yet, and no end by accident.
        until("live") { model.mode == Mode.Live }; words(4)
        act { pressPause(); pause(); pressPause(); pressFinish() } // A double tap on Pause does not finish.
        until("paused") { model.mode == Mode.Paused }
        act { press(); press(); press() }; assertEquals(Mode.Resuming, model.mode)
        until("live") { model.mode == Mode.Live }
        act { press() }; assertEquals(Mode.Live, model.mode) // Nor does one on Resume.
        assertEquals(1, model.session!!.pauses.size)
        words(4)
        act { pause(); stop() } // Finished while pausing.
        until("saved") { model.mode == Mode.Idle && disk().singleOrNull()?.let { !it.cut && it.pauses.size == 1 } == true }
        act { record() }; until("live") { model.mode == Mode.Live }; words(2)
        act { pause() }; until("paused") { model.mode == Mode.Paused }
        act { resume(); stop() } // Finished while going on.
        until("saved") { model.mode == Mode.Idle && disk().size == 2 && disk().none { it.cut } }
        Thread.sleep(500); assertEquals(Mode.Idle, model.mode); assertFalse(core.listening)
        // Finish counts at once when something else was pressed after Pause.
        core.closing = 1000; val opened = core.reopened
        act { record() }; until("live") { model.mode == Mode.Live }; words(2)
        act { pressPause(); resume(); pressFinish() }; assertEquals(Mode.Stopping, model.mode)
        until("finished") { model.mode == Mode.Idle }; Thread.sleep(500); assertEquals(opened, core.reopened)
    }
    @Test fun pausedIsBusy() {
        launch(); store("Shopping", "milk"); reload()
        act { record() }; until("live") { model.mode == Mode.Live }; words(2); pause()
        val s = model.session!!.id
        act { open(lent("file")) }; see("Finish the current transcription first")
        act { show(sessions.first { it.title == "Shopping" }); record(); delete(session!!); updates.checkNow() }
        assertEquals(s, model.session!!.id); assertEquals(2, model.sessions.size); assertTrue(model.recordingNow); assertFalse(model.updates.available)
        window!!.recreate()
        ui.onNodeWithContentDescription("Resume recording").assertIsDisplayed(); see("Paused at")
        ui.onNodeWithContentDescription("Finish recording").assertIsDisplayed().assertWidthIsAtLeast(48.dp).assertHeightIsAtLeast(48.dp)
        // Without the service nothing is lost either: the microphone is off.
        app.stopService(Intent(app, RecordingService::class.java)); until("unguarded") { !model.guarded }
        window!!.moveToState(androidx.lifecycle.Lifecycle.State.CREATED); until("out of sight") { !model.visible }
        Thread.sleep(300); assertEquals(Mode.Paused, model.mode)
        window!!.moveToState(androidx.lifecycle.Lifecycle.State.RESUMED)
        resume(); until("guarded again") { model.guarded }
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
        until("saved") { disk().single().let { it.missing == null && it.words > 60 } }
    }
    @Test fun tapOnAWordPlaysFromThere() {
        launch()
        record(20)
        val text = ui.onNode(SemanticsMatcher("text") { n -> n.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.Text)?.any { it.text.startsWith("The new build") } == true })
        text.performTouchInput { click(androidx.compose.ui.geometry.Offset(width * 0.5f, 20f)) }
        until("playing") { model.player.playing }
        assertTrue("${model.player.time}", model.player.time > 1) // At once, not after playing up to there.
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
        see("Delete this transcript?"); ui.onNodeWithText("Cancel").performClick(); assertEquals(2, model.sessions.size)
        tap("More for Groceries"); ui.onNodeWithText("Delete").performClick(); confirm()
        see("“${isolate("Groceries")}” deleted."); assertEquals(1, model.sessions.size)
        ui.onNodeWithText("Undo").performClick(); until("undone") { model.sessions.size == 2 }; see("Groceries")

        tap("More for Meeting"); ui.onNodeWithText("Delete").performClick(); confirm()
        see("“${isolate("Meeting")}” deleted."); tap("Dismiss")
        until("gone from the disk") { disk().map { it.title } == listOf("Groceries") }
        ui.onNodeWithText("Groceries").performClick(); see("milk and bread"); assertEquals(1, model.screens.size)
    }
    /** The menu has closed, and only the question's own button is left. */
    private fun confirm() {
        see("Delete this transcript?")
        ui.waitUntil(5000) { ui.onAllNodesWithText("Delete").fetchSemanticsNodes().size == 1 }
        ui.onNodeWithText("Delete").performClick()
    }
    private fun store(title: String, text: String) =
        Transcripts(root).save(Session(kind = Kind.File, title = title, words = Words(text.split(' ').mapIndexed { i, w -> Word(w, i * 0.5, i * 0.5 + 0.4) })))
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
        act { open(lent("broken")) }
        see("could not be read as audio"); assertTrue(disk().isEmpty())
        act { open(lent("file")) }
        until("read") { model.session?.words?.isNotEmpty() == true }
        see("could not be read as audio"); see("The new build") // The text so far is kept.
        until("saved") { disk().single().missing != null }
    }
    @Test fun recordingCutShortIsRecovered() {
        core = FakeCore(root)
        val dir = File(root, "Recordings/${UUID.randomUUID()}")
        core.wav(File(dir, "audio.wav"), 65.0); File(dir, "open").createNewFile()
        launch()
        see("Its 1:05 of audio is safe."); act { go(Screen.History) }; see("No text yet."); act { home() }; ui.onNodeWithText("Transcribe").performClick()
        see("The new build")
        until("saved") { disk().singleOrNull()?.let { it.missing == null && !it.cut && it.audio == "Recordings/${dir.name}/audio.wav" } == true }
        assertTrue(File(dir, "audio.wav").exists()) // It never moves.
    }
    @Test fun sharedFileWaitsForTheFirstLanguage() {
        launch(installed = false)
        act { open(lent("once")) }
        see("Then this file is transcribed.")
        until("copied") { disk().any { it.audio != null } } // Before the download: it is not lent for ever.
        tap("Download 35.8 MB")
        see("The new build"); until("done") { model.mode == Mode.Idle }
        assertEquals("voice.ogg", model.session?.title)
        assertEquals("file", core.read!!.scheme)
        act { player.play(0.0) }; until("playing the copy") { model.player.time >= 0 }
    }

    // ---- nothing is lost, nothing gets stuck ----
    @Test fun fileSharedToAClosedAppIsKept() {
        launch(); repeat(200) { store("Old $it", "word ".repeat(200).trim()) }
        act { player.pause() }
        // As on a cold start: the transcripts are still being read when the file comes.
        test.runOnMainSync { app.model = AppModel(app, core, root).apply { open(lent("once")) } }; window!!.recreate()
        until("read") { model.loaded && model.mode == Mode.Idle }
        see("The new build"); assertTrue(File(root, model.session!!.audio!!).exists())
    }
    @Test fun damagedTranscriptIsSaidOnceAndKept() {
        launch(); store("Meeting", "the release")
        val bad = File(root, "Transcripts/${UUID.randomUUID()}.json").apply { writeText("{\"id\":") }
        val copy = core.wav(File(root, "Files/${UUID.randomUUID()}/audio"), 1.0) // It may belong to the damaged one.
        restart(); see("One transcript could not be read."); assertEquals(1, model.sessions.size)
        restart(); restart(); assertNull(model.notice); assertEquals(1, model.sessions.size)
        assertTrue(copy.exists()); assertEquals("{\"id\":", File(bad.path + ".bad").readText())
    }
    @Test fun recordingWhileTheListIsReadIsThereOnce() {
        val gate = kotlinx.coroutines.Job()
        launch { this.gate = gate }
        assertFalse(model.loaded)
        act { record() }; until("live") { model.mode == Mode.Live }; act { stop() }
        until("saved") { model.mode == Mode.Idle && disk().size == 1 }
        gate.complete(); until("loaded") { model.loaded }
        assertEquals(1, model.sessions.size); assertNull(model.notice)
    }
    @Test fun unreadableFolderIsNotAnEmptyOne() {
        launch()
        val (file, sound) = List(2) { UUID.randomUUID() }
        core.wav(File(root, "Files/$file/audio"), 1.0); core.wav(File(root, "Recordings/$sound/audio.wav"), 1.0)
        Transcripts(root).run {
            save(Session(id = file, kind = Kind.File, title = "Shared", audio = "Files/$file/audio"))
            save(Session(kind = Kind.Dictation, title = "Spoken", audio = "Recordings/$sound/audio.wav"))
        }
        val folder = File(root, "Transcripts").apply { setReadable(false) }
        try { restart(); assertTrue(model.sessions.isEmpty()); see("could not be read") } finally { folder.setReadable(true) }
        assertTrue(File(root, "Files/$file/audio").exists()); assertEquals(2, disk().size)
        // The same for a single file.
        val one = File(folder, "$file.json").apply { setReadable(false) }
        try { restart(); assertEquals(listOf("Spoken"), model.sessions.map { it.title }) } finally { one.setReadable(true) }
        restart(); assertEquals(setOf("Shared", "Spoken"), model.sessions.map { it.title }.toSet()); assertNull(model.notice)
        assertTrue(File(root, "Files/$file/audio").exists())
    }
    @Test fun restoredWinsOverAnOldDeletion() {
        val id = UUID.randomUUID()
        val s = Session(id = id, kind = Kind.Dictation, title = "Back", audio = "Recordings/$id/audio.wav")
        launch(); core.wav(File(root, s.audio!!), 1.0)
        // The undo could not move the file, and the text was written again later.
        Transcripts(root).run { save(s); trash(s); save(s) }
        restart(); restart()
        assertEquals("Back", model.sessions.single().title); assertTrue(File(root, s.audio).exists())
        assertFalse(File(root, "Transcripts/$id.deleted").exists())
    }
    @Test fun soundOfTwoTranscriptsGoesWithTheLast() {
        launch()
        val sound = "Recordings/${UUID.randomUUID()}/audio.wav"; core.wav(File(root, sound), 1.0)
        Transcripts(root).run { for (t in listOf("One", "Two")) save(Session(kind = Kind.Dictation, title = t, audio = sound)) }
        restart()
        act { delete(sessions.first { it.title == "One" }) }; see("deleted."); act { dismissToast() }
        until("gone") { File(root, "Transcripts").list()!!.size == 1 }; assertTrue(File(root, sound).exists())
        act { delete(sessions.single()) }; see("deleted.") // Ended before the undo was over.
        restart(); until("no sound") { !File(root, sound).exists() }
    }
    @Test fun failedStopWithoutWordsKeepsTheSound() {
        launch { stopFails = true }
        act { record() }; until("live") { model.mode == Mode.Live }; core.blind = true; act { stop() }
        until("stopped") { model.mode == Mode.Idle }; Thread.sleep(500)
        assertEquals(1, File(root, "Recordings").list()!!.size); assertEquals(1, model.sessions.size)
    }
    @Test fun twoQuickDeletionsComeBackTogether() {
        launch(); store("Shopping", "milk"); store("Meeting", "the release"); reload()
        act { open(lent("file")) }; until("transcribing") { model.mode == Mode.File }
        act { sessions.filter { it.title in setOf("Shopping", "Meeting") }.forEach { delete(it) } }
        see("Transcripts deleted."); assertTrue(disk().none { it.title in setOf("Shopping", "Meeting") })
        ui.onNodeWithText("Undo").performClick()
        until("back") { disk().map { it.title }.containsAll(listOf("Shopping", "Meeting")) }
        act { rename(sessions.first { it.title == "Meeting" }.id, "Release") }
        until("finished") { model.mode == Mode.Idle && disk().size == 3 && disk().none { it.cut } }
        assertEquals(setOf("Shopping", "Release", "voice.ogg"), disk().map { it.title }.toSet())
    }
    @Test fun endedProcessLeavesNothingBehind() {
        core = FakeCore(root)
        val shelf = Transcripts(root)
        fun sound(id: UUID, folder: String = "Recordings") = "$folder/$id/audio".let { if (folder == "Files") it else "$it.wav" }.also { core.wav(File(root, it), 10.0) }
        // Stopped, but the transcript was never written; ended while recording; deleted, and the undo still open; a copy nobody came to need.
        val (bare, half, gone, spare) = List(4) { UUID.randomUUID() }
        sound(bare)
        shelf.save(Session(at = 1, kind = Kind.Dictation, audio = sound(half), words = Words(listOf(Word("Half", 0.0, 2.0))), cut = true))
        Session(kind = Kind.Dictation, title = "Gone", audio = sound(gone)).let { shelf.save(it); shelf.trash(it) }
        sound(spare, "Files")
        File(root, "Transcripts/${UUID.randomUUID()}.part").writeText("{")
        launch()
        until("loaded") { model.loaded }
        assertEquals(2, model.sessions.size)
        assertEquals(8.0, model.sessions.last().missing!!, 0.1)
        until("clean") { !File(root, "Recordings/$gone").exists() && !File(root, "Files/$spare").exists() && File(root, "Transcripts").list()!!.all { it.endsWith(".json") } }
        repeat(2) { i ->
            see("of audio is safe."); ui.onNodeWithText("Transcribe").performClick()
            until("recovered $i") { model.mode == Mode.Idle && model.sessions.count { it.cut } == 1 - i }
        }
        until("saved") { disk().size == 2 && disk().none { it.cut || it.missing != null } }
        assertEquals(setOf("Recordings/$bare/audio.wav", "Recordings/$half/audio.wav"), disk().map { it.audio }.toSet())
    }
    @Test fun failedStopKeepsSoundAndText() {
        launch { stopFails = true }
        tap("Record"); until("words") { (model.session?.words?.size ?: 0) >= 9 }; tap("Stop recording")
        see("The end could not be written."); see("The new build"); see("The text is incomplete")
        until("saved") { disk().single().let { it.missing != null && !it.cut && File(root, it.audio!!).exists() } }
        ui.onNodeWithText("Finish the text").performClick(); until("complete") { model.mode == Mode.Idle && model.session?.missing == null }
    }
    @Test fun recordingThatEndsByItselfIsSaved() {
        launch { limit = 3.0 }
        tap("Record"); until("ended") { model.mode == Mode.Idle && model.session?.audio != null }
        see("The new build"); until("saved") { disk().single().let { !it.cut && it.audio != null } }
    }
    @Test fun cancelAlwaysEnds() {
        launch()
        act { open(lent("stall")); press() }; assertEquals(Mode.File, model.mode) // In the same breath.
        until("cancelled") { model.mode == Mode.Idle }
        act { open(lent("stall")) }; tap("Cancel transcription")
        until("cancelled", 1500) { model.mode == Mode.Idle }
        until("nothing left") { File(root, "Files").list().isNullOrEmpty() && disk().isEmpty() }
    }
    @Test fun badFilesTouchNothingElse() {
        launch()
        act { open(lent("once", "")) }; until("first") { model.mode == Mode.Idle && disk().size == 1 }
        act { open(lent("broken", "")) }; see("could not be read as audio")
        assertTrue(File(root, disk().single().audio!!).exists())
        Transcripts(root).purge(Session(kind = Kind.File, audio = "Files/"))
        Transcripts(root).purge(Session(kind = Kind.File, audio = "Files/../Transcripts/audio"))
        assertTrue(File(root, disk().single().audio!!).exists())
    }
    @Test fun endIsSaidOnlyOnOtherPages() {
        launch()
        act { open(lent("file")) }; until("read") { model.mode == Mode.Idle }; assertNull(model.toast)
        act { open(lent("file")); go(Screen.History) }; see("Transcription finished.")
    }
    @Test fun tooLargeAFileIsReadButNotKept() {
        launch()
        test.runOnMainSync { app.model = AppModel(app, core, root, largest = 100_000) }; window!!.recreate(); until("loaded") { model.loaded }
        act { open(lent("endless")) }
        until("read") { model.mode == Mode.Idle && disk().any { !it.cut } }
        assertNull(disk().single().audio); assertTrue(disk().single().words > 60)
        assertTrue(File(root, "Files").list().isNullOrEmpty())
    }
    @Test fun oldNotificationCannotEndTheNextRecording() {
        launch()
        val shown = app.getSystemService(NotificationManager::class.java)
        fun stop() = shown.activeNotifications.firstNotNullOf { n -> n.notification.actions?.firstOrNull { it.title == "Stop" } }.actionIntent
        act { record() }; until("live") { model.mode == Mode.Live && shown.activeNotifications.any { it.notification.actions?.any { a -> a.title == "Stop" } == true } }
        val old = stop()
        old.send(); until("stopped") { model.mode == Mode.Idle }
        act { record() }; until("live") { model.mode == Mode.Live }
        old.send(); Thread.sleep(1000)
        assertEquals(Mode.Live, model.mode)
    }
    @Test fun leavingWithoutTheServiceSavesTheRecording() {
        launch()
        tap("Record"); until("words") { model.guarded && (model.session?.words?.size ?: 0) >= 4 }
        app.stopService(Intent(app, RecordingService::class.java)); until("unguarded") { !model.guarded }
        assertEquals(Mode.Live, model.mode)
        test.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME)
        until("saved") { model.mode == Mode.Idle && disk().any { it.audio != null && !it.cut } }
        assertTrue(model.notice!!.text.startsWith("The recording was stopped and saved"))
    }
    @Test fun deletedStaysDeletedAfterARestart() {
        launch(); record()
        val sound = File(root, disk().single().audio!!)
        act { delete(session!!) }; see("deleted."); assertTrue(disk().isEmpty()); assertTrue(sound.exists())
        ui.onNodeWithText("Undo").performClick(); until("back") { disk().size == 1 }; assertTrue(sound.exists())
        act { delete(session!!) }; until("gone") { disk().isEmpty() }
        restart()
        assertTrue(model.sessions.isEmpty()); until("no sound") { !sound.exists() }
    }
    @Test fun unwrittenTranscriptsAreSaidAndTriedAgain() {
        launch(); store("Meeting", "the release"); restart()
        val folder = File(root, "Transcripts").apply { setWritable(false) }
        try {
            act { rename(sessions[0].id, "Release") }; see("could not be saved")
            assertEquals("Meeting", disk().single().title)
        } finally { folder.setWritable(true) }
        ui.onNodeWithText("Try again").performClick(); until("saved") { disk().single().title == "Release" && model.unsaved.isEmpty() }
    }
    @Test fun veryLongTextCanBeSharedButNotCopied() {
        launch(); store("Long", "word ".repeat(150_000).trim()); restart()
        act { show(sessions[0]) }
        tap("Copy"); see("too long to copy")
        act { share(session!!) }
        val file = File(app.cacheDir, "Shared")
        until("file") { file.listFiles().orEmpty().any { it.length() == 749_999L } }
        until("share sheet") { !model.visible || test.uiAutomation.rootInActiveWindow?.packageName != app.packageName }
        test.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK)
    }
    @Test fun growingTextKeepsItsParagraphs() {
        val all = List(1000) { i -> if (i % 230 == 229) Word("\n\n", i * 1.0, i * 1.0, true) else Word(if (i % 9 == 8) "end." else "word", i * 1.0, i + 0.5) }
        val growing = Blocks()
        var words = Words()
        for (part in all.chunked(7)) { words += part; assertEquals(blocks(words, "en"), growing.of(words, "en")) }
        assertEquals(blocks(all.take(500), "en"), growing.of(Words(all.take(500)), "en")) // After a Replace.
    }
}
