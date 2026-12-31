package io.github.mohammadmrd.earshot.ui

import android.Manifest
import android.content.Intent
import android.provider.Settings
import android.os.Build
import android.os.SystemClock
import androidx.activity.compose.PredictiveBackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionLayout
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedIconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation3.runtime.NavEntry
import androidx.navigation3.ui.LocalNavAnimatedContentScope
import androidx.navigation3.ui.NavDisplay
import androidx.core.app.NotificationManagerCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import java.util.UUID
import io.github.mohammadmrd.earshot.RecordingService
import kotlin.math.min
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@OptIn(ExperimentalSharedTransitionApi::class)
private val LocalShared = compositionLocalOf<SharedTransitionScope?> { null }
/** A transcript's name moves between its row in the list and the open transcript. */
@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
fun Modifier.sharedName(s: Session): Modifier {
    val scope = LocalShared.current ?: return this
    val on = LocalNavAnimatedContentScope.current
    return with(scope) { this@sharedName.sharedElement(rememberSharedContentState(s.id), on, boundsTransform = { _, _ -> Springs.sink() }) }
}

/** The system's file pickers. Registered once at the root, so that an answer finds its way back whatever became of the screen that asked. */
class Pickers(val open: () -> Unit, val save: (Session, Boolean) -> Unit)
val LocalPickers = staticCompositionLocalOf<Pickers> { error("Only inside Root") }
@Composable
private fun pickers(app: AppModel): Pickers {
    var id by rememberSaveable { mutableStateOf("") }
    val open = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { if (it != null) app.open(it) }
    val text = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { if (it != null) app.export(UUID.fromString(id), it, sound = false) }
    val sound = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("audio/x-wav")) { if (it != null) app.export(UUID.fromString(id), it, sound = true) }
    return remember(app) {
        Pickers({ open.launch(arrayOf("audio/*", "video/*", "application/ogg")) }) { s, wav -> id = s.id.toString(); if (wav) sound.launch("${s.fileName}.wav") else text.launch("${s.fileName}.txt") }
    }
}

@Composable
fun Root(app: AppModel) = CompositionLocalProvider(LocalPickers provides pickers(app)) { Window(app) }

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
private fun Window(app: AppModel) {
    val c = LocalPalette.current
    val haptics = LocalHapticFeedback.current
    LaunchedEffect(app) {
        var was = app.mode to app.ready
        androidx.compose.runtime.snapshotFlow { app.mode to app.ready }.collect { now ->
            if (now.first != was.first) when {
                now.first == Mode.Live -> haptics.performHapticFeedback(HapticFeedbackType.ToggleOn)
                now.first == Mode.Stopping || now.first == Mode.Pausing -> haptics.performHapticFeedback(HapticFeedbackType.ToggleOff)
                now.first == Mode.Idle && app.done -> haptics.performHapticFeedback(HapticFeedbackType.Confirm)
            } else if (now.second && !was.second) haptics.performHapticFeedback(HapticFeedbackType.Confirm)
            was = now
        }
    }
    LaunchedEffect(app.notice) { if (app.notice?.bad == true) haptics.performHapticFeedback(HapticFeedbackType.Reject) }
    BoxWithConstraints(Modifier.fillMaxSize().background(c.background)) {
        // List and transcript side by side.
        val panes = maxWidth >= 840.dp && maxHeight >= 480.dp
        SharedTransitionLayout {
            CompositionLocalProvider(LocalShared provides if (panes) null else this) {
                NavDisplay(
                    app.screens, onBack = app::back, sharedTransitionScope = this,
                    transitionSpec = { slideInHorizontally(Springs.sink()) { it / 6 } + fadeIn(tween(220)) togetherWith slideOutHorizontally(Springs.sink()) { -it / 10 } + fadeOut(tween(140)) },
                    popTransitionSpec = { slideInHorizontally(Springs.sink()) { -it / 10 } + fadeIn(tween(220)) togetherWith slideOutHorizontally(Springs.sink()) { it / 6 } + fadeOut(tween(140)) },
                    predictivePopTransitionSpec = { fadeIn(tween(300)) + scaleIn(initialScale = 0.96f) togetherWith scaleOut(targetScale = 0.88f) + slideOutHorizontally { it / 5 } + fadeOut(tween(260, 120)) },
                    entryProvider = { screen ->
                        NavEntry(screen) {
                            Box(Modifier.fillMaxSize().background(c.background)) {
                                when (screen) {
                                    Screen.Main -> Main(app, panes)
                                    Screen.History -> History(app, onBack = app::back)
                                    Screen.Settings -> Settings(app)
                                    Screen.Languages -> Languages(app)
                                    Screen.About -> About(app)
                                    Screen.Licences -> Licences(app)
                                }
                            }
                        }
                    },
                )
            }
        }
        val main = app.screens.last() == Screen.Main
        val low = main && maxHeight >= 480.dp
        // Below the key there is room for one line of ordinary size, and none at all under a transcript.
        val above = if (!low || app.session == null && LocalDensity.current.fontScale <= 1.3f) 16.dp else if (app.session == null) 196.dp + maxHeight * 0.09f else 196.dp
        Toasts(app, Modifier.align(if (main && !low && maxWidth > maxHeight) Alignment.BottomEnd else Alignment.BottomCenter).windowInsetsPadding(WindowInsets.safeDrawing).padding(start = if (panes && low) 340.dp else 0.dp, bottom = above))
    }
    if (app.asking) Primer(app)
}

