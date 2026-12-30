package io.github.mohammadmrd.earshot.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.selection.toggleable
import androidx.compose.ui.semantics.Role
import androidx.compose.material3.Switch
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxState
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import io.github.mohammadmrd.earshot.core.Pack
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** A page over the main one: a title, a way back, and a column that is not too wide to read. */
@Composable
private fun Page(title: String, onBack: (() -> Unit)?, content: @Composable () -> Unit) {
    val sides = WindowInsetsSides.Top + if (onBack == null) WindowInsetsSides.Start else WindowInsetsSides.Horizontal
    Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(sides)).imePadding(), Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 720.dp).fillMaxSize()) {
            Row(Modifier.fillMaxWidth().heightIn(min = 64.dp).padding(start = if (onBack == null) 20.dp else 6.dp, end = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                if (onBack != null) Tool(Icons.ArrowLeft, "Back", tint = LocalPalette.current.ink, onClick = onBack)
                Text(title, Modifier.padding(start = if (onBack == null) 0.dp else 6.dp).semantics { heading() }, style = type(23, 600, 1.2))
            }
            content()
        }
    }
}
@Composable
private fun bottom() = WindowInsets.safeDrawing.asPaddingValues().calculateBottomPadding()

@Composable
private fun SearchField(hint: String, text: String, change: (String) -> Unit) {
    val c = LocalPalette.current
    BasicTextField(text, change, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp).semantics { contentDescription = hint }, singleLine = true, textStyle = type(16).copy(color = c.ink, textDirection = TextDirection.Content), cursorBrush = SolidColor(c.primary)) { field ->
        Row(Modifier.background(c.secondary, CircleShape).heightIn(min = 48.dp).padding(start = 18.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
            Icon(Icons.Search, null, Modifier.size(20.dp), c.muted)
            Box(Modifier.weight(1f)) { if (text.isEmpty()) Text(hint, Modifier.clearAndSetSemantics {}, c.muted, style = type(16), maxLines = 1); field() }
            if (text.isNotEmpty()) Tool(Icons.X, "Clear the search") { change("") }
        }
    }
}
@Composable
private fun Empty(text: String) = Text(text, Modifier.fillMaxWidth().padding(horizontal = 48.dp, vertical = 56.dp).semantics { liveRegion = LiveRegionMode.Polite }, LocalPalette.current.muted, style = type(16, line = 1.5), textAlign = TextAlign.Center)

// ---- history ----
/** The page on a phone; the left pane, without [onBack], on a tablet. */
@Composable
fun History(app: AppModel, onBack: (() -> Unit)?) = Page("Transcripts", onBack) {
    var query by rememberSaveable { mutableStateOf("") }
    val all = app.sessions
    // Folding hours of text takes a moment, so not while drawing.
    val shown by produceState(all, all, query) { value = if (query.isBlank()) all else withContext(Dispatchers.Default) { fold(query).let { q -> all.filter { fold("${it.name} ${it.text}").contains(q) } } } }
    if (all.isNotEmpty()) SearchField("Search transcripts", query) { query = it }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 8.dp, end = 8.dp, top = 4.dp, bottom = bottom() + 88.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        items(shown, { it.id.toString() }) { s ->
            val live = app.live && app.session?.id == s.id
            val state = remember { SwipeToDismissBoxState(SwipeToDismissBoxValue.Settled) { it * 0.4f } }
            SwipeToDismissBox(
                state, { DeleteHint(state) }, Modifier.animateItem(), enableDismissFromStartToEnd = false, gesturesEnabled = !live,
                onDismiss = { if (it != SwipeToDismissBoxValue.Settled) app.delete(s) }, content = { SessionRow(app, s, live, open = onBack == null && app.session?.id == s.id, page = onBack != null) },
            )
        }
        if (shown.isEmpty()) item { Empty(if (query.isBlank()) "Your recordings and files will be kept here, on this device." else "Nothing matches.") }
    }
}
@Composable
private fun DeleteHint(state: SwipeToDismissBoxState) {
    val c = LocalPalette.current
    val far = state.targetValue != SwipeToDismissBoxValue.Settled
    val fill by animateColorAsState(if (far) c.primary else c.secondary, label = "delete")
    val grow by animateFloatAsState(if (far) 1.2f else 1f, Springs.key(), label = "bin")
    Box(Modifier.fillMaxSize().background(fill, RoundedCornerShape(18.dp)).padding(end = 22.dp), Alignment.CenterEnd) { Icon(Icons.Trash2, null, Modifier.size(22.dp * grow), if (far) c.onPrimary else c.muted) }
}

