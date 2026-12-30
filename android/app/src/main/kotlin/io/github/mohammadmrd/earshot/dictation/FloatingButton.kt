package io.github.mohammadmrd.earshot.dictation

import android.accessibilityservice.AccessibilityButtonController
import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.InputMethod
import android.content.*
import android.content.res.Configuration
import android.graphics.PixelFormat
import android.os.*
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.*
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.SurroundingText
import androidx.annotation.RequiresApi
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import io.github.mohammadmrd.earshot.ui.*
import kotlin.math.roundToInt

@RequiresApi(31)
internal fun around(s: SurroundingText): Around? {
    val from = minOf(s.selectionStart, s.selectionEnd)
    val to = maxOf(s.selectionStart, s.selectionEnd)
    if (from < 0 || to > s.text.length) return null
    return Around(s.text.substring(0, from), s.text.substring(from, to), s.text.getOrNull(to), if (s.offset < 0) -1 else s.offset + from)
}

/** Android 8–12, where the service has no input connection. A failed action may still arrive late. */
internal fun replaceText(node: AccessibilityNodeInfo, text: String, delete: Int = 0): Boolean {
    val old = if (node.isShowingHintText) "" else node.text ?: ""
    // An empty field may not say where its cursor is.
    val start = if (old.isEmpty()) 0 else minOf(node.textSelectionStart, node.textSelectionEnd) - delete
    val end = if (old.isEmpty()) 0 else maxOf(node.textSelectionStart, node.textSelectionEnd)
    val length = old.length - (end - start) + text.length
    if (start < 0 || end > old.length || old.length >= 100_000 || length >= 100_000 ||
        (node.maxTextLength >= 0 && length > node.maxTextLength)) return false
    val changed = android.text.SpannableStringBuilder(old).replace(start, end, text)
    if (!node.performAction(ACTION_SET_TEXT, Bundle().apply {
        putCharSequence(ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, changed)
    })) return false
    node.performAction(ACTION_SET_SELECTION, Bundle().apply {
        putInt(ACTION_ARGUMENT_SELECTION_START_INT, start + text.length)
        putInt(ACTION_ARGUMENT_SELECTION_END_INT, start + text.length)
    })
    return true
}