@Composable
private fun Main(app: AppModel, panes: Boolean) {
    val c = LocalPalette.current
    Row(Modifier.fillMaxSize()) {
        if (panes) Box(Modifier.width(340.dp).fillMaxHeight().background(c.card)) { History(app, onBack = null) }
        BoxWithConstraints(Modifier.weight(1f).fillMaxHeight()) {
            val h = maxHeight
            val w = maxWidth
            val blank = app.session == null
            val side = WindowInsets.safeDrawing.let { if (panes) it.only(WindowInsetsSides.Vertical + WindowInsetsSides.End) else it }
            if (h < 480.dp && w > h) Row(Modifier.fillMaxSize().windowInsetsPadding(side)) { // A phone on its side.
                Top(app, panes, Modifier.weight(1f))
                Column(Modifier.width(min(340f, w.value * 0.42f).dp).fillMaxHeight(), Arrangement.Center) { Dock(app) }
            } else Column(Modifier.fillMaxSize().windowInsetsPadding(side)) {
                // The dock is measured first: Stop has its place whatever else there is to say.
                Top(app, panes, Modifier.weight(1f))
                Dock(app, h < 420.dp)
                // The dock sinks to the edge when text arrives.
                Spacer(Modifier.height(animateDpAsState(if (blank) h * 0.09f else 0.dp, Springs.sink(), label = "sink").value.coerceAtLeast(0.dp)))
            }
        }
    }
}

@Composable
private fun Top(app: AppModel, panes: Boolean, modifier: Modifier) = BoxWithConstraints(modifier) {
    val most = maxHeight * 0.5f
    Column {
        Header(app, panes)
        Box(Modifier.heightIn(max = most).verticalScroll(rememberScrollState())) { Notices(app) }
        Content(app, Modifier.weight(1f))
    }
}

@Composable
fun Tool(icon: ImageVector, label: String, enabled: Boolean = true, tint: Color = LocalPalette.current.muted, onClick: () -> Unit) =
    IconButton(onClick, enabled = enabled) { Icon(icon, label, Modifier.size(22.dp), if (enabled) tint else tint.copy(alpha = 0.4f)) }

