package io.github.mohammadmrd.earshot.dictation

import android.inputmethodservice.InputMethodService
import android.os.Build
import android.text.InputType
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.ExtractedTextRequest
import android.view.inputmethod.InputMethodManager
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.mohammadmrd.earshot.ui.*
import kotlinx.coroutines.*

class VoiceKeyboard : InputMethodService() {
    private val owners by lazy { Owners() }
    private val key = Dictation(this)
    private var editor by mutableStateOf<EditorInfo?>(null)
    private var generation by mutableIntStateOf(0)
    private var listen = false
    private var visible by mutableStateOf(false)
    private val safe get() = editor?.let { !privateField(it.inputType) } == true

    override fun onEvaluateFullscreenMode() = false
    override fun onCreateInputView(): View {
        owners.attach(window.window!!.decorView)
        return owners.view(this) { Keyboard() }
    }

    override fun onStartInput(attribute: EditorInfo, restarting: Boolean) {
        editor = attribute
        if (!restarting || !key.follows()) {
            key.interrupt()
            generation++
        }
        super.onStartInput(attribute, restarting)
    }
    override fun onFinishInput() {
        key.interrupt()
        editor = null
        super.onFinishInput()
    }
    override fun onStartInputView(info: EditorInfo, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        if (!visible) listen = !restarting && options.getBoolean("listen", false)
        visible = true
    }
    override fun onFinishInputView(finishingInput: Boolean) {
        visible = false
        key.interrupt()
        super.onFinishInputView(finishingInput)
    }
    override fun onWindowHidden() {
        visible = false
        key.interrupt()
        super.onWindowHidden()
    }
    override fun onDestroy() {
        key.interrupt()
        owners.destroy()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun previous() {
        val manager = getSystemService(InputMethodManager::class.java)
        // Android can report success when its last subtype belongs to this same IME.
        val keyboards = manager.enabledInputMethodList.filter { method ->
            method.packageName != packageName &&
                manager.getEnabledInputMethodSubtypeList(method, true).any { it.mode == "keyboard" }
        }
        val only = keyboards.singleOrNull()
        if (only != null) return switchInputMethod(only.id)
        val changed = if (Build.VERSION.SDK_INT >= 28) switchToPreviousInputMethod()
            else manager.switchToLastInputMethod(window.window!!.attributes.token)
        if (!changed) manager.showInputMethodPicker()
    }

    private fun begin() {
        val input = editor?.inputType ?: return
        val session = generation
        if (!visible || !safe || !isInputViewShown) return
        key.begin(input and InputType.TYPE_TEXT_FLAG_MULTI_LINE != 0, spot = object : Spot {
            private val connection get() = currentInputConnection.takeIf {
                session == generation && safe && visible && isInputViewShown
            }
            override fun around(count: Int): Around? {
                val c = connection ?: return null
                if (Build.VERSION.SDK_INT >= 31) return c.getSurroundingText(count, 1, 0)?.let(::around)
                val before = c.getTextBeforeCursor(count, 0) ?: return null
                val all = c.getExtractedText(ExtractedTextRequest().apply { hintMaxChars = 1 }, 0)
                val at = all?.let { it.startOffset + minOf(it.selectionStart, it.selectionEnd) } ?: -1
                val selected = c.getSelectedText(0)?.toString() ?: if (all == null || all.selectionStart == all.selectionEnd) "" else return null
                return Around(before.toString(), selected, c.getTextAfterCursor(1, 0)?.firstOrNull(), at)
            }
            override fun write(delete: Int, text: String, seen: Around): Boolean {
                val c = connection ?: return false
                c.beginBatchEdit()
                try {
                    if (delete > 0 && !c.deleteSurroundingText(delete, 0)) return false
                    return c.commitText(text, 1)
                } finally { c.endBatchEdit() }
            }
            override fun insert(text: String): Boolean {
                val c = connection ?: return false
                // What is selected would be replaced, and nobody could tell what it was.
                val all = c.getExtractedText(ExtractedTextRequest().apply { hintMaxChars = 1 }, 0)
                if (all == null || all.selectionStart < 0 || all.selectionStart != all.selectionEnd) return false
                return c.commitText(text.atCursor(c.getTextAfterCursor(1, 0)?.firstOrNull()), 1)
            }
            override fun done() { if (options.getBoolean("return", false)) previous() }
        })
    }

    @Composable
    private fun Keyboard() {
        val c = LocalPalette.current
        val compact = LocalConfiguration.current.screenHeightDp < 480
        SideEffect {
            window.window?.let { w ->
                androidx.core.view.WindowCompat.getInsetsController(w, w.decorView).isAppearanceLightNavigationBars = !c.dark
            }
        }
        LaunchedEffect(visible, generation) {
            if (visible && listen && safe && model.ready && allowed()) {
                withFrameNanos { }
                listen = false
                begin()
            }
        }
        Column(Modifier.fillMaxWidth().background(c.background).padding(bottom = 8.dp)
            .windowInsetsPadding(WindowInsets.navigationBars.union(WindowInsets(bottom = 28.dp))),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Tool(Icons.Keyboard, "Previous keyboard") { key.interrupt(); previous() }
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                    val message = Feedback.message
                    if (message != null && !key.active) NoticeText(message)
                    else if (!safe) Text("Dictation unavailable here", style = type(14), color = c.muted)
                    else if (key.active) {
                        val status = when (key.face) {
                            Face.Starting -> "Starting…"
                            Face.Finishing -> "Finishing…"
                            else -> "Listening…"
                        }
                        if (key.preview.isBlank()) Text(status, Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                        else Text(mixed(key.preview), maxLines = 1, overflow = TextOverflow.StartEllipsis)
                    } else Language()
                }
                if (key.active) Tool(Icons.X, "Cancel dictation", onClick = key::cancel)
                else Tool(Icons.Settings, "Dictation settings") { settings() }
            }
            if (safe) {
                Box(Modifier.fillMaxWidth().height(if (compact) 96.dp else 146.dp), Alignment.Center) {
                    SoundString(key.motion, true, Modifier.fillMaxSize())
                    Speak(key, begin = ::begin)
                }
                Row(Modifier.widthIn(max = 520.dp).padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) {
                    val enabled = !key.active
                    val colors = ButtonDefaults.filledTonalButtonColors(containerColor = c.card, contentColor = c.ink)
                    val shape = RoundedCornerShape(16.dp)
                    val button = Modifier.height(48.dp)
                    FilledTonalButton({ currentInputConnection?.commitText(" ", 1) }, button.weight(2f), enabled, shape, colors) {
                        Icon(Icons.Space, "Space")
                    }
                    val repeat = Modifier.pointerInput(enabled, generation) {
                        if (enabled) coroutineScope {
                            var repeated = false
                            detectTapGestures(onPress = {
                                repeated = false
                                val job = launch {
                                    delay(400)
                                    repeated = true
                                    while (isActive) { sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL); delay(65) }
                                }
                                try { tryAwaitRelease() } finally { job.cancel() }
                            }, onTap = { if (!repeated) sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL) })
                        }
                    }
                    Box(button.weight(1f).background(if (enabled) c.card else c.secondary, shape).then(repeat).semantics {
                        role = Role.Button
                        if (!enabled) disabled()
                        onClick { if (enabled) sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL); enabled }
                    }, Alignment.Center) { Icon(Icons.Delete, "Backspace", tint = if (enabled) c.ink else c.muted) }
                    val info = editor
                    val action = info?.imeOptions?.and(EditorInfo.IME_MASK_ACTION) ?: 0
                    val label = when {
                        info?.imeOptions?.and(EditorInfo.IME_FLAG_NO_ENTER_ACTION) != 0 -> null
                        info.actionLabel != null -> info.actionLabel.toString()
                        action == EditorInfo.IME_ACTION_SEND -> "Send"
                        action == EditorInfo.IME_ACTION_NEXT -> "Next"
                        action == EditorInfo.IME_ACTION_GO -> "Go"
                        action == EditorInfo.IME_ACTION_DONE -> "Done"
                        action == EditorInfo.IME_ACTION_SEARCH -> "Search"
                        action == EditorInfo.IME_ACTION_PREVIOUS -> "Previous"
                        else -> null
                    }
                    FilledTonalButton({
                        if (label != null && info != null) currentInputConnection?.performEditorAction(
                            if (info.actionLabel != null) info.actionId else action)
                        else currentInputConnection?.commitText("\n", 1)
                    }, button.weight(1.25f), enabled, shape, contentPadding = PaddingValues(4.dp)) {
                        if (label == null) Icon(Icons.CornerDownLeft, "Enter") else Text(label, maxLines = 1)
                    }
                }
            }
        }
    }

}

