package io.github.mohammadmrd.earshot.dictation

import android.Manifest
import android.app.UiAutomation
import android.content.ClipboardManager
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.text.InputType
import android.view.MotionEvent
import android.view.InputDevice
import android.view.accessibility.AccessibilityNodeInfo
import android.accessibilityservice.AccessibilityServiceInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.core.widget.doAfterTextChanged
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.mohammadmrd.earshot.App
import io.github.mohammadmrd.earshot.core.*
import io.github.mohammadmrd.earshot.ui.AppModel
import io.github.mohammadmrd.earshot.ui.FakeCore
import java.io.File
import java.util.UUID
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.receiveAsFlow
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Runs on an emulator. -e theme light or dark also saves screenshots. */
@RunWith(AndroidJUnit4::class)
class DictationTest {
    private val test = InstrumentationRegistry.getInstrumentation()
    private val args = InstrumentationRegistry.getArguments()
    private val app = test.targetContext.applicationContext as App
    private val ui by lazy { test.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES) }
    private val root = File(app.cacheDir, "dictation-test/${UUID.randomUUID()}")
    private val script = object : SpeechCore by FakeCore(root) {
        @Volatile var language = ""
        @Volatile var starts = 0
        @Volatile var stops = 0
        @Volatile var cancelled = 0
        @Volatile var cancelledAt = 0L
        @Volatile var busy = false
        /** In the end there were no words. */
        @Volatile var nothing = false
        @Volatile var say: (SpeechEvent) -> Unit = {}
        override suspend fun dictate(lang: String): Recording {
            language = lang
            starts++
            if (busy) throw SpeechException(Problem.MicBusy)
            return object : Recording {
                override suspend fun pause() = error("Dictation is never paused.")
                override suspend fun resume() = error("Dictation is never paused.")
                override val id = UUID.randomUUID()
                private val queue = Channel<SpeechEvent>(Channel.UNLIMITED)
                override val events = queue.receiveAsFlow()
                init {
                    say = { queue.trySend(it) }
                    queue.trySend(SpeechEvent.Started)
                    queue.trySend(SpeechEvent.Level(.14f))
                    queue.trySend(SpeechEvent.Partial(listOf(Word("Meet me by the lake", 0.0, 1.0)), emptyList()))
                }
                override suspend fun stop(): File {
                    stops++
                    if (nothing) { queue.trySend(SpeechEvent.Reset); queue.close(); return root }
                    queue.trySend(SpeechEvent.Commit(listOf(Word("Meet me", 0.0, 1.0))))
                    queue.trySend(SpeechEvent.Replace(listOf(Word("Meet me", 0.0, 1.0),
                        Word("\n", 1.0, 1.0, true), Word("by the lake", 1.0, 2.0))))
                    queue.close()
                    return root
                }
                override fun cancel() { cancelled++; cancelledAt = SystemClock.uptimeMillis(); queue.close() }
            }
        }
    }

    /** An app that answers questions about its text late, or not at all. */
    private class Odd(context: android.content.Context) : EditText(context) {
        @Volatile var wait = 0L
        /** When it was last asked. */
        @Volatile var askedAt = 0L
        private fun think() { askedAt = SystemClock.uptimeMillis(); Thread.sleep(wait) }
        @Volatile var mute = false
        override fun onCreateInputConnection(info: android.view.inputmethod.EditorInfo) = super.onCreateInputConnection(info)?.let {
            object : android.view.inputmethod.InputConnectionWrapper(it, false) {
                override fun getSurroundingText(before: Int, after: Int, flags: Int): android.view.inputmethod.SurroundingText? {
                    think()
                    return if (mute) null else super.getSurroundingText(before, after, flags)
                }
                override fun getTextBeforeCursor(n: Int, flags: Int) = if (mute) null else super.getTextBeforeCursor(n, flags)
                override fun getSelectedText(flags: Int) = if (mute) null else super.getSelectedText(flags)
            }
        }
        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) { think(); super.onInitializeAccessibilityNodeInfo(info) }
    }
    private fun shell(command: String) = ParcelFileDescriptor.AutoCloseInputStream(ui.executeShellCommand(command))
        .bufferedReader().use { it.readText().trim() }

    private fun waitFor(what: String, condition: () -> Boolean) {
        val until = SystemClock.uptimeMillis() + 18000
        while (!condition()) {
            if (SystemClock.uptimeMillis() > until) throw AssertionError("Timed out waiting for $what")
            Thread.sleep(100)
        }
    }
    private fun locate(label: String): Rect? {
        if (android.os.Build.VERSION.SDK_INT >= 33) ui.clearCache()
        fun find(node: AccessibilityNodeInfo): Rect? {
            if (node.contentDescription?.toString() == label || node.text?.toString() == label) return Rect().also { node.getBoundsInScreen(it) }
            for (i in 0 until node.childCount) find(node.getChild(i) ?: continue)?.let { return it }
            return null
        }
        for (window in ui.windows) {
            if (window.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_SYSTEM) continue
            find(window.root ?: continue)?.let { return it }
        }
        return null
    }
    private fun press(label: String, hold: Boolean = false, late: Boolean = false) {
        var bounds: Rect? = null
        waitFor(label) { bounds = locate(label); bounds != null }
        // The keyboard can still be sliding up when it first appears in the accessibility tree.
        Thread.sleep(450)
        val point = locate(label) ?: bounds!!
        if (late) android.os.Handler(android.os.Looper.getMainLooper()).post { Thread.sleep(700) }
        val down = SystemClock.uptimeMillis()
        for (action in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
            val event = MotionEvent.obtain(down, if (hold) SystemClock.uptimeMillis() else down, action, point.exactCenterX(), point.exactCenterY(), 0)
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            ui.injectInputEvent(event, true)
            event.recycle()
            if (hold && action == MotionEvent.ACTION_DOWN) Thread.sleep(700)
        }
    }
    private fun shot(name: String) {
        val theme = args.getString("theme") ?: return
        Thread.sleep(1800)
        File(app.getExternalFilesDir(null), "dictation-$name-$theme.png").outputStream().use {
            ui.takeScreenshot().compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }

    @Test fun keyboard() = run(false)
    @Test fun keyboardOptions() = run(false, options = true)
    @Test fun keyboardChanges() = run(false, true)
    @Test fun floatingChanges() = run(true, true)
    @Test fun floatingGestures() = run(true, gestures = true)
    @Test fun floatingOptions() = run(true, options = true)
    @Test fun floating() = run(true)
    @Test fun keyboardLive() = run(false, live = true)
    @Test fun floatingLive() = run(true, live = true)
    /** The way of Android 8–12: the whole field is set again. */
    @Test fun floatingLiveLegacy() {
        FloatingButton.legacy = true
        try { run(true, live = true) } finally { FloatingButton.legacy = android.os.Build.VERSION.SDK_INT < 33 }
    }

    private fun run(floating: Boolean, changes: Boolean = false, options: Boolean = false, live: Boolean = false, gestures: Boolean = false) {
        org.junit.Assume.assumeTrue("Needs an Android emulator", shell("getprop ro.kernel.qemu") == "1" ||
            shell("getprop ro.boot.qemu") == "1")
        ui.serviceInfo = ui.serviceInfo.apply {
            flags = flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
        }
        ui.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        test.runOnMainSync { Feedback.message = null; app.model = AppModel(app, script, root) }
        app.options.edit().clear().commit()
        val hardware = shell("settings get secure show_ime_with_hard_keyboard")
        val previous = shell("settings get secure default_input_method")
        val enabled = shell("settings get secure enabled_accessibility_services")
        val keyboard = "${app.packageName}/.dictation.VoiceKeyboard"
        val button = "${app.packageName}/.dictation.FloatingButton"
        try {
            shell("settings put secure show_ime_with_hard_keyboard 1")
            if (options && !floating) {
                shell("input keyevent HOME")
                Thread.sleep(700)
                app.options.edit().putBoolean("listen", true).putBoolean("return", true).commit()
            }
            if (floating) {
                shell("settings put secure enabled_accessibility_services $button")
                shell("settings put secure accessibility_enabled 1")
            } else {
                shell("ime enable $keyboard")
                shell("ime set $keyboard")
            }
            Thread.sleep(1000)
            if (!floating && args.getString("theme") != null) {
                ActivityScenario.launch(DictationSettings::class.java).use { shot("settings") }
            }
            ActivityScenario.launch(ComponentActivity::class.java).use { scene ->
                lateinit var fields: List<EditText>
                scene.onActivity { activity ->
                    val panel = LinearLayout(activity).apply {
                        orientation = LinearLayout.VERTICAL
                        setPadding(48, 160, 48, 0)
                        setBackgroundColor(if (args.getString("theme") == "dark") 0xff14231f.toInt() else 0xfff5f8f6.toInt())
                    }
                    val ink = if (args.getString("theme") == "dark") 0xffeff6f1.toInt() else 0xff122a24.toInt()
                    panel.addView(TextView(activity).apply { text = "New message"; textSize = 26f; setTextColor(ink) })
                    fields = listOf("Subject", "Message", "Password").mapIndexed { index, name ->
                        EditText(activity).apply {
                            id = android.view.View.generateViewId()
                            hint = name
                            setHintTextColor(if (args.getString("theme") == "dark") 0xff93b3ad.toInt() else 0xff4a6561.toInt())
                            setTextColor(ink)
                            inputType = InputType.TYPE_CLASS_TEXT or when (index) {
                                1 -> InputType.TYPE_TEXT_FLAG_MULTI_LINE
                                2 -> InputType.TYPE_TEXT_VARIATION_PASSWORD
                                else -> 0
                            }
                            if (index == 1) minLines = 3
                            panel.addView(this)
                        }
                    }
                    androidx.core.view.WindowCompat.getInsetsController(activity.window, panel).isAppearanceLightStatusBars = args.getString("theme") != "dark"
                    activity.setContentView(panel)
                }
                fun focus(index: Int, text: String = "", start: Int = 0, end: Int = start) {
                    scene.onActivity { activity ->
                        fields[index].apply {
                            requestFocus()
                            if (this.text.toString() != text) setText(text)
                            setSelection(start, end)
                            post { activity.getSystemService(InputMethodManager::class.java).showSoftInput(this, 0) }
                        }
                    }
                    Thread.sleep(700)
                }
                fun value(index: Int): String {
                    var text = ""
                    scene.onActivity { text = fields[index].text.toString() }
                    return text
                }
                fun start() {
                    val count = script.starts
                    press("Dictate")
                    waitFor("recording") { script.starts > count }
                }
                fun finish() { press("Stop dictation") }
                fun copied(expected: String = "Meet me by the lake") {
                    waitFor("copied text") {
                        app.getSystemService(ClipboardManager::class.java).primaryClip?.getItemAt(0)?.text?.toString() == expected
                    }
                }
                fun odd(text: String, start: Int, end: Int): Odd {
                    lateinit var field: Odd
                    scene.onActivity { activity ->
                        field = Odd(activity).apply { setText(text); setPadding(48, 300, 48, 48) }
                        activity.setContentView(field)
                        field.requestFocus(); field.setSelection(start, end)
                        field.post { activity.getSystemService(InputMethodManager::class.java).showSoftInput(field, 0) }
                    }
                    Thread.sleep(1000)
                    return field
                }
                fun Odd.now(): String { var t = ""; scene.onActivity { t = this.text.toString() }; return t }
                if (live) {
                    fun words(vararg w: String) = w.mapIndexed { i, it -> Word(it, i.toDouble(), i + 1.0) }
                    focus(0, "Hi there!", 3, 8)
                    start()
                    waitFor("first words") { value(0) == "Hi Meet me by the lake!" }
                    script.say(SpeechEvent.Partial(words("Meet", "me", "by", "the"), words("late", "show")))
                    waitFor("correction") { value(0) == "Hi Meet me by the late show!" }
                    script.say(SpeechEvent.Partial(words("سلام،", "می‌آیم"), emptyList()))
                    waitFor("Persian") { value(0) == "Hi سلام، می‌آیم!" }
                    press("Cancel dictation")
                    waitFor("selection back") { value(0) == "Hi there!" }

                    focus(1)
                    start()
                    waitFor("words") { value(1) == "Meet me by the lake" }
                    // The user types on, in the middle of a dictation.
                    var typed = 0L
                    val changes = mutableListOf<Pair<Long, String>>()
                    scene.onActivity {
                        fields[1].append(", ok?")
                        typed = SystemClock.uptimeMillis()
                        fields[1].doAfterTextChanged { changes += SystemClock.uptimeMillis() to it.toString() }
                    }
                    script.say(SpeechEvent.Partial(words("Meet me by the lake", "tonight"), emptyList()))
                    waitFor("the next words") { value(1) == "Meet me by the lake, ok? tonight" }
                    // Measured in the field, because a busy emulator can look here too late.
                    scene.onActivity {
                        assertEquals(listOf("Meet me by the lake, ok? tonight"), changes.map { it.second }.distinct())
                        assertTrue("${changes[0].first - typed} ms", changes[0].first - typed >= LiveText.PAUSE)
                    }
                    press("Cancel dictation")
                    waitFor("only the last words go") { value(1) == "Meet me by the lake, ok?" }

                    // A field that restarts its connection keeps the dictation; one that takes only a part loses nothing.
                    focus(0)
                    start()
                    waitFor("before the restart") { value(0) == "Meet me by the lake" }
                    val stops = script.stops
                    scene.onActivity { it.getSystemService(InputMethodManager::class.java).restartInput(fields[0]) }
                    Thread.sleep(600)
                    assertEquals(stops, script.stops)
                    finish()
                    waitFor("after the restart") { value(0) == "Meet me by the lake " }
                    scene.onActivity { fields[0].filters = arrayOf(android.text.InputFilter.LengthFilter(9)) }
                    app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip("before the short field"))
                    focus(0)
                    start(); finish()
                    copied()

                    // What was selected is not lost when it cannot be put back.
                    scene.onActivity { fields[0].filters = arrayOf() }
                    focus(0, "Hi there!", 3, 8)
                    script.nothing = true
                    start()
                    waitFor("words over the selection") { value(0) == "Hi Meet me by the lake!" }
                    focus(2)
                    copied("there")
                    script.nothing = false
                    val slow = odd("Hi there!", 3, 8)
                    app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip("before the slow field"))
                    start()
                    waitFor("words in the slow field") { slow.now() == "Hi Meet me by the lake!" }
                    slow.wait = 700
                    script.cancelledAt = 0
                    press("Cancel dictation")
                    copied("there")
                    // The microphone is closed before the app is asked about its text.
                    val asked = slow.askedAt
                    waitFor("no recording") { script.cancelledAt > 0 }
                    assertTrue("${script.cancelledAt - asked} ms late", script.cancelledAt <= asked)
                    slow.wait = 0
                    return@use
                }
                if (gestures) {
                    focus(0)
                    // The first keyboard after a start takes seconds, and then connects to the field again.
                    waitFor("keyboard") { ui.windows.any { it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_INPUT_METHOD } }
                    val dots = "Dictation options"
                    fun gesture(label: String, dx: Int, slow: Boolean = false, hold: Boolean = false) {
                        waitFor(label) { locate(label) != null }
                        Thread.sleep(350)
                        val point = requireNotNull(locate(label))
                        val down = SystemClock.uptimeMillis()
                        fun send(action: Int, offset: Int) {
                            val event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action,
                                point.exactCenterX() + offset, point.exactCenterY(), 0)
                            event.source = InputDevice.SOURCE_TOUCHSCREEN
                            assertTrue(ui.injectInputEvent(event, false))
                            event.recycle()
                        }
                        send(MotionEvent.ACTION_DOWN, 0)
                        if (hold) waitFor("hold to talk") { script.starts == 3 }
                        if (slow) Thread.sleep(100)
                        for (i in 1..6) {
                            send(MotionEvent.ACTION_MOVE, dx * i / 6)
                            if (slow) Thread.sleep(65)
                        }
                        if (slow) Thread.sleep(350)
                        if (hold) {
                            waitFor("stop button") { locate("Stop dictation") != null }
                            assertEquals(2, script.stops)
                            assertEquals(point.centerX(), requireNotNull(locate("Stop dictation")).centerX())
                        }
                        send(MotionEvent.ACTION_UP, dx)
                        if (kotlin.math.abs(dx) > 10 && !hold) {
                            waitFor("drag $label") { locate(label)?.centerX() == point.centerX() + dx }
                            assertNull(locate("Auto-detect"))
                        }
                    }
                    val step = app.resources.displayMetrics.widthPixels / 5
                    for (label in listOf("Dictate", dots)) {
                        gesture(label, -step, slow = true)
                        gesture(label, step)
                    }
                    assertEquals(0, script.starts)
                    gesture("Dictate", 3)
                    waitFor("tap") { script.starts == 1 }
                    for (label in listOf("Stop dictation", "Cancel dictation")) {
                        gesture(label, -step, slow = true)
                        gesture(label, step)
                    }
                    assertEquals(0, script.stops)
                    assertEquals(0, script.cancelled)
                    finish()
                    waitFor("stop") { script.stops == 1 }
                    // On a slow phone the touch is seen long after it was made. It is a tap all the same.
                    press("Dictate", late = true)
                    waitFor("late tap") { script.starts == 2 }
                    finish()
                    waitFor("stop") { script.stops == 2 }
                    gesture("Dictate", -step, hold = true)
                    waitFor("release") { script.stops == 3 }

                    // After a rotation an app may take seconds to lay out its window, and says nothing when it has.
                    waitFor("button") { locate("Dictate") != null }
                    scene.onActivity { fields[1].alpha = 0f }
                    focus(1)
                    waitFor("no button without a field") { locate("Dictate") == null }
                    Thread.sleep(1500)
                    scene.onActivity { fields[1].alpha = 1f }
                    waitFor("button again") { locate("Dictate") != null }

                    // Many changes on the screen must not keep the microphone on when the field is gone.
                    start()
                    waitFor("stop button") { locate("Stop dictation") != null }
                    val stops = script.stops
                    waitFor("end without a field") {
                        scene.onActivity {
                            fields[1].alpha = 0f
                            it.window.decorView.sendAccessibilityEvent(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)
                        }
                        script.stops > stops
                    }
                    return@use
                }
                if (floating && options) {
                    focus(0, "Hi, !", 4)
                    val dots = "Dictation options"
                    fun menu() {
                        press(dots)
                        waitFor("options") { locate("Auto-detect") != null }
                    }
                    fun closed() = waitFor("closed menu") { locate("Auto-detect") == null }
                    menu()
                    shot("menu-right")
                    scene.onActivity {
                        assertTrue(fields[0].hasWindowFocus() && fields[0].hasFocus())
                        assertEquals(4, fields[0].selectionStart)
                        assertEquals(4, fields[0].selectionEnd)
                    }
                    press("English")
                    closed()
                    start()
                    assertEquals("en", script.language)
                    finish()
                    waitFor("insertion at cursor") { value(0) == "Hi, Meet me by the lake!" }
                    waitFor("dots") { locate(dots) != null }
                    val before = requireNotNull(locate(dots))
                    shell("input swipe ${before.centerX()} ${before.centerY()} 1 1 500")
                    waitFor("move to top left") { locate(dots)?.let { it.left < before.left && it.top < before.top } == true }
                    assertNull(locate("Auto-detect"))
                    menu()
                    shot("menu-left")
                    press(dots)
                    closed()
                    menu()
                    shell("input tap ${before.centerX()} ${before.centerY()}")
                    closed()
                    menu()
                    press("Hide for now")
                    closed()
                    scene.onActivity { it.getSystemService(InputMethodManager::class.java).restartInput(fields[0]) }
                    Thread.sleep(1600)
                    assertNull(locate(dots))
                    focus(1)
                    menu()
                    start()
                    closed()
                    finish()
                    waitFor("dictation after hiding") { value(1) == "Meet me by the lake " }
                    return@use
                }
                if (options) {
                    focus(0)
                    waitFor("automatic start") { script.starts == 1 }
                    finish()
                    waitFor("automatic insertion") { value(0) == "Meet me by the lake " }
                    waitFor("previous keyboard") { shell("settings get secure default_input_method") == previous }
                    app.options.edit().clear().commit()
                    shell("ime set $keyboard")
                    Thread.sleep(800)
                    focus(0)
                    start()
                    shell("ime set $previous")
                    copied()
                    // Words that were written before the switch stay.
                    assertTrue(value(0), "Meet me by the lake".startsWith(value(0).trim()))
                    shell("ime set $keyboard")
                    Thread.sleep(800)
                    focus(0)
                    app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip("before rotation"))
                    start()
                    try {
                        ui.setRotation(UiAutomation.ROTATION_FREEZE_90)
                        waitFor("rotation") { script.stops == 3 }
                        copied()
                    } finally {
                        ui.setRotation(UiAutomation.ROTATION_FREEZE_0)
                        ui.setRotation(UiAutomation.ROTATION_UNFREEZE)
                    }
                    return@use
                }
                if (changes) {
                    focus(0, "ab", 1)
                    if (floating) {
                        scene.onActivity { fields[0].filters = arrayOf(android.text.InputFilter.LengthFilter(4)) }
                        fun field() = requireNotNull(ui.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)).apply { refresh() }
                        assertFalse(replaceText(field(), "long"))
                        assertEquals("ab", value(0))
                        assertTrue(replaceText(field(), "x"))
                        waitFor("legacy insertion") { value(0) == "axb" }
                        // A field that does not tell its text is not an empty one.
                        scene.onActivity {
                            fields[0].accessibilityDelegate = object : android.view.View.AccessibilityDelegate() {
                                override fun onInitializeAccessibilityNodeInfo(host: android.view.View, info: AccessibilityNodeInfo) {
                                    super.onInitializeAccessibilityNodeInfo(host, info)
                                    info.text = null; info.isShowingHintText = false
                                }
                            }
                        }
                        assertFalse(replaceText(field(), "y"))
                        assertEquals("axb", value(0))
                    }
                    val compose = mutableStateOf("")
                    scene.onActivity { activity ->
                        activity.setContent {
                            val focus = remember { FocusRequester() }
                            BasicTextField(compose.value, { compose.value = it }, Modifier.fillMaxWidth().padding(40.dp).focusRequester(focus))
                            LaunchedEffect(Unit) { focus.requestFocus() }
                        }
                    }
                    Thread.sleep(1100)
                    start(); finish()
                    waitFor("Compose text") { compose.value == "Meet me by the lake " }
                    test.runOnMainSync { app.model.visible = true; app.model.record() }
                    try {
                        waitFor("app microphone") { app.model.mode == io.github.mohammadmrd.earshot.ui.Mode.Live }
                        press("Dictate")
                        waitFor("app busy notice") { locate("Microphone in use. Stop recording in Earshot first.") != null }
                        assertEquals(1, script.starts)
                    } finally { test.runOnMainSync { app.model.stop() } }
                    waitFor("app finished") { !app.model.recordingNow }
                    start()
                    waitFor("live Compose text") { compose.value == "Meet me by the lake Meet me by the lake" }
                    app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip("before app switch"))
                    shell("am start -a android.settings.SETTINGS")
                    waitFor("app switch") { script.stops == 2 }
                    app.getSystemService(android.app.ActivityManager::class.java).appTasks.first().moveToFront()
                    copied()
                    assertEquals("Meet me by the lake Meet me by the lake", compose.value)

                    // Nobody can tell what is selected here, so nothing may be written over it.
                    val mute = odd("one two", 7, 7)
                    mute.mute = true
                    scene.onActivity { it.getSystemService(InputMethodManager::class.java).restartInput(mute) }
                    app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip("before the mute field"))
                    start()
                    scene.onActivity { mute.setSelection(4, 7) }
                    finish()
                    copied()
                    assertEquals("one two", mute.now())
                    scene.onActivity { mute.setSelection(7) }
                    start(); finish()
                    waitFor("text at a bare cursor") { mute.now() == "one twoMeet me by the lake " }
                    return@use
                }
                focus(0, "Hi, !", 4)
                if (floating) { waitFor("button") { locate("Dictate") != null }; shot("floating") }
                start()
                if (!floating) shot("keyboard")
                finish()
                waitFor("insertion at cursor") { value(0) == "Hi, Meet me by the lake!" }
                focus(1, "A day away", 2, 5)
                press("Dictate", hold = true)
                waitFor("replacement") { value(1) == "A Meet me by the lake away" }
                app.options.edit().putBoolean("paragraphs", true).commit()
                focus(1)
                start(); finish()
                waitFor("paragraphs") { value(1) == "Meet me\nby the lake " }
                start()
                focus(2)
                copied("Meet me\nby the lake")
                assertEquals("", value(2))
                assertNull(locate("Dictate"))
                focus(0)
                start()
                press("Cancel dictation")
                waitFor("cancel") { script.cancelled > 0 }
                waitFor("words taken back") { value(0) == "" }
                script.busy = true
                start()
                waitFor("busy") { locate("Dictate") != null }
                assertEquals("", value(0))
                waitFor("busy notice") { locate("Microphone in use. Stop the other recording and try again.") != null }
                script.busy = false
                app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip("before focus"))
                start()
                waitFor("words before the focus moves") { value(0) == "Meet me by the lake" }
                focus(1)
                copied()
                assertEquals("Meet me by the lake", value(0))
                assertEquals("", value(1))
                app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip("before lock"))
                focus(0)
                start()
                waitFor("words before the lock") { value(0) == "Meet me by the lake" }
                val stops = script.stops
                try {
                    shell("input keyevent KEYCODE_SLEEP")
                    waitFor("screen lock") { script.stops > stops }
                } finally {
                    shell("input keyevent KEYCODE_WAKEUP")
                    shell("wm dismiss-keyguard")
                }
                copied()
                assertEquals("Meet me by the lake", value(0))
                assertEquals(8, script.starts)
                assertEquals(6, script.stops)
                assertEquals(1, script.cancelled)
                assertTrue(app.model.sessions.isEmpty())
            }
        } finally {
            if (hardware == "null") shell("settings delete secure show_ime_with_hard_keyboard")
            else shell("settings put secure show_ime_with_hard_keyboard $hardware")
            if (floating) {
                if (enabled == "null") shell("settings delete secure enabled_accessibility_services")
                else shell("settings put secure enabled_accessibility_services $enabled")
            }
            else {
                shell("ime set $previous")
                shell("ime disable $keyboard")
            }
            app.options.edit().clear().commit()
        }
    }
}