@Composable
private fun Header(app: AppModel, panes: Boolean) {
    val c = LocalPalette.current
    val status = when {
        app.mode == Mode.Pausing -> "Pausing"
        app.mode == Mode.Paused -> "Paused"
        app.mode == Mode.Resuming -> "Resuming"
        app.behind >= 5 -> "Writing ${clock(app.behind)} behind"
        app.mode == Mode.Starting -> "Starting"
        app.mode == Mode.Live -> "Recording"
        app.mode == Mode.Stopping -> "Finishing the text"
        app.mode == Mode.File -> "Transcribing"
        app.ready -> "Ready"
        else -> "Needs a language"
    }
    Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 6.dp).heightIn(min = 64.dp), verticalAlignment = Alignment.CenterVertically) {
        Mark(Modifier.size(32.dp))
        Column(Modifier.weight(1f).padding(start = 12.dp)) {
            Text("Earshot", Modifier.semantics { heading() }, style = type(18, 600, 1.2), maxLines = 1)
            AnimatedContent(status, transitionSpec = { fadeIn(tween(200)) togetherWith fadeOut(tween(100)) }, label = "status") { Text(it, style = type(13, line = 1.25, digits = true), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
        if (!panes) Tool(Icons.History, "Transcripts") { app.go(Screen.History) }
        Tool(Icons.Settings, "Settings") { app.go(Screen.Settings) }
    }
}

@Composable
private fun Content(app: AppModel, modifier: Modifier) {
    val c = LocalPalette.current
    // Back closes the transcript, and shows on the way what it is about to do.
    val back = remember(app.session?.id) { Animatable(0f) }
    PredictiveBackHandler(app.session != null && app.mode == Mode.Idle && app.screens.size == 1) { events ->
        val id = app.session?.id
        try { events.collect { back.snapTo(it.progress) }; if (app.session?.id == id) app.show(null) } catch (e: CancellationException) { back.animateTo(0f, Springs.key()); throw e }
    }
    AnimatedContent(app.session?.id, modifier.fillMaxWidth(), {
        fadeIn(tween(260, 60)) + slideInVertically(Springs.sink()) { it / 14 } togetherWith fadeOut(tween(160))
    }, label = "content") { id ->
        // What fades out stays as it was.
        val kept = remember { arrayOfNulls<Session>(1) }
        val away = remember { back }
        val here = app.session?.id == id
        if (here) kept[0] = app.session
        val s = kept[0]
        val live = here && app.live
        if (s == null) Opening(app)
        else Column(Modifier.fillMaxSize().graphicsLayer { alpha = 1 - away.value * 0.6f; translationY = away.value * 40.dp.toPx(); scaleX = 1 - away.value * 0.05f; scaleY = scaleX }) {
            SessionBar(app, s, live)
            if (s.missing != null && !live) Row(
                Modifier.padding(horizontal = 12.dp, vertical = 4.dp).align(Alignment.CenterHorizontally).widthIn(max = 712.dp).background(c.secondary, RoundedCornerShape(20.dp)).padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 6.dp),
                Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
            ) {
                Text(if (s.kind == Kind.File) "The text is incomplete. " + if (s.audio == null) "Open the file again to read all of it." else "The file was not read to its end." else "The text is incomplete: ${clock(s.missing.coerceAtLeast(1.0))} of sound was not written yet. The recording is safe.", Modifier.weight(1f), style = type(14))
                if (s.audio != null) Button(app::finishText, enabled = app.ready) { Text("Finish the text", textAlign = TextAlign.Center) }
            }
            Box(Modifier.weight(1f)) {
                if (s.words.isEmpty() && !live) { if (s.missing == null) Text("No speech recognized.", Modifier.fillMaxWidth().padding(24.dp), c.muted, style = type(17), textAlign = TextAlign.Center) }
                else TranscriptText(app, s, live)
                Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(36.dp).background(Brush.verticalGradient(listOf(c.background.copy(alpha = 0f), c.background))))
            }
        }
    }
}

/** Before there is any text: the language on offer, or an invitation to speak. */
@Composable
private fun Opening(app: AppModel) {
    val c = LocalPalette.current
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val w = maxWidth.value
        val h = maxHeight.value
        val scale = LocalDensity.current.fontScale
        Column(Modifier.align(Alignment.BottomCenter).verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(bottom = 26.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            val offer = app.offer
            if (offer != null) AnimatedContent(offer.file, transitionSpec = { fadeIn(tween(400)) + slideInVertically(tween(500)) { it / 5 } togetherWith fadeOut(tween(120)) }, label = "offer") { file ->
                val p = app.packs.first { it.file == file }
                val names = p.nativeNames
                // As large as the screen allows, whatever the size of other text.
                val size = min(if (names.size < 3) 124f else 50f, min(w * if (names.size < 3) 0.2f else 0.095f, h * 0.3f)) / scale
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(
                        mixed(p.title), Modifier.semantics { heading() }, textAlign = TextAlign.Center, softWrap = names.size > 1, autoSize = TextAutoSize.StepBased(16.sp, size.sp),
                        // Spacing would tear joined letters apart.
                        style = type(size, 700, if (hasArabic(names[0])) 1.5 else 1.15).let { if (names.any(::hasArabic)) it.copy(letterSpacing = 0.sp) else it }, maxLines = if (names.size > 1) 5 else 1,
                    )
                    Text(p.name, Modifier.padding(top = 4.dp), c.muted, style = type(17), textAlign = TextAlign.Center)
                }
            }
            if (offer != null) {
                Text("Download a language once, then transcribe with no connection.", Modifier.padding(top = 20.dp).widthIn(max = 320.dp), style = type(17, 500), textAlign = TextAlign.Center)
                Text("Your audio never leaves this device.", Modifier.padding(top = 8.dp), c.muted, style = type(14.5), textAlign = TextAlign.Center)
            } else if (app.ready) {
                Text("Say something.", Modifier.semantics { heading() }, style = type(min(68f, w * 0.115f) / scale.coerceAtLeast(1f), 600, 1.15), textAlign = TextAlign.Center, maxLines = 1)
                Text("Press Record and speak, or open an audio or video file.", Modifier.padding(top = 12.dp).widthIn(max = 340.dp), c.muted, style = type(17, line = 1.5), textAlign = TextAlign.Center)
            }
        }
    }
}