@Composable
internal fun Language() {
    val model = LocalContext.current.model
    var open by remember { mutableStateOf(false) }
    TextButton({ open = true }) {
        Text(mixed(if (model.lang == "auto") "Auto-detect" else langName(model.lang)),
            Modifier.weight(1f, false), color = LocalPalette.current.ink, maxLines = 1)
        Icon(Icons.ChevronDown, null, Modifier.size(18.dp), LocalPalette.current.muted)
    }
    DropdownMenu(open, { open = false }) {
        LanguageChoices { open = false }
    }
}

@Composable
internal fun LanguageChoices(close: () -> Unit) {
    val context = LocalContext.current
    val model = context.model
    for (code in listOf("auto") + model.installed.flatMap { it.langs }.distinct()) {
        val current = code == model.lang
        DropdownMenuItem({ Text(mixed(if (code == "auto") "Auto-detect" else langName(code))) },
            { model.choose(code); close() }, Modifier.semantics { selected = current },
            trailingIcon = if (current) {{ Icon(Icons.Check, null, tint = LocalPalette.current.primary) }} else null)
    }
    DropdownMenuItem({ Text("More languages") }, {
        close()
        model.go(Screen.Languages)
        context.startActivity(android.content.Intent(context, io.github.mohammadmrd.earshot.MainActivity::class.java)
            .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
    })
}