class FloatingButton : AccessibilityService() {
    internal companion object {
        /** The tests also turn it on where they run. */
        var legacy = Build.VERSION.SDK_INT < 33
    }
    private val windows by lazy { getSystemService(WindowManager::class.java) }
    private val owners by lazy { Owners() }
    private val key = Dictation(this)
    private var button: View? = null
    private var field: Field? = null
    private val main = Handler(Looper.getMainLooper())
    private var generation = 0
    /** Where the user wants the button. */
    private var x = 0
    private var y = 0
    private val position = WindowManager.LayoutParams(
        WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
        WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
        PixelFormat.TRANSLUCENT,
    ).apply { gravity = Gravity.TOP or Gravity.LEFT }
    private val shortcut = object : AccessibilityButtonController.AccessibilityButtonCallback() {
        override fun onClicked(controller: AccessibilityButtonController) {
            if (key.active) key.finish()
            else {
                refresh()
                val view = button ?: return key.tell("Choose a text field first.")
                view.post { if (view === button) begin() }
            }
        }
    }
    private val screen = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_OFF) hide() else refresh()
        }
    }

    override fun onServiceConnected() {
        accessibilityButtonController.registerAccessibilityButtonCallback(shortcut)
        androidx.core.content.ContextCompat.registerReceiver(this, screen, IntentFilter(Intent.ACTION_SCREEN_OFF).apply {
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(Intent.ACTION_SCREEN_ON)
        }, androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED)
        x = options.getInt("x", resources.displayMetrics.widthPixels)
        y = options.getInt("y", resources.displayMetrics.heightPixels / 3)
        refresh()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        if (event.eventType == AccessibilityEvent.TYPE_VIEW_FOCUSED) {
            generation++
            if (event.isPassword) return hide()
        }
        refresh()
    }
    override fun onInterrupt() {}
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        hide()
        refresh()
    }
    override fun onDestroy() {
        hide()
        main.removeCallbacksAndMessages(null)
        try { unregisterReceiver(screen) } catch (_: IllegalArgumentException) { }
        accessibilityButtonController.unregisterAccessibilityButtonCallback(shortcut)
        owners.destroy()
        super.onDestroy()
    }

    @RequiresApi(33)
    override fun onCreateInputMethod() = object : InputMethod(this) {
        override fun onStartInput(attribute: EditorInfo, restarting: Boolean) {
            if (!restarting || !key.follows()) {
                generation++
                key.interrupt()
            }
            // The app may report its focus a moment after the editor starts.
            for (wait in longArrayOf(0, 400, 1200)) main.postDelayed({ refresh() }, wait)
        }
        override fun onFinishInput() {
            generation++
            hide()
        }
    }

    // Keep only identifiers. A node or EditorInfo can itself contain a copy of the user's text.
    private data class Field(val window: Int, val node: Int, val app: String, val unique: String?, val generation: Int)
    private fun AccessibilityNodeInfo.identity() = Field(windowId, hashCode(), packageName.toString(),
        if (Build.VERSION.SDK_INT >= 33) uniqueId else null, generation)

    private fun focused(): AccessibilityNodeInfo? {
        if (!unlocked()) return null
        val node = findFocus(FOCUS_INPUT) ?: return null
        if (!node.isEnabled || !node.isVisibleToUser ||
            node.isPassword || (node.inputType != 0 && privateField(node.inputType))) return null
        if (Build.VERSION.SDK_INT >= 33) {
            val info = inputMethod?.currentInputEditorInfo
            if (info != null && (info.packageName != node.packageName?.toString() || privateField(info.inputType))) return null
            // Compose exposes its host View here, not the virtual editor. Only the bound
            // editor of the same app can authorize insertion, never the host on its own.
            if (!node.isEditable && node.className == "android.view.View" &&
                info != null && inputMethod?.currentInputConnection != null) return node
        }
        return node.takeIf { it.isEditable && it.isFocused }
    }

    private val check = Runnable { refresh() }
    private var missed = false
    private fun refresh() {
        main.removeCallbacks(check)
        val now = focused()?.identity()
        if (now == null) {
            // A busy app may miss one answer. The field is checked again before anything is inserted.
            if (key.active && !missed) { missed = true; main.postDelayed(check, 250); return }
            return hide()
        }
        missed = false
        if (now != field) key.interrupt()
        field = now
        if (button == null) {
            val view = owners.view(this) { ButtonContent() }
            view.addOnLayoutChangeListener { _, l, t, r, b, oldL, oldT, oldR, oldB ->
                if (r - l != oldR - oldL || b - t != oldB - oldT) view.post { if (view === button) place() }
            }
            try {
                windows.addView(view, position)
                button = view
            } catch (_: WindowManager.BadTokenException) { hide() }
        }
        // Some editors clear focus without sending TYPE_VIEW_FOCUSED.
        if (key.active || Build.VERSION.SDK_INT < 33) main.postDelayed(check, if (key.active) 250 else 900)
    }
    private fun hide() {
        main.removeCallbacks(check)
        key.interrupt()
        missed = false
        field = null
        button?.let { windows.removeViewImmediate(it) }
        button = null
    }

    private fun begin() {
        val node = focused() ?: return hide()
        val target = node.identity()
        if (target != field || button?.isShown != true) return
        val multi = node.isMultiLine || (Build.VERSION.SDK_INT >= 33 &&
            (inputMethod?.currentInputEditorInfo?.inputType ?: 0) and android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE != 0)
        key.begin(multi, floating = true, spot = object : Spot {
            private fun here() = focused()?.takeIf { it.identity() == target && field == target }
            /** Android 8–12. The service is not told about text changes, so ask the app again. */
            private fun fresh() = here()?.takeIf {
                it.refresh() && it.identity() == target && it.isEditable && !it.isPassword && (it.inputType == 0 || !privateField(it.inputType))
            }
            private fun AccessibilityNodeInfo.edits() = actionList.any { it.id == ACTION_SET_TEXT }

            override fun around(count: Int): Around? {
                if (!legacy) {
                    here() ?: return null
                    return inputMethod?.currentInputConnection?.getSurroundingText(count, 1, 0)?.let(::around)
                }
                return fresh()?.let { around(it, count) }
            }
            private fun around(node: AccessibilityNodeInfo, count: Int): Around? {
                if (!node.edits()) return null
                val text = if (node.isShowingHintText) "" else node.text?.toString() ?: return null
                val from = minOf(node.textSelectionStart, node.textSelectionEnd)
                val to = maxOf(node.textSelectionStart, node.textSelectionEnd)
                if (text.isEmpty()) return Around("", "", null, 0)
                if (from < 0 || to > text.length) return null
                return Around(text.substring(maxOf(0, from - count), from), text.substring(from, to), text.getOrNull(to), from)
            }
            override fun write(delete: Int, text: String, seen: Around): Boolean {
                // This sets the whole text, so nothing may have changed since it was read.
                if (legacy) return fresh()?.takeIf { around(it, seen.before.length) == seen }?.let { replaceText(it, text, delete) } == true
                here() ?: return false
                val connection = inputMethod?.currentInputConnection ?: return false
                if (delete > 0) connection.deleteSurroundingText(delete, 0)
                connection.commitText(text, 1, null)
                return true
            }
            override fun insert(text: String): Boolean {
                val node = (if (legacy) fresh() else here()) ?: return false
                val next = if (node.isShowingHintText) null
                    else node.text?.getOrNull(maxOf(node.textSelectionStart, node.textSelectionEnd))
                return when {
                    !legacy -> write(0, text.atCursor(next), Around("", "", next))
                    node.edits() -> replaceText(node, text.atCursor(next))
                    Build.VERSION.SDK_INT < 29 -> paste(target, text.atCursor(next))
                    else -> false
                }
            }
        })
        main.removeCallbacks(check)
        main.postDelayed(check, 250)
    }

    private fun paste(target: Field, text: String): Boolean {
        val clipboard = getSystemService(ClipboardManager::class.java)
        val old = clipboard.primaryClip
        val node = focused()?.takeIf { it.identity() == target } ?: return false
        if (node.actionList.none { it.id == ACTION_PASTE }) return false
        val token = java.util.UUID.randomUUID().toString()
        clipboard.setPrimaryClip(clip(text).apply { description.extras?.putString("loan", token) })
        if (!node.performAction(ACTION_PASTE)) return false
        // Some editors read the clipboard after acknowledging the action.
        Handler(Looper.getMainLooper()).postDelayed({
            try {
                if (clipboard.primaryClipDescription?.extras?.getString("loan") == token) {
                    if (old != null) clipboard.setPrimaryClip(old)
                    else if (Build.VERSION.SDK_INT >= 28) clipboard.clearPrimaryClip()
                    else clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
                }
            } catch (_: SecurityException) { }
        }, 500)
        return true
    }

    private fun move(dx: Int, dy: Int) { x = position.x + dx; y = position.y + dy; place() }
    /** As close to where the user wants it as its size allows. A message makes it wider for a moment. */
    private fun place() {
        val view = button ?: return
        val metrics = resources.displayMetrics
        position.x = x.coerceIn(0, (metrics.widthPixels - view.width).coerceAtLeast(0))
        position.y = y.coerceIn(0, (metrics.heightPixels - view.height).coerceAtLeast(0))
        windows.updateViewLayout(view, position)
    }
    @Composable
    private fun ButtonContent() {
        val c = LocalPalette.current
        Surface(Modifier.padding(6.dp), shape = androidx.compose.foundation.shape.RoundedCornerShape(32.dp), color = c.card, shadowElevation = 4.dp) {
            Row(Modifier.padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
                if (!key.active) Feedback.message?.let {
                    NoticeText(it, Modifier.widthIn(max = 175.dp).padding(start = 16.dp, top = 6.dp, bottom = 6.dp))
                }
                if (key.active) Tool(Icons.X, "Cancel dictation", onClick = key::cancel)
                else Box(Modifier.size(36.dp, 52.dp).pointerInput(Unit) {
                    detectDragGestures(onDragEnd = {
                        options.edit().putInt("x", position.x).putInt("y", position.y).apply()
                    }) { change, delta ->
                        change.consume()
                        move(delta.x.roundToInt(), delta.y.roundToInt())
                    }
                }, Alignment.Center) { Icon(Icons.EllipsisVertical, "Move dictation button", tint = c.muted) }
                Speak(key, small = true, begin = ::begin)
            }
        }
    }
}