@Composable
private fun SessionBar(app: AppModel, s: Session, live: Boolean) {
    val c = LocalPalette.current
    val context = LocalContext.current
    var copied by remember(s.id) { mutableLongStateOf(0) }
    LaunchedEffect(copied) { if (copied > 0) { delay(1600); copied = 0 } }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().padding(start = ((maxWidth - 696.dp) / 2).coerceAtLeast(24.dp), end = ((maxWidth - 720.dp) / 2).coerceAtLeast(6.dp)).heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(mixed(s.name), Modifier.sharedName(s), style = type(16, 600, 1.3), maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                val facts = listOfNotNull(s.lang?.let(::langName), if (!live && s.duration > 0) length(s.duration) else null, dayAndTime(context, s.at).removePrefix("Today, "))
                Text(mixed(facts.joinToString("   ", transform = ::isolate)), color = c.muted, style = type(13, line = 1.4, digits = true).copy(textDirection = TextDirection.Ltr), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (!live) {
                if (s.audio != null) app.player.playing.let { on -> Tool(if (on) Icons.Pause else Icons.Play, if (on) "Pause" else "Play") { app.player.toggle() } }
                if (s.words.isNotEmpty()) {
                    Tool(if (copied > 0) Icons.Check else Icons.Copy, if (copied > 0) "Copied" else "Copy", tint = if (copied > 0) c.string else c.muted) { if (app.copy(s)) copied = SystemClock.uptimeMillis() }
                    Tool(Icons.Share2, "Share") { app.share(s) }
                }
                SessionMenu(app, s, share = false)
            }
        }
    }
}

