package io.github.mohammadmrd.earshot.ui

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.mohammadmrd.earshot.App
import io.github.mohammadmrd.earshot.MainActivity
import java.io.File
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Taking a permission away ends the process, so these need it gone before: pm revoke <app> android.permission.RECORD_AUDIO, and POST_NOTIFICATIONS. */
@RunWith(AndroidJUnit4::class)
class DeniedTest {
    @get:Rule val ui = createEmptyComposeRule()
    private val test = InstrumentationRegistry.getInstrumentation()
    private val app = test.targetContext.applicationContext as App
    private fun has(p: String) = app.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED
    private fun see(text: String) = ui.waitUntil("shows $text", 10_000) { ui.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }
    private fun launch(use: () -> Unit) {
        val root = File(app.cacheDir, "denied-test").apply { deleteRecursively(); mkdirs() }
        test.runOnMainSync { app.model = AppModel(app, FakeCore(root), root) }
        ActivityScenario.launch(MainActivity::class.java).use { use() }
    }
    @Test fun a_microphoneDenied() {
        assumeTrue(!has(Manifest.permission.RECORD_AUDIO))
        launch {
            ui.onNodeWithContentDescription("Record").performClick()
            see("Before you record")
            test.runOnMainSync { app.model.asked(false) }
            see("Microphone access is off."); ui.onNodeWithText("Open settings").assertIsDisplayed()
            ui.onNodeWithContentDescription("Record").assertIsDisplayed()
        }
    }
    @Test fun b_notificationsDenied() {
        assumeTrue(Build.VERSION.SDK_INT >= 33 && !has(Manifest.permission.POST_NOTIFICATIONS))
        test.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        launch {
            ui.onNodeWithContentDescription("Record").performClick()
            see("Notifications are off."); ui.onNodeWithText("Turn on").assertIsDisplayed()
            ui.onNodeWithContentDescription("Stop recording").performClick()
            ui.waitUntil(10_000) { app.model.mode == Mode.Idle }
        }
    }
}