@Composable
private fun SessionRow(app: AppModel, s: Session, live: Boolean, open: Boolean, page: Boolean) {
    val c = LocalPalette.current
    val context = LocalContext.current
    Surface({ app.show(s) }, Modifier.semantics { if (!live) customActions = listOf(CustomAccessibilityAction("Delete") { app.delete(s); true }) }, enabled = app.mode == Mode.Idle, shape = RoundedCornerShape(18.dp), color = if (open) c.accent else if (page) c.background else c.card, contentColor = c.ink) {
        Row(Modifier.fillMaxWidth().padding(start = 14.dp, top = 10.dp, bottom = 12.dp)) {
            Column(Modifier.weight(1f)) {
                Text(mixed(s.name), Modifier.padding(top = 2.dp).then(if (page) Modifier.sharedName(s) else Modifier), style = type(16, 600, 1.3), maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                Text(listOfNotNull(dayAndTime(context, s.at), if (s.duration > 0) clock(s.duration) else null, if (s.missing != null) "incomplete" else null).joinToString("  "), color = c.muted, style = type(13, digits = true))
                val first = remember(s.words) { plain(s.words.take(40)).replace('\n', ' ') }
                Text(mixed(first.ifEmpty { "No speech recognized." }), Modifier.fillMaxWidth().padding(top = 3.dp), c.muted, style = type(14.5, line = if (hasArabic(first)) 1.65 else 1.4).copy(textDirection = TextDirection.Content), maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            if (!live) SessionMenu(app, s, share = true)
        }
    }
}

@Composable
fun SessionMenu(app: AppModel, s: Session, share: Boolean) {
    val c = LocalPalette.current
    val context = LocalContext.current
    var open by remember { mutableStateOf(false) }
    var renaming by rememberSaveable { mutableStateOf(false) }
    val pickers = LocalPickers.current
    Box {
        Tool(Icons.EllipsisVertical, "More for ${s.name}") { open = true }
        DropdownMenu(open, { open = false }, shape = RoundedCornerShape(20.dp)) {
            @Composable fun choice(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, act: () -> Unit) =
                DropdownMenuItem({ Text(label, style = type(16)) }, { open = false; act() }, leadingIcon = { Icon(icon, null, Modifier.size(20.dp), c.muted) })
            if (share && s.words.isNotEmpty()) { choice(Icons.Copy, "Copy") { app.copy(s) }; choice(Icons.Share2, "Share") { app.share(s) } }
            choice(Icons.Pencil, "Rename") { renaming = true }
            if (s.words.isNotEmpty()) choice(Icons.FileDown, "Save text") { pickers.save(s, false) }
            if (s.kind == Kind.Dictation && s.audio != null) choice(Icons.AudioLines, "Save audio") { pickers.save(s, true) }
            choice(Icons.Trash2, "Delete") { app.delete(s) }
        }
    }
    if (renaming) Rename(s.name, { renaming = false }) { app.rename(s.id, it); renaming = false }
}
@Composable
private fun Rename(name: String, close: () -> Unit, save: (String) -> Unit) {
    var text by rememberSaveable(stateSaver = TextFieldValue.Saver) { mutableStateOf(TextFieldValue(name, TextRange(0, name.length))) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    AlertDialog(close, { Button({ save(text.text) }) { Text("Save") } }, dismissButton = { TextButton(close) { Text("Cancel") } }, title = { Text("Rename") }, containerColor = LocalPalette.current.card,
        text = { OutlinedTextField(text, { text = it }, Modifier.focusRequester(focus), label = { Text("Name") }, singleLine = true, shape = RoundedCornerShape(16.dp)) })
}

// ---- languages ----
@Composable
fun Languages(app: AppModel) = Page("Languages", app::back) {
    var query by rememberSaveable { mutableStateOf("") }
    val shown = app.packs.filter { it.matches(query) }
    SearchField("Search languages", query) { query = it }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 24.dp, end = 16.dp, bottom = bottom() + 88.dp)) {
        fun group(title: String, packs: List<Pack>) {
            if (packs.isEmpty()) return
            item(title) { Text(title, Modifier.animateItem().padding(top = 18.dp, bottom = 4.dp).semantics { heading() }, LocalPalette.current.muted, style = type(14.5)) }
            items(packs, { it.file }) { p -> PackRow(app, p, Modifier.animateItem()) }
        }
        group("On this device", shown.filter { it.installed })
        group("Available to download", shown.filter { !it.installed })
        if (shown.isEmpty()) item { Empty("No language matches. Try its English name.") }
    }
}

@Composable
private fun PackRow(app: AppModel, p: Pack, modifier: Modifier) {
    val c = LocalPalette.current
    val load = app.installs[p.file]
    var asking by remember { mutableStateOf(false) }
    Column(modifier.fillMaxWidth().padding(vertical = 8.dp).animateContentSize(Springs.row())) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).padding(end = 10.dp)) {
                Text(mixed(p.title), style = type(17, 600, 1.35))
                Text(if (p.installed) "${p.name}, ${megabytes(p.bytes)}" else p.name, color = c.muted, style = type(14))
            }
            val ghost = ButtonDefaults.textButtonColors(contentColor = c.ink)
            when {
                load?.job != null -> FilledTonalButton({ app.cancelInstall(p.file) }, Modifier.semantics { contentDescription = "Cancel the download of ${p.name}" }) { Text("Cancel") }
                !p.installed -> FilledTonalButton({ app.install(p.file) }, Modifier.semantics { contentDescription = "Download ${p.name}, ${megabytes(p.bytes)}" }, contentPadding = PaddingValues(horizontal = 16.dp)) {
                    Icon(Icons.ArrowDownToLine, null, Modifier.padding(end = 7.dp).size(17.dp), c.string)
                    Text(if (load?.error != null) "Try again" else megabytes(p.bytes), style = type(14.5, 500, digits = true))
                }
                asking -> {
                    TextButton({ asking = false }, colors = ghost) { Text("Keep") }
                    Button({ asking = false; app.remove(p.file) }, Modifier.semantics { contentDescription = "Remove ${p.name}" }) { Text("Remove") }
                }
                else -> TextButton({ asking = true }, Modifier.semantics { contentDescription = "Remove ${p.name}" }, colors = ButtonDefaults.textButtonColors(contentColor = c.muted)) { Text("Remove") }
            }
        }
        if (asking && app.inUse(p)) Text("This language is being used right now. Without it, the text stops here. The recording itself goes on.", Modifier.padding(top = 4.dp), c.danger, style = type(14, 500))
        if (load?.job != null) Row(Modifier.padding(top = 8.dp, end = 8.dp).clearAndSetSemantics { contentDescription = "Downloading ${p.name}, ${100 * load.done / load.total} percent" }, Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            val part = animateFloatAsState(load.done.toFloat() / load.total, label = "part")
            Box(Modifier.weight(1f).height(5.dp).clip(CircleShape).background(c.primary.copy(alpha = 0.2f)).drawBehind { drawRoundRect(c.primary, size = Size(size.width * part.value, size.height), cornerRadius = CornerRadius(size.height / 2)) })
            Text(if (load.done == 0L) "Connecting" else if (load.done >= load.total) "Checking" else "${megabytes(load.done)} of ${megabytes(load.total)}", color = c.muted, style = type(13.5, digits = true))
        }
        load?.error?.let { Text(it, Modifier.padding(top = 4.dp).semantics { liveRegion = LiveRegionMode.Polite }, if (load.soft) c.muted else c.danger, style = type(14, if (load.soft) 400 else 500)) }
    }
}