// ---- the dock ----
@Composable
fun Dock(app: AppModel, short: Boolean = false) {
    val c = LocalPalette.current
    val offer = app.offer
    val load = offer?.let { app.installs[it.file] }
    val loading = load?.job != null
    val face = when (app.mode) { Mode.Idle -> if (app.done) Face.Done else Face.Record; Mode.Pausing, Mode.Paused -> Face.Record; Mode.Starting, Mode.Resuming -> Face.Starting; Mode.Live, Mode.File -> Face.Stop; Mode.Stopping -> Face.Finishing }
    val capsule = offer?.let { if (loading) Capsule("Cancel", true) else Capsule(if (load?.error != null) "Try again" else "Download ${megabytes(it.bytes)}", false) }
    val label = capsule?.let { if (loading) "Cancel download" else if (load?.error != null) "Try the download again" else it.text }
        ?: when (app.mode) { Mode.Idle -> "Record"; Mode.Starting -> "Cancel recording"; Mode.Pausing, Mode.Paused -> "Resume recording"; Mode.Resuming -> "Resuming"; Mode.Live -> "Stop recording"; Mode.Stopping -> "Finishing"; Mode.File -> "Cancel transcription" }
    Column(Modifier.fillMaxWidth().padding(bottom = 10.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        BoxWithConstraints(Modifier.fillMaxWidth().height(if (short) 96.dp else 132.dp), Alignment.Center) {
            val beside = minOf(100.dp, maxWidth / 2 - 30.dp)
            SoundString(app.string, rings = offer == null, Modifier.fillMaxSize())
            RecordKey(face, label, capsule = capsule, action = listOf(app.mode, app.run, offer?.file, loading)) {
                if (offer == null) app.press() else if (loading) app.cancelInstall(offer.file) else app.install(offer.file)
            }
            Box(Modifier.offset(x = beside)) { Fading(app.underway) { SmallKey(app) } }
        }
        Box(Modifier.heightIn(min = if (offer == null) 48.dp else 84.dp)) { if (offer != null) DownloadInfo(app, offer.name, load) else Controls(app) }
    }
}

/** Beside the record key while a recording is underway. One button, so that it keeps the focus when Pause becomes Finish. */
@Composable
private fun SmallKey(app: AppModel) {
    val c = LocalPalette.current
    val last = remember { booleanArrayOf(false) } // What fades out stays as it was.
    if (app.underway) last[0] = app.mode != Mode.Live
    val paused = last[0]
    val press = press(listOf(paused, app.run))
    Box(Modifier.size(52.dp)) {
        OutlinedIconButton({ if (press.valid) { if (paused) app.pressFinish() else app.pressPause() } }, Modifier.fillMaxSize().then(press.watch).semantics { contentDescription = if (paused) "Finish recording" else "Pause recording" }, border = BorderStroke(1.dp, c.string.copy(alpha = 0.5f)), colors = IconButtonDefaults.outlinedIconButtonColors(c.card, c.ink)) {
            if (paused) Box(Modifier.size(16.dp).background(c.ink, RoundedCornerShape(4.dp))) else Icon(Icons.Pause, null, Modifier.size(22.dp))
        }
        Box(Modifier.align(Alignment.BottomCenter).offset(y = 3.dp).height(0.dp).wrapContentSize(Alignment.TopCenter, unbounded = true)) { Swap(if (paused) "Finish" else "Pause", type(13.5, 500)) }
    }
}

@Composable
private fun Controls(app: AppModel) {
    val c = LocalPalette.current
    val idle = app.mode == Mode.Idle
    val pickers = LocalPickers.current
    val large = LocalDensity.current.fontScale > 1.3f
    Row(Modifier.widthIn(max = 720.dp).fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f), Alignment.CenterStart) { Fading(idle) { LanguageMenu(app, large) } }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            val big = type(17, 600, digits = true)
            Swap(when (app.mode) { Mode.Idle -> "Record"; Mode.Live -> "Stop"; Mode.Pausing, Mode.Paused, Mode.Resuming -> "Resume"; Mode.Stopping -> "Finishing"; else -> "Cancel" }, big)
            if (app.underway) Elapsed(app.startedAt, app.pausedAt)
            if (app.mode == Mode.File) Text("${(app.progress * 100).toInt()}%", Modifier.semantics { contentDescription = "${(app.progress * 100).toInt()} percent transcribed" }, color = c.muted, style = type(17, digits = true))
        }
        Box(Modifier.weight(1f), Alignment.CenterEnd) {
            Fading(idle) {
                TextButton(pickers.open, Modifier.semantics { contentDescription = "Open an audio or video file" }, contentPadding = PaddingValues(12.dp), colors = ButtonDefaults.textButtonColors(contentColor = c.ink)) {
                    Icon(Icons.FileHeadphone, null, Modifier.size(20.dp))
                    if (!large) Text("Open file", Modifier.padding(start = 7.dp), maxLines = 1)
                }
            }
        }
    }
}
@Composable
private fun Fading(on: Boolean, content: @Composable () -> Unit) = AnimatedVisibility(on, enter = fadeIn(tween(250)), exit = fadeOut(tween(150))) { content() }

@Composable
fun Elapsed(from: Long?, paused: Double? = null) {
    var now by remember(from) { mutableLongStateOf(SystemClock.elapsedRealtime()) }
    LaunchedEffect(from) { while (paused == null) { now = SystemClock.elapsedRealtime(); delay(1000 - (now - (from ?: now)) % 1000) } }
    val time = clock(paused ?: ((now - (from ?: now)) / 1000.0))
    Text(time, Modifier.semantics { contentDescription = "Recorded $time" }, color = LocalPalette.current.muted, style = type(17, digits = true))
}

