package io.github.mohammadmrd.earshot.dictation

import android.Manifest
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.accessibility.AccessibilityManager
import android.view.inputmethod.InputMethodManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import io.github.mohammadmrd.earshot.MainActivity
import io.github.mohammadmrd.earshot.ui.*

class DictationSettings : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { EarshotTheme { SettingsPage() } }
    }

    private fun details() {
        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
    }

    @Composable
    private fun SettingsPage() {
        val c = LocalPalette.current
        var mic by remember { mutableStateOf(allowed()) }
        var keyboard by remember { mutableStateOf(false) }
        var floating by remember { mutableStateOf(false) }
        val manager = getSystemService(InputMethodManager::class.java)
        val notifications = getSystemService(android.app.NotificationManager::class.java)
        var notify by remember { mutableStateOf(notifications.areNotificationsEnabled()) }
        val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            mic = allowed()
            notify = notifications.areNotificationsEnabled()
        }
        LifecycleResumeEffect(Unit) {
            mic = allowed()
            notify = notifications.areNotificationsEnabled()
            keyboard = manager.enabledInputMethodList.any { it.serviceName == VoiceKeyboard::class.java.name }
            floating = getSystemService(AccessibilityManager::class.java)
                .getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
                .any { it.resolveInfo.serviceInfo.name == FloatingButton::class.java.name }
            onPauseOrDispose { }
        }
        Column(Modifier.fillMaxSize().background(c.background).safeDrawingPadding(),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Row(Modifier.widthIn(max = 600.dp).fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Tool(Icons.ArrowLeft, "Back") { finish() }
                Text("Dictation", style = type(22, 600))
            }
            Column(Modifier.widthIn(max = 600.dp).verticalScroll(rememberScrollState()).padding(horizontal = 18.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Text("Hold to talk, or tap to start and tap again to finish. Words appear at the cursor while you speak. Earshot never sends them or saves them in Transcripts.",
                    Modifier.padding(horizontal = 4.dp), color = c.muted)
                if (!mic) {
                    Text("Allow microphone access so Earshot can hear you while you dictate.")
                    Row {
                        Button({ permission.launch(listOfNotNull(Manifest.permission.RECORD_AUDIO,
                            if (Build.VERSION.SDK_INT >= 33) Manifest.permission.POST_NOTIFICATIONS else null).toTypedArray()) }) { Text("Allow microphone") }
                        TextButton(::details) { Text("App info") }
                    }
                }
                if (!notify) {
                    Text("Notifications are off. Allow them for an extra Stop button while using the floating key.", color = c.muted)
                    TextButton({ startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)) }) { Text("Notification settings") }
                }
                if (!model.ready) Button({
                    model.go(Screen.Languages)
                    startActivity(Intent(this@DictationSettings, MainActivity::class.java))
                    finish()
                }) { Text("Download a language") }
                Section("Voice keyboard", Icons.Keyboard, keyboard) {
                    Text("Android lets keyboards read what you type. Earshot skips password fields and reads the text around the cursor to place and correct your words.", color = c.muted)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        FilledTonalButton({ startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS)) }) {
                            Text(if (keyboard) "Manage keyboards" else "Enable keyboard")
                        }
                        if (keyboard) TextButton({ manager.showInputMethodPicker() }) { Text("Switch") }
                    }
                    Option("Listen when the keyboard opens", "listen")
                    Option("Switch back after dictating", "return")
                }
                Section("Floating button", Icons.Accessibility, floating) {
                    Text("Accessibility can read your screen. Earshot asks only for the focused field, including its text, to skip passwords and place your words. It never saves the field.", color = c.muted)
                    Text(when {
                        Build.VERSION.SDK_INT >= 33 -> "Earshot types through Android’s accessibility keyboard."
                        Build.VERSION.SDK_INT >= 29 -> "Earshot edits the whole field to insert your words at the cursor."
                        else -> "Earshot edits the whole field. If that action is unavailable, it may briefly borrow the clipboard to paste."
                    }, color = c.muted)
                    Text("Drag anywhere on the button to move it. Tap the dots for options. Tap the microphone to start or stop, or hold it until it vibrates and release to stop.", color = c.muted)
                    Text(if (Build.VERSION.SDK_INT >= 30)
                        "Assign both volume keys to Earshot in Accessibility to start and stop dictation."
                    else "Use the accessibility button in the navigation bar to dictate. Both volume keys toggle the service.", color = c.muted)
                    FilledTonalButton({ startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }) { Text("Open Accessibility") }
                    if (Build.VERSION.SDK_INT >= 33) {
                        Text("Installed outside a store? If Android blocks access, open App info, tap ⋮ and choose Allow restricted settings. Only do this if you trust the source.", color = c.muted, style = type(14))
                        TextButton(::details) { Text("App info") }
                    }
                }
                Option("Keep paragraphs in multi-line fields", "paragraphs")
                if (model.ready) Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Language", Modifier.weight(1f))
                    Language()
                }
                Text("If the field changes or the screen locks, your words go to the clipboard. Other apps may read pasted text. Dictation audio is deleted after use.", color = c.muted, style = type(14))
                Spacer(Modifier.height(16.dp))
            }
        }
    }

    @Composable
    private fun Section(name: String, icon: ImageVector, on: Boolean, content: @Composable ColumnScope.() -> Unit) {
        val c = LocalPalette.current
        Column(Modifier.fillMaxWidth().background(c.card, RoundedCornerShape(24.dp)).padding(18.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(icon, null, tint = c.string)
                Text(name, Modifier.weight(1f).padding(start = 10.dp), style = type(18, 600))
                Text(if (on) "On" else "Off", color = if (on) c.string else c.muted, style = type(14, 600))
            }
            content()
        }
    }

    @Composable
    private fun Option(label: String, name: String) {
        var checked by remember { mutableStateOf(options.getBoolean(name, false)) }
        Row(Modifier.fillMaxWidth().toggleable(checked, role = Role.Switch) {
            options.edit().putBoolean(name, it).apply()
            checked = it
        }, verticalAlignment = Alignment.CenterVertically) {
            Text(label, Modifier.weight(1f).padding(end = 10.dp))
            Switch(checked, null)
        }
    }
}