// ---- about ----
@Composable
fun About(app: AppModel) = Page("About", app::back) {
    val c = LocalPalette.current
    val updates = app.updates
    Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(top = 12.dp, bottom = bottom() + 32.dp), Arrangement.spacedBy(18.dp)) {
        Mark(Modifier.size(96.dp, 57.6.dp))
        val body = type(16, line = 1.55)
        Text("Version ${updates.installed}", color = c.muted, style = type(14))
        Row(Modifier.fillMaxWidth().toggleable(updates.daily, role = Role.Switch, onValueChange = updates::enable),
            verticalAlignment = Alignment.CenterVertically) {
            Text("Check for updates once a day", Modifier.weight(1f).padding(end = 12.dp), style = body)
            Switch(updates.daily, null)
        }
        Text("While Earshot is open, it asks GitHub only for the list of versions. Like any web server, GitHub sees your IP address. You can turn off daily checks above.", style = type(14), color = c.muted)
        FilledTonalButton({ updates.checkNow() }, enabled = updates.available && !updates.checking) { Text("Check now") }
        when {
            !updates.available -> Text("Check after recording, transcription or dictation ends.")
            updates.checking -> Text("Checking GitHub…")
            else -> updates.status?.let { Text(it) }
        }
        UpdateNotice(app)
        Text("Speech recognition runs on this device. Earshot never sends your audio, files or transcripts to a server. It downloads the language packs you pick from huggingface.co.", style = body)
        Text("Recordings and transcripts are kept in the app until you delete them. They leave it only when you copy, share or save them. They are not part of the device's backups, and removing the app removes them.", style = body)
        Text(buildAnnotatedString {
            val look = TextLinkStyles(SpanStyle(c.string, fontWeight = FontWeight(500), textDecoration = TextDecoration.Underline))
            append("Earshot is free software under the GPL-3.0: ")
            withLink(LinkAnnotation.Url("https://github.com/MohammadMRD/earshot", look)) { append("source code") }
            append(". Speech recognition is based on ")
            withLink(LinkAnnotation.Url("https://github.com/dkaraush/tinyasr", look)) { append("tinyasr") }
            append(".")
        }, style = body)
        FilledTonalButton({ app.go(Screen.Licences) }) { Text("Licences") }
    }
}