@Composable
fun LanguageMenu(app: AppModel, iconOnly: Boolean = false) {
    val c = LocalPalette.current
    var open by remember { mutableStateOf(false) }
    val name = if (app.lang == "auto") "Auto-detect" else langName(app.lang)
    Box {
        TextButton({ open = true }, Modifier.semantics { contentDescription = "Spoken language: $name" }, contentPadding = PaddingValues(12.dp), colors = ButtonDefaults.textButtonColors(contentColor = c.ink)) {
            if (iconOnly) Icon(Icons.Languages, null, Modifier.size(20.dp)) else Text(mixed(name), Modifier.weight(1f, false), maxLines = 1, overflow = TextOverflow.Ellipsis)
            Icon(Icons.ChevronDown, null, Modifier.padding(start = 4.dp).size(18.dp), c.muted)
        }
        DropdownMenu(open, { open = false }, shape = RoundedCornerShape(20.dp)) {
            @Composable fun choice(code: String, text: String) = DropdownMenuItem({ Text(mixed(text), style = type(16)) }, { app.choose(code); open = false }, trailingIcon = { if (app.lang == code) Icon(Icons.Check, "Selected", Modifier.size(20.dp), c.string) })
            choice("auto", "Detect automatically")
            for (code in app.installed.flatMap { it.langs }) choice(code, langName(code))
            HorizontalDivider(Modifier.padding(vertical = 4.dp))
            DropdownMenuItem({ Text("More languages", style = type(16)) }, { open = false; app.go(Screen.Languages) })
        }
    }
}

@Composable
private fun DownloadInfo(app: AppModel, name: String, load: Install?) {
    val c = LocalPalette.current
    Column(Modifier.widthIn(max = 440.dp).padding(horizontal = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        if (load?.job != null) Row(Modifier.padding(top = 10.dp).clearAndSetSemantics { contentDescription = "Downloading $name, ${100 * load.done / load.total} percent" }, Arrangement.spacedBy(5.dp)) {
            if (load.done == 0L) Text("Connecting", color = c.muted, style = type(17))
            else if (load.done >= load.total) Text("Checking the download", color = c.muted, style = type(17))
            else {
                Text(megabytes(load.done).removeSuffix(" MB"), style = type(17, 600, digits = true))
                Text("of ${megabytes(load.total)}", color = c.muted, style = type(17, digits = true))
            }
        } else {
            load?.error?.let { Text(it, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, if (load.soft) c.muted else c.danger, style = type(14.5, 500), textAlign = TextAlign.Center) }
            TextButton({ app.go(Screen.Languages) }, colors = ButtonDefaults.textButtonColors(contentColor = c.ink)) { Text("Choose another language") }
        }
    }
}

// ---- messages ----
@Composable
private fun notificationsOn(): Boolean {
    val manager = NotificationManagerCompat.from(LocalContext.current)
    fun now() = manager.areNotificationsEnabled() && manager.getNotificationChannelCompat(RecordingService.CHANNEL)?.importance != NotificationManagerCompat.IMPORTANCE_NONE
    var on by remember { mutableStateOf(now()) }
    LifecycleResumeEffect(Unit) { on = now(); onPauseOrDispose {} }
    return on
}
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NoticeRow(text: String, bad: Boolean, actions: List<Action>, close: (() -> Unit)?) {
    val c = LocalPalette.current
    Row(
        Modifier.padding(horizontal = 12.dp, vertical = 4.dp).widthIn(max = 712.dp).fillMaxWidth().background(if (bad) c.primary.copy(alpha = 0.14f) else c.secondary, RoundedCornerShape(20.dp)).padding(start = 16.dp, end = 4.dp).semantics { liveRegion = LiveRegionMode.Polite },
    ) {
        Column(Modifier.weight(1f).padding(top = 13.dp, bottom = if (actions.isEmpty()) 13.dp else 6.dp)) {
            Text(text, style = type(14.5))
            if (actions.isNotEmpty()) FlowRow(Modifier.padding(top = 4.dp), Arrangement.spacedBy(4.dp)) {
                actions.forEachIndexed { i, a ->
                    if (i == 0) Button(a.run) { Text(a.label) } else TextButton(a.run, colors = ButtonDefaults.textButtonColors(contentColor = c.ink)) { Text(a.label) }
                }
            }
        }
        if (close != null) Tool(Icons.X, "Dismiss message", onClick = close)
    }
}

@Composable
internal fun UpdateNotice(app: AppModel) {
    val update = app.updates.offered ?: return
    if (!app.updates.available) return
    val browser = androidx.compose.ui.platform.LocalUriHandler.current
    fun open(url: String) {
        try { browser.openUri(url) }
        catch (_: IllegalArgumentException) { app.say("Could not open the browser.") }
    }
    val message = "Earshot ${update.version} is available." + if (update.notes.isEmpty()) "" else "\n${update.notes}"
    NoticeRow(message, false, buildList {
        add(Action("Download") { open(update.download) })
        update.page?.let { add(Action("What's new") { open(it) }) }
        add(Action("Later", app.updates::later))
    }, null)
}

@Composable
private fun Notices(app: AppModel) {
    val c = LocalPalette.current
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
        val lost = app.sessions.filter { it.id in app.unsaved }
        if (lost.isNotEmpty()) NoticeRow("${if (lost.size == 1) "One transcript" else "${lost.size} transcripts"} could not be saved on this device and will be lost when the app closes.", true,
            listOf(Action("Try again", app::retrySaving), Action("Copy the text") { app.copy(lost[0]) }), null)
        // Quietly: the recording is fine, only its notification cannot be seen.
        if (app.underway && !notificationsOn()) Row(Modifier.widthIn(max = 712.dp).fillMaxWidth().padding(start = 24.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            val context = LocalContext.current
            Text("Notifications are off. To stop, come back here.", Modifier.weight(1f), c.muted, style = type(13.5))
            TextButton({ context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)) }) { Text("Turn on") }
        }
        if (app.notice == null && lost.isEmpty()) UpdateNotice(app)
        val last = remember { arrayOfNulls<Notice>(1) }
        app.notice?.let { last[0] = it }
        AnimatedVisibility(app.notice != null, enter = fadeIn() + expandVertically(Springs.row()), exit = fadeOut(tween(120)) + shrinkVertically(Springs.row())) {
            last[0]?.let { n -> NoticeRow(n.text, n.bad, n.actions.map { a -> Action(a.label) { app.closeNotice(byUser = false); a.run() } }) { app.closeNotice() } }
        }
    }
}

