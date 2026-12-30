package io.github.mohammadmrd.earshot.dictation

import android.content.Context
import android.view.View
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.unit.dp
import androidx.lifecycle.*
import androidx.savedstate.*
import io.github.mohammadmrd.earshot.ui.*

/** Compose windows outside an Activity need their own owners. */
internal class Owners : LifecycleOwner, SavedStateRegistryOwner, ViewModelStoreOwner {
    override val lifecycle = LifecycleRegistry(this)
    override val viewModelStore = ViewModelStore()
    private val saved = SavedStateRegistryController.create(this)
    override val savedStateRegistry get() = saved.savedStateRegistry
    init {
        saved.performRestore(null)
        lifecycle.currentState = Lifecycle.State.RESUMED
    }
    fun attach(view: View) {
        view.setViewTreeLifecycleOwner(this)
        view.setViewTreeViewModelStoreOwner(this)
        view.setViewTreeSavedStateRegistryOwner(this)
    }
    fun view(context: Context, content: @Composable () -> Unit) = ComposeView(context).also {
        attach(it)
        it.setContent { EarshotTheme { content() } }
    }
    fun destroy() {
        lifecycle.currentState = Lifecycle.State.DESTROYED
        viewModelStore.clear()
    }
}

@Composable
internal fun Speak(key: Dictation, small: Boolean = false, begin: () -> Unit) {
    val start by rememberUpdatedState(begin)
    val label = when (key.face) {
        Face.Starting -> "Starting, tap to stop"
        Face.Stop -> "Stop dictation"
        Face.Finishing -> "Finishing dictation"
        else -> "Dictate"
    }
    val touch = if (small) Modifier.size(52.dp) else Modifier.pointerInput(key) {
        awaitEachGesture {
            val down = awaitFirstDown(false, PointerEventPass.Initial)
            down.consume()
            val started = !key.active
            if (started) start() else key.finish()
            var up = false
            try {
                while (true) {
                    val change = awaitPointerEvent(PointerEventPass.Initial).changes.firstOrNull { it.id == down.id } ?: break
                    if (change.isConsumed) break
                    change.consume()
                    if (!change.pressed) {
                        up = true
                        if (started && change.uptimeMillis - down.uptimeMillis >= 350) key.finish()
                        break
                    }
                }
            } finally {
                if (started && !up) key.finish()
            }
        }
    }
    RecordKey(key.face, label, touch) { if (key.active) key.finish() else start() }
}