@Composable
fun Licences(app: AppModel) = Page("Licences", app::back) {
    val context = LocalContext.current
    val texts by produceState(emptyList<Pair<String, List<String>>>()) {
        value = withContext(Dispatchers.IO) {
            context.assets.list("licenses").orEmpty().sorted().map { f -> f.substringBeforeLast('.').replace("-OFL", "").replace("tinyasr-LICENSE", "tinyasr") to context.assets.open("licenses/$f").bufferedReader().use { it.readText() }.trim().split(Regex("\\n\\s*\\n")).map { it.replace(Regex("(?<=.{50})\\n(?=\\S)"), " ") } }
        }
    }
    var open by rememberSaveable { mutableStateOf<String?>(null) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp, 0.dp, 16.dp, bottom() + 24.dp)) {
        for ((name, parts) in texts) {
            item(name) {
                Surface({ open = if (open == name) null else name }, shape = RoundedCornerShape(16.dp), color = LocalPalette.current.background, contentColor = LocalPalette.current.ink) {
                    Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) { Text(name, Modifier.weight(1f), style = type(17, 600)); Icon(Icons.ChevronDown, if (open == name) "Close" else "Read", Modifier.size(20.dp)) }
                }
            }
            if (open == name) items(parts) { Text(it, Modifier.padding(horizontal = 8.dp, vertical = 6.dp), LocalPalette.current.muted, style = type(13.5)) }
        }
    }
}