@Composable
private fun Toasts(app: AppModel, modifier: Modifier) {
    val c = LocalPalette.current
    AnimatedContent(app.toast, modifier, {
        fadeIn() + slideInVertically(Springs.key()) { it / 2 } + scaleIn(Springs.key(), 0.92f) togetherWith (fadeOut(tween(140)) + slideOutVertically { it / 3 }) using null // Its size does not grow: Undo can be pressed from the start.
    }, Alignment.BottomCenter, "toast") { t ->
        if (t != null) Row(
            Modifier.padding(16.dp).dropShadow(RoundedCornerShape(26.dp), Shadow(24.dp, Color(0xff001f1a), offset = DpOffset(0.dp, 9.dp), alpha = 0.3f)).background(c.ink, RoundedCornerShape(26.dp)).heightIn(min = 48.dp).padding(start = 20.dp, end = if (t.undo == null) 20.dp else 4.dp, top = 4.dp, bottom = 4.dp).semantics { liveRegion = LiveRegionMode.Polite },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(mixed(t.text), Modifier.weight(1f, false), c.background, style = type(14.5), maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (t.undo != null) {
                TextButton(t.undo, colors = ButtonDefaults.textButtonColors(contentColor = c.background)) { Text("Undo", style = type(14.5, 700)) }
                Tool(Icons.X, "Dismiss", tint = c.background) { app.dismissToast() }
            }
        }
    }
}

/** Said once, before Android asks: what it will ask, and why. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Primer(app: AppModel) {
    val c = LocalPalette.current
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val scope = rememberCoroutineScope()
    var asked by rememberSaveable { mutableStateOf(false) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { app.asked(it[Manifest.permission.RECORD_AUDIO] == true) }
    @Composable fun point(icon: ImageVector, title: String, text: String) = Row(Modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(16.dp)) {
        Icon(icon, null, Modifier.padding(top = 1.dp).size(24.dp), c.string)
        Column { Text(title, style = type(16, 600)); Text(text, color = c.muted, style = type(15, line = 1.45)) }
    }
    ModalBottomSheet({ if (!asked) app.notNow() }, sheetState = sheet, containerColor = c.card) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(bottom = 20.dp), Arrangement.spacedBy(18.dp)) {
            Text("Before you record", Modifier.semantics { heading() }, style = type(24, 600, 1.2))
            point(Icons.Mic, "Your microphone", "Android will ask to let Earshot record audio. It listens only between Record and Stop.")
            if (Build.VERSION.SDK_INT >= 33) point(Icons.Info, "A notification", "It shows the time, Pause and Stop while Earshot records with the screen off or behind another app.")
            Button({
                asked = true
                ask.launch(listOfNotNull(Manifest.permission.RECORD_AUDIO, if (Build.VERSION.SDK_INT >= 33) Manifest.permission.POST_NOTIFICATIONS else null).toTypedArray())
            }, Modifier.fillMaxWidth().heightIn(min = 52.dp)) { Text("Continue", style = type(16, 600)) }
        }
    }
}
