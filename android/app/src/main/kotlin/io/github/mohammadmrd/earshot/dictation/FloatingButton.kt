package io.github.mohammadmrd.earshot.dictation

import android.accessibilityservice.AccessibilityButtonController
import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.InputMethod
import android.annotation.SuppressLint
import android.content.*
import android.content.res.Configuration
import android.graphics.PixelFormat
import android.graphics.Rect
import android.os.*
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.*
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.SurroundingText
import androidx.annotation.RequiresApi
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInteropFilter
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.content.edit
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
    val old = if (node.isShowingHintText) "" else node.text ?: return false // Not told is not empty.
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
    private var hidden: Field? = null
    private var open by mutableStateOf(false)
    private val main = Handler(Looper.getMainLooper())
    private var generation = 0
    /** Where the user wants the button. Null until it has been moved. */
    private var x = 0
    private var y: Int? = null
    /** A phone on its side has a place of its own. */
    private val side get() = if (resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE) "Side" else ""
    private fun loadPosition() {
        x = options.getInt("x$side", Int.MAX_VALUE)
        y = if (options.contains("y$side")) options.getInt("y$side", 0) else null
    }
    @SuppressLint("RtlHardcoded") // Raw touch coordinates always start at the left.
    private val position = WindowManager.LayoutParams(
        WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
        WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
            WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
        PixelFormat.TRANSLUCENT,
    ).apply {
        gravity = Gravity.TOP or Gravity.LEFT
        if (Build.VERSION.SDK_INT >= 30) setFitInsetsTypes(0)
    }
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
            if (intent.action == Intent.ACTION_SCREEN_OFF) hide() else look()
        }
    }

    override fun onServiceConnected() {
        accessibilityButtonController.registerAccessibilityButtonCallback(shortcut)
        androidx.core.content.ContextCompat.registerReceiver(this, screen, IntentFilter(Intent.ACTION_SCREEN_OFF).apply {
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(Intent.ACTION_SCREEN_ON)
        }, androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED)
        loadPosition()
        look()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        if (event.eventType == AccessibilityEvent.TYPE_VIEW_FOCUSED) {
            generation++
            if (event.isPassword) return hide()
        }
        look()
    }
    override fun onInterrupt() {}
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        hide()
        loadPosition()
        look()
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
            for (wait in longArrayOf(0, 400, 1200)) main.postDelayed(::look, wait)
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
        if (!node.isVisibleToUser) node.refresh() // Android may remember it from before its window was laid out.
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
    private var missed = 0
    /** Something has changed. While dictating that is no reason for more patience: the microphone is on. */
    private fun look() { if (!key.active) missed = 0; refresh() }
    private fun refresh() {
        main.removeCallbacks(check)
        val now = focused()?.identity()
        if (now == null) {
            // A busy app may miss an answer, or lay out its window seconds after a rotation, and says nothing once it
            // has. The field is checked again before anything is inserted.
            if (++missed > 1) hide()
            if (missed < 10) main.postDelayed(check, 250L * missed)
            return
        }
        missed = 0
        if (now == hidden?.copy(generation = generation)) return
        hidden = null
        if (now != field) { // A touch goes on: the app may only now report the focus that was there before it.
            open = false
            key.interrupt()
        }
        field = now
        if (button == null) {
            bounds = available()
            val view = owners.view(this) { ButtonContent() }
            @SuppressLint("ClickableViewAccessibility") // Only observes outside touches. Compose handles clicks.
            view.setOnTouchListener { _, event ->
                if (event.action == MotionEvent.ACTION_OUTSIDE) open = false
                false
            }
            view.addOnLayoutChangeListener { _, l, t, r, b, oldL, oldT, oldR, oldB ->
                if (r - l != oldR - oldL || b - t != oldB - oldT) view.post { if (view === button) place() }
            }
            try {
                windows.addView(view, position)
                button = view
            } catch (_: WindowManager.BadTokenException) { hide() }
        } else if (y == null && button?.isLaidOut == true) place() // The keyboard may have come up since.
        // Some editors clear focus without sending TYPE_VIEW_FOCUSED.
        if (key.active || Build.VERSION.SDK_INT < 33) main.postDelayed(check, if (key.active) 250 else 900)
    }
    private fun hide() {
        main.removeCallbacks(hold)
        open = false
        main.removeCallbacks(check)
        key.interrupt()
        field = null
        button?.let { windows.removeViewImmediate(it) }
        button = null
    }

    private fun begin() {
        open = false
        val node = focused() ?: return look()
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
                if (Build.VERSION.SDK_INT >= 33 && !legacy) {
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
                // An app that answers slowly may have got more typing since [seen].
                val asked = SystemClock.uptimeMillis()
                fun slow() = SystemClock.uptimeMillis() - asked > LiveText.SLOW
                if (Build.VERSION.SDK_INT >= 33 && !legacy) {
                    if (here() == null || slow()) return false
                    val connection = inputMethod?.currentInputConnection ?: return false
                    if (delete > 0) connection.deleteSurroundingText(delete, 0)
                    connection.commitText(text, 1, null)
                    return true
                }
                // This sets the whole text, so nothing may have changed since it was read.
                return fresh()?.takeIf { !slow() && around(it, seen.before.length) == seen }?.let { replaceText(it, text, delete) } == true
            }
            override fun insert(text: String): Boolean {
                val node = (if (legacy) fresh() else here()?.takeIf { it.refresh() }) ?: return false
                // What is selected would be replaced, and nobody could tell what it was.
                if (!node.isShowingHintText && node.text?.isEmpty() != true &&
                    (node.textSelectionStart < 0 || node.textSelectionStart != node.textSelectionEnd)) return false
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

    private lateinit var bounds: Rect
    private fun available() = if (Build.VERSION.SDK_INT >= 30) {
        val metrics = windows.currentWindowMetrics
        val bars = metrics.windowInsets.getInsetsIgnoringVisibility(
            WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
        Rect(bars.left, bars.top, metrics.bounds.width() - bars.right, metrics.bounds.height() - bars.bottom)
    } else {
        val metrics = resources.displayMetrics
        Rect(0, 0, metrics.widthPixels, metrics.heightPixels)
    }

    /** A third of the way down, but above the keyboard. */
    private fun first(): Int {
        val third = resources.displayMetrics.heightPixels / 3
        if (Build.VERSION.SDK_INT < 30) return third
        val metrics = windows.currentWindowMetrics
        val keyboard = metrics.windowInsets.getInsets(WindowInsets.Type.ime()).bottom
        return minOf(third, metrics.bounds.height() - keyboard - (72 * resources.displayMetrics.density).roundToInt())
    }
    /** As close to where the user wants it as its size allows. */
    private fun place() {
        val view = button ?: return
        val y = y ?: first()
        position.x = x.coerceIn(bounds.left, maxOf(bounds.left, bounds.right - view.width))
        position.y = y.coerceIn(bounds.top, maxOf(bounds.top, bounds.bottom - view.height))
        windows.updateViewLayout(view, position)
    }
    private fun savePosition() {
        options.edit { putInt("x$side", position.x); putInt("y$side", position.y) }
    }

    private fun shift(dx: Int, dy: Int): Boolean {
        val step = (48 * resources.displayMetrics.density).roundToInt()
        x = position.x + dx * step
        y = position.y + dy * step
        place()
        savePosition()
        return true
    }

    private val slop by lazy { ViewConfiguration.get(this).scaledTouchSlop }
    private var down = Offset.Zero
    private var origin = Offset.Zero
    private var tracking = false
    private var dragging = false
    private var holding = false
    private var recording = false
    private var microphone = false
    private var dots = false
    private val hold = Runnable {
        if (!key.active) {
            holding = true
            begin()
            if (key.active) button?.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        }
    }

    // Only the first finger owns the gesture. Local coordinates move with the window.
    private fun touch(event: MotionEvent, rtl: Boolean): Boolean {
        if (!tracking && event.actionMasked != MotionEvent.ACTION_DOWN) return true
        val point = Offset(event.rawX, event.rawY)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                val view = button ?: return false
                val density = resources.displayMetrics.density
                if (open && event.y > 62 * density) return false
                val end = (if (rtl) event.x else view.width - event.x) / density
                microphone = end < 62
                dots = end in 62f..110f
                tracking = true
                recording = key.active
                down = point
                origin = Offset(position.x.toFloat(), position.y.toFloat())
                dragging = false
                holding = false
                if (microphone && !recording) main.postAtTime(hold, event.downTime + ViewConfiguration.getLongPressTimeout())
            }
            MotionEvent.ACTION_POINTER_DOWN -> return true
            MotionEvent.ACTION_POINTER_UP -> if (event.actionIndex != 0) return true
        }
        if (!holding && event.actionMasked != MotionEvent.ACTION_CANCEL) {
            val delta = point - down
            val distance = delta.getDistance()
            if (!dragging && distance > slop) {
                dragging = true
                main.removeCallbacks(hold)
            }
            if (dragging) {
                // Ease out the dead zone over the next slop, then track the finger exactly.
                val scale = ((distance - slop) / slop).coerceIn(0f, 1f)
                val target = origin + delta * scale
                x = target.x.roundToInt()
                y = target.y.roundToInt()
                place()
            }
        }
        if (event.actionMasked != MotionEvent.ACTION_DOWN && event.actionMasked != MotionEvent.ACTION_MOVE) {
            tracking = false
            main.removeCallbacks(hold)
            when {
                dragging -> savePosition()
                // Seen late, a tap can look like a hold. The times in the event tell.
                holding -> if (event.actionMasked == MotionEvent.ACTION_CANCEL || event.eventTime - event.downTime >= ViewConfiguration.getLongPressTimeout()) key.finish()
                event.actionMasked == MotionEvent.ACTION_CANCEL || recording != key.active -> Unit
                microphone -> if (recording) key.finish() else begin()
                dots -> if (recording) key.cancel() else open = !open
            }
        }
        return true
    }

    @OptIn(ExperimentalComposeUiApi::class)
    @Composable
    private fun ButtonContent() {
        val c = LocalPalette.current
        val rtl = LocalConfiguration.current.layoutDirection == View.LAYOUT_DIRECTION_RTL
        CompositionLocalProvider(LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr) {
            val height = with(androidx.compose.ui.platform.LocalDensity.current) { bounds.height().toDp() }
            Surface(Modifier.heightIn(max = height).pointerInteropFilter { touch(it, rtl) }.padding(6.dp),
                shape = androidx.compose.foundation.shape.RoundedCornerShape(32.dp), color = c.card, shadowElevation = 4.dp) {
                Column(Modifier.padding(4.dp), horizontalAlignment = Alignment.End) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (!key.active && !open) Feedback.message?.let {
                            NoticeText(it, Modifier.widthIn(max = 175.dp).padding(start = 16.dp, top = 6.dp, bottom = 6.dp))
                        }
                        if (key.active) Tool(Icons.X, "Cancel dictation", onClick = key::cancel)
                        else IconButton({ open = !open }, Modifier.size(48.dp, 52.dp).semantics {
                            stateDescription = if (open) "Expanded" else "Collapsed"
                            customActions = listOf(
                                CustomAccessibilityAction("Move left") { shift(-1, 0) },
                                CustomAccessibilityAction("Move right") { shift(1, 0) },
                                CustomAccessibilityAction("Move up") { shift(0, -1) },
                                CustomAccessibilityAction("Move down") { shift(0, 1) },
                            )
                        }) { Icon(Icons.EllipsisVertical, "Dictation options", tint = c.muted) }
                        Speak(key, small = true, begin = ::begin)
                    }
                    if (open) {
                        Column(Modifier.width(216.dp).heightIn(max = 432.dp).verticalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
                            LanguageChoices { open = false }
                            HorizontalDivider(Modifier.padding(horizontal = 16.dp))
                            DropdownMenuItem({ Text("Dictation settings") }, { open = false; settings() })
                            DropdownMenuItem({ Text("Hide for now") }, { hidden = field; hide() })
                        }
                    }
                }
            }
        }
    }
}
