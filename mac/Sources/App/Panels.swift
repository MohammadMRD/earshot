import SwiftUI
import EarshotCore

extension View {
  func covered(_ covered: Bool) -> some View {
    disabled(covered).allowsHitTesting(!covered).accessibilityHidden(covered)
  }
}

/// Claim the click through mouse-up, even over a native scroll view or the title bar.
private struct Backdrop: NSViewRepresentable {
  let close: () -> Void
  @Environment(\.isEnabled) private var enabled
  final class Surface: NSView {
    var close: () -> Void = {}
    private var down: NSEvent?
    var enabled = true
    override func hitTest(_ point: NSPoint) -> NSView? { enabled ? super.hitTest(point) : nil }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { down = event }
    override func mouseDragged(with event: NSEvent) {
      guard let start = down, let window else { return }
      down = nil
      if start.locationInWindow.y > window.contentLayoutRect.maxY { window.performDrag(with: start) }
    }
    override func mouseUp(with event: NSEvent) {
      guard down != nil else { return }
      down = nil; close()
    }
    override func scrollWheel(with event: NSEvent) {}
  }
  func makeNSView(context: Context) -> Surface { Surface() }
  func updateNSView(_ v: Surface, context: Context) { v.close = close; v.enabled = enabled }
}

struct DeleteQuestion: View {
  @EnvironmentObject var app: AppModel
  let session: Session
  @FocusState private var remove: Bool?
  @AccessibilityFocusState private var announced: Bool
  private let title = "Delete this transcript?"
  private var glass = GlassPreference()
  init(session: Session) { self.session = session }
  private var message: String {
    session.kind == .file ? "The text moves to the Trash. The audio or video file stays where it is." : "The text and its recording move to the Trash."
  }
  private func cancel() { app.deleting = nil }
  var body: some View {
    ZStack {
      Backdrop(close: cancel).background(Color.black.opacity(glass.enabled ? 0.06 : 0.38)).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 10) {
        Text(title).font(.ui(19, 600)).accessibilityAddTraits(.isHeader)
        Text(session.name).font(.ui(15, 600)).lineLimit(2).environment(\.layoutDirection, hasArabic(session.name) ? .rightToLeft : .leftToRight)
        Text(message).font(.ui(15)).lineSpacing(3).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 10) {
          Spacer()
          Button("Cancel", action: cancel).buttonStyle(Pill(kind: .soft)).keyboardShortcut(.defaultAction).focusable().focused($remove, equals: false)
          Button("Delete", role: .destructive) { app.confirmDeletion(session.id) }
            .buttonStyle(Pill(kind: .danger)).focusable().focused($remove, equals: true)
        }
        .padding(.top, 12)
      }
      .padding(24).frame(maxWidth: 384)
      .modifier(Sheet(shape: RoundedRectangle(cornerRadius: 22)))
      .background { if !glass.enabled { RoundedRectangle(cornerRadius: 22).fill(Theme.card.color).shadow(color: Theme.shadow.opacity(0.32), radius: 24, y: 12) } }
      .contentShape(RoundedRectangle(cornerRadius: 22))
      .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
      .accessibilityLabel("Dialog. \(title) \(session.name). \(message)").accessibilityFocused($announced)
      .onAppear { remove = false; announced = true }
      .background { Button("Cancel", action: cancel).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }  // Escape, wherever the focus is
      .onKeyPress(.return) { cancel(); return .handled }
      .onKeyPress(.space) {
        if remove == true { app.confirmDeletion(session.id) } else { cancel() }
        return .handled
      }
      .onKeyPress(.tab) { remove = remove != true; return .handled }
    }
  }
}

/// The rounded sheet at the right edge, on a spring that can be interrupted.
struct Panels: View {
  @EnvironmentObject var app: AppModel
  let size: CGSize
  @State private var card: Panel?  // stays until the panel is out of sight, so it can be called back halfway
  @State private var out = false
  @State private var renaming: UUID?
  @Environment(\.accessibilityReduceMotion) private var still
  private var glass = GlassPreference()
  init(size: CGSize) { self.size = size }
  var body: some View {
    let far = min(440, size.width - 24) + 80, sheet = RoundedRectangle(cornerRadius: 26)
    ZStack(alignment: .trailing) {
      Backdrop { app.open(nil) }.background(Color(red: 0.01, green: 0.06, blue: 0.055).opacity(!out ? 0 : glass.enabled ? 0.04 : 0.45)).accessibilityHidden(true)
      if let p = card {
        let settings = Panel.settings.contains(p)
        VStack(alignment: .leading, spacing: 0) {
          HStack {
            Text(settings ? "Settings" : title(p)).font(.ui(23, 600)).tracking(-0.5).accessibilityAddTraits(.isHeader)
            Spacer()
            Button { app.open(nil) } label: { Icon.x.view() }
              .buttonStyle(Pill(icon: true)).keyboardShortcut(renaming == nil ? .cancelAction : nil).accessibilityLabel("Close \(settings ? "settings" : title(p).lowercased())")
          }
          .padding(.leading, 22).padding(.trailing, 12).padding(.top, 14)
          if settings {
            Picker("Page", selection: Binding(get: { p }, set: { app.open($0) })) { ForEach(Panel.settings, id: \.self) { Text(title($0)).tag($0) } }
              .pickerStyle(.segmented).labelsHidden().controlSize(.large).padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 4)
          }
          switch p {
          case .history: HistoryList(renaming: $renaming)
          case .languages: LanguageList()
          case .dictation: DictationSettings(dictation: app.dictation)
          case .general: General(updates: app.updates)
          case .ai: AIApps()
          case .about: ViewThatFits(in: .vertical) { About(updates: app.updates); ScrollView { About(updates: app.updates) }.modifier(NoEdgeEffect()) }
          case .primer(let call): Primer(call: call)
          }
        }
        .frame(width: min(440, size.width - 24)).frame(maxHeight: .infinity, alignment: .top)
        .background(glass.enabled ? .clear : Theme.card.color, in: sheet).clipShape(sheet).contentShape(sheet)
        .modifier(Sheet(shape: sheet))
        .shadow(color: glass.enabled ? .clear : Theme.shadow.opacity(0.4), radius: 32, y: 18)
        .padding(12).padding(.top, size.width < 560 ? 40 : 0)  // clear of the window buttons
        .offset(x: out || still || glass.enabled ? 0 : far).opacity(!out && (still || glass.enabled) ? 0 : 1)
        .scaleEffect(out || still || !glass.enabled ? 1 : 0.3, anchor: UnitPoint(x: 0.75, y: 0.04))  // on glass it grows out of the header buttons
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onChange(of: app.panel, initial: true) {
      if let p = app.panel { card = p; DispatchQueue.main.async { withAnimation(Theme.panel) { out = app.panel != nil } } }
      else { withAnimation(Theme.panel) { out = false }; Task { try? await Task.sleep(for: .seconds(0.6)); if app.panel == nil { card = nil } } }
    }
  }
  private func title(_ p: Panel) -> String { switch p { case .history: "Transcripts"; case .languages: "Languages"; case .ai: "AI apps"; case .about: "About"; case .general: "General"; case .dictation: "Dictation"; case .primer(let call): call ? "Before your first call" : "Before you record" } }
}

/// Right under the title bar, macOS 26 gives a scroll view an edge effect that hides the head of the panel with its close button.
struct NoEdgeEffect: ViewModifier {
  func body(content: Content) -> some View { if #available(macOS 26, *) { content.scrollEdgeEffectHidden() } else { content } }
}

struct SearchField: View {
  let hint: String
  @Binding var text: String
  @FocusState private var focused: Bool
  @Environment(\.onGlass) private var onGlass
  var body: some View {
    HStack(spacing: 8) {
      Icon.search.view().foregroundStyle(Theme.muted.color)
      TextField(hint, text: $text, prompt: Text(hint).foregroundStyle(Theme.muted.color)).textFieldStyle(.plain).font(.ui(15)).focused($focused)
    }
    .padding(.horizontal, 14).frame(height: 40).background(onGlass ? Theme.ink.color.opacity(0.08) : Theme.secondary.color, in: Capsule())
    .overlay(Capsule().strokeBorder(Theme.string.color, lineWidth: 1.5).opacity(focused ? 1 : 0))
    .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 8)
    .onAppear { if Launch.shots == nil { focused = true } }
  }
}

/// Clicking empty space or a button need not move keyboard focus on macOS.
private struct OutsideClick: NSViewRepresentable {
  let save: () -> Void
  final class Watch: NSView {
    var monitor: Any?, save: () -> Void = {}
    override func viewDidMoveToWindow() {
      if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
        if let self, e.window === self.window, !self.bounds.contains(self.convert(e.locationInWindow, from: nil)) { self.save() }
        return e
      }
    }
  }
  func makeNSView(context: Context) -> Watch { Watch() }
  func updateNSView(_ v: Watch, context: Context) { v.save = save }
}

struct TranscriptTitle: View {
  @EnvironmentObject var app: AppModel
  let session: Session
  @Binding var editing: Bool
  var hugs = false  // its glass is as wide as the name
  @State private var name = ""
  @FocusState private var typing: Bool

  /// What an empty name gives.
  private var automatic: String { var s = session; s.title = nil; return s.name }
  /// Also when something else ends the renaming. Only Escape drops the name.
  private func save() {
    if name != session.name { app.rename(session.id, name) }
    if editing { editing = false }
  }
  var body: some View {
    // By the name there is, not the one being typed: a text field whose alignment changes gives up its editing, so the
    // first Persian letter in an English name ended the renaming.
    let direction: LayoutDirection = hasArabic(session.name) ? .rightToLeft : .leftToRight
    Text(session.name).lineLimit(1).truncationMode(.middle).environment(\.layoutDirection, direction)
      .opacity(editing ? 0 : 1)
      .frame(maxWidth: hugs && !editing ? nil : .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture { if !editing { editing = true } }
      .accessibilityAction(named: "Rename") { editing = true }
      .overlay {
        if editing {
          TextField("Name", text: $name, prompt: Text(automatic).foregroundStyle(Theme.muted.color))
            .textFieldStyle(.plain).focused($typing)
            .multilineTextAlignment(direction == .rightToLeft ? .trailing : .leading).environment(\.layoutDirection, direction)  // stays at the left, like the title
            .background {
              RoundedRectangle(cornerRadius: 6).fill(Theme.card.color)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.string.color, lineWidth: 1))
                .padding(.horizontal, -5).padding(.vertical, -2)
            }
            .background(OutsideClick { save() })
            .onAppear { name = session.name; typing = true }
            .onSubmit { save() }.onExitCommand { name = session.name; editing = false }
            .onChange(of: typing) { if !typing { save() } }
            .onDisappear { save() }
        }
      }
      .font(.ui(15, 600))
  }
}

struct TranscriptActions: View {
  @EnvironmentObject var app: AppModel
  let s: Session
  let rename: () -> Void
  var body: some View {
    let live = app.page.live && app.page.session?.id == s.id
    Group {
      if app.panel == .history {
        Button { app.show(s) } label: { Icon.fileHeadphone.label("Open") }.disabled(app.mode != .idle)
      }
      Button(action: rename) { Icon.pencil.label("Rename") }
      Button { app.copy(s) } label: { Icon.copy.label("Copy Text") }.disabled(s.isEmpty || live)
      Button { app.export(s) } label: { Icon.download.label("Save Text…") }.disabled(s.isEmpty || live)
      if s.files != nil { Button { app.reveal(s) } label: { Icon.folderOpen.label("Show Audio in Finder") }.disabled(live) }
      Toggle(isOn: Binding(get: { s.isPrivate == true }, set: { app.setPrivate(s.id, $0) })) { Icon.lock.label("Private, Hidden from AI Apps") }
      Divider()
      Button(role: .destructive) { app.deleting = s } label: { Icon.trash.label("Delete…") }.disabled(live)
    }
    .menuIcons()
  }
}

struct More: View {
  let s: Session
  let rename: () -> Void
  var body: some View {
    Menu { TranscriptActions(s: s, rename: rename) } label: { Icon.ellipsis.view(20) }
      .menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pill(tint: Theme.muted.color, icon: true))
      .fixedSize().accessibilityLabel("More actions for \(s.name)")
  }
}

struct HistoryList: View {
  @EnvironmentObject var app: AppModel
  @State private var query = ""
  @Binding var renaming: UUID?
  @MainActor static var rename: ((UUID) -> Void)?  // for the checks: what "Rename" in a row's menu does
  var body: some View {
    let q = fold(query), shown = q.isEmpty ? app.sessions : app.sessions.filter { fold($0.name + " " + plain($0.me) + " " + plain($0.others)).contains(q) }
    SearchField(hint: "Search transcripts", text: $query)
      .onAppear { if Launch.has("--check") { Self.rename = { renaming = $0 } } }
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 2) {
        ForEach(Self.days(shown), id: \.name) { day in
          Text(day.name).font(.ui(13, 600)).foregroundStyle(Theme.muted.color).padding(.horizontal, 12).padding(.top, 16).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
          ForEach(day.sessions) { s in Row(s: s, renaming: $renaming).transition(.opacity.combined(with: .scale(scale: 0.97))) }
        }
        if shown.isEmpty {
          Text(q.isEmpty ? "Your calls, dictations and files will be listed here." : "Nothing matches.").font(.ui(15)).foregroundStyle(Theme.muted.color).multilineTextAlignment(.center).frame(maxWidth: 260).frame(maxWidth: .infinity).padding(.top, 60)
        }
      }
      .padding(.horizontal, 10).padding(.bottom, 16)
    }
  }
  /// Newest first, as the sessions are: Today, Yesterday, the days of this week, then months.
  static func days(_ sessions: [Session], now: Date = Date()) -> [(name: String, sessions: [Session])] {
    let c = Calendar.current, today = c.startOfDay(for: now)
    var out = [(name: String, sessions: [Session])]()
    for s in sessions {
      let ago = c.dateComponents([.day], from: c.startOfDay(for: s.at), to: today).day ?? 0
      let name = ago <= 0 ? "Today" : ago == 1 ? "Yesterday" : ago < 7 ? s.at.formatted(.dateTime.weekday(.wide)) : s.at.formatted(.dateTime.month(.wide).year())
      if out.last?.name == name { out[out.count - 1].sessions.append(s) } else { out.append((name, [s])) }
    }
    return out
  }
  struct Row: View {
    @EnvironmentObject var app: AppModel
    let s: Session
    @Binding var renaming: UUID?
    @State private var over = false
    @FocusState private var here: Bool
    @FocusState private var menu: Bool
    @Environment(\.onGlass) private var onGlass
    /// In words, so that nobody takes it for a time of day.
    static func length(_ seconds: Double) -> String {
      let t = whole(seconds.rounded()), h = t / 3600, m = t % 3600 / 60
      return h > 0 ? m > 0 ? "\(h) h \(m) min" : "\(h) h" : m > 0 ? "\(m) min" : "\(max(1, t)) s"
    }
    private var preview: String {
      // the beginning is enough, and a long call has many thousand words
      let start = s.kind == .call ? turns(me: Array(s.me.prefix(30)), others: Array(s.others.prefix(30))).map { plain($0.words) }.joined(separator: " ") : plain(Array(s.me.prefix(30)))
      return start.isEmpty ? "No speech recognized." : start.replacing("\n", with: " ")
    }
    private var tile: some View {
      Group {
        if s.kind == .call, let icon = s.app.flatMap({ name in AppIcon.named(name, app.apps) }) { Image(nsImage: icon).resizable().frame(width: 32, height: 32) }
        else {
          (s.kind == .call ? Icon.phone : s.kind == .file ? .fileHeadphone : .mic).view(17).foregroundStyle(Theme.string.color)
            .frame(width: 27, height: 27).background(onGlass ? Theme.string.color.opacity(0.14) : app.page.session?.id == s.id ? Theme.card.color : Theme.secondary.color, in: RoundedRectangle(cornerRadius: 7))
            .frame(width: 32, height: 32)  // an app icon has the same margin
        }
      }
      .accessibilityHidden(true)
    }
    var body: some View {
      let live = app.page.live && app.page.session?.id == s.id, open = app.page.session?.id == s.id, tools = (over || here || menu) && renaming != s.id
      HStack(alignment: .top, spacing: 12) {
        tile.padding(.top, -2)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 10) {
            if renaming == s.id {
              TranscriptTitle(session: s, editing: Binding(get: { renaming == s.id }, set: { renaming = $0 ? s.id : nil }))
            } else { Text(s.name).lineLimit(1).truncationMode(.middle) }
            Spacer(minLength: 0)
            Text(Date().timeIntervalSince(s.at) < 6 * 86400 ? s.at.formatted(date: .omitted, time: .shortened) : s.at.formatted(.dateTime.month(.abbreviated).day())).font(.ui(12.5, tabular: true)).foregroundStyle(Theme.muted.color).fixedSize().opacity(tools ? 0 : 1)
          }
          .font(.ui(15, 600))
          HStack(spacing: 10) {
            if s.isPrivate == true { Private() }
            if live { Text("Recording").fontWeight(.semibold).foregroundStyle(Theme.danger.color) }
            else {
              if s.duration > 0 { Text(Self.length(s.duration)) }
              if let l = s.lang ?? s.langOthers { Text(langName(l)) }
              if let n = s.marks?.count { HStack(spacing: 3) { Icon.flag.view(12); Text("\(n)") }.accessibilityElement(children: .ignore).accessibilityLabel("\(n) marked") }
              if s.missing != nil { Text("Text incomplete").foregroundStyle(Theme.danger.color) }
            }
          }
          .font(.ui(12.5, 500, tabular: true)).foregroundStyle(Theme.muted.color).lineLimit(1)
          let text = preview, rtl = hasArabic(text)
          Text(text).font(.ui(13.5)).foregroundStyle(Theme.muted.color).lineLimit(1).frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
            .environment(\.layoutDirection, .leftToRight)
        }
      }
      .padding(.horizontal, 12).padding(.vertical, 10)
      .contentShape(Rectangle()).onTapGesture { if renaming == nil { app.show(s) } }
      .overlay(alignment: .topTrailing) {
        if tools {
          More(s: s) { renaming = s.id }.focused($menu).padding(.top, 3).padding(.trailing, 8)
        }
      }
      .background((onGlass ? Theme.ink.color.opacity(open ? 0.1 : over ? 0.05 : 0) : Theme.accent.color.opacity(open ? 1 : over ? 0.5 : 0)), in: RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.string.color, lineWidth: 2).opacity(here && renaming != s.id ? 1 : 0))
      .contentShape(RoundedRectangle(cornerRadius: 16)).focusEffectDisabled()
      .onHover { over = $0 }.animation(.easeOut(duration: 0.15), value: over)
      .onChange(of: app.deleting?.id) { old, new in if old == s.id && new == nil { here = true } }
      .focusable(renaming != s.id).focused($here)  // arrows or Tab move here; Return opens, Delete deletes
      // `here` is also true while the name field inside the row has the keyboard: then every key is the name's
      .onKeyPress(keys: [.return, .space]) { _ in guard here, renaming != s.id else { return .ignored }; app.show(s); return .handled }
      .onKeyPress(keys: [.delete]) { k in guard here, renaming != s.id, !live, k.modifiers.isEmpty else { return .ignored }; app.deleting = s; return .handled }
      .accessibilityElement(children: .contain).accessibilityLabel(s.name + (s.isPrivate == true ? ", private" : "")).accessibilityAddTraits(.isButton)
      .accessibilityAction { app.show(s) }.accessibilityAction(named: "Rename") { renaming = s.id }.accessibilityAction(named: "Delete") { if !live { app.deleting = s } }
      .contextMenu { TranscriptActions(s: s) { renaming = s.id } }
    }
  }
}

struct LanguageList: View {
  @EnvironmentObject var app: AppModel
  @State private var query = ""
  @State private var asking: String?
  var body: some View {
    let shown = app.packs.filter { $0.matches(query) }, here = shown.filter(\.installed), rest = shown.filter { !$0.installed }
    SearchField(hint: "Search languages", text: $query)
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if !here.isEmpty { head("On this Mac") }
        ForEach(here) { row($0) }
        if !rest.isEmpty { head("Available to download") }
        ForEach(rest) { row($0) }
        if shown.isEmpty { Text("No language matches. Try its English name.").foregroundStyle(Theme.muted.color).frame(maxWidth: .infinity).padding(.top, 60) }
      }
      .padding(.horizontal, 12).padding(.bottom, 16).animation(Theme.row, value: app.packs)
    }
  }
  private func head(_ t: String) -> some View { Text(t).font(.ui(14)).foregroundStyle(Theme.muted.color).padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4).accessibilityAddTraits(.isHeader) }
  private func row(_ p: Pack) -> some View {
    let st = app.installs[p.file], loading = st?.task != nil
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 1) {
          Text(p.nativeNames.joined(separator: ", ")).font(.ui(16, 600)).fixedSize(horizontal: false, vertical: true)
          Text(p.installed ? "\(p.name), \(megabytes(p.bytes))" : p.name).font(.ui(13)).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 4)
        if loading { Button("Cancel") { app.cancelInstall(p.file) }.buttonStyle(Pill(kind: .soft)).accessibilityLabel("Cancel \(p.name)") }
        else if !p.installed {
          Button { app.install(p.file) } label: { HStack(spacing: 6) { Icon.arrowDownToLine.view(16).foregroundStyle(Theme.string.color); Text(st?.error == nil ? megabytes(p.bytes) : "Try again") } }
            .buttonStyle(Pill(kind: .soft)).accessibilityLabel("Download \(p.name), \(megabytes(p.bytes))")
        } else if asking == p.file {
          Button("Keep") { asking = nil }.buttonStyle(Pill())
          Button("Remove") { asking = nil; app.remove(p.file) }.buttonStyle(Pill(kind: .filled)).accessibilityLabel("Remove \(p.name)")
        } else { Button("Remove") { asking = p.file }.buttonStyle(Pill(tint: Theme.muted.color)).accessibilityLabel("Remove \(p.name)") }
      }
      if asking == p.file, app.inUse(p) { Text("This language is being used right now. Without it, the text stops here. The recording itself goes on.").font(.ui(13.5, 500)).foregroundStyle(Theme.danger.color).fixedSize(horizontal: false, vertical: true) }
      if let st, loading {
        HStack(spacing: 12) {
          GeometryReader { g in Capsule().fill(Theme.primary.color.opacity(0.2)).overlay(alignment: .leading) { Capsule().fill(Theme.primary.color).frame(width: g.size.width * Double(st.done) / Double(st.total)) } }.frame(height: 5).animation(.easeOut(duration: 0.3), value: st.done)
          Text(st.done == 0 ? "Connecting" : st.done >= st.total ? "Checking" : "\(megabytes(st.done)) of \(megabytes(st.total))").font(.ui(13, tabular: true)).foregroundStyle(Theme.muted.color)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Downloading \(p.name)").accessibilityValue("\(100 * st.done / st.total) percent")
      }
      if let e = st?.error { Text(e).font(.ui(13.5, st!.soft ? 400 : 500)).foregroundStyle(st!.soft ? Theme.muted.color : Theme.danger.color).fixedSize(horizontal: false, vertical: true) }
    }
    .padding(.horizontal, 10).padding(.vertical, 9)
  }
}

/// Said once, before macOS asks: what it will ask, why, and what a call recording needs from the user.
struct Primer: View {
  @EnvironmentObject var app: AppModel
  let call: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      point(.mic, "Your microphone", "macOS will ask to let Earshot use the microphone. It hears your side\(call ? ", shown as Me" : "").")
      if call {
        point(.volume2, app.callApp == "" ? "Sound from this Mac" : "Sound from \(app.appName)", "Then macOS will ask for system audio. Earshot listens to what the call plays, shown as Others. It does not record your screen.")
        point(.users, "Ask everyone first", "Tell the people on the call that you are recording, and get their consent.")
        point(.headphones, "Headphones help", "Through speakers, the microphone also hears the others, and their words can appear twice.")
      }
      Button { app.primed(call: call) } label: { Text("Continue").font(.ui(16, 600)).frame(maxWidth: .infinity).frame(height: 44) }
        .buttonStyle(Pill(kind: .filled)).keyboardShortcut(.defaultAction).padding(.top, 6)
    }
    .padding(.horizontal, 22).padding(.top, 20)
  }
  private func point(_ icon: Icon, _ title: String, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 14) {
      icon.view(20).foregroundStyle(Theme.string.color).frame(width: 24, height: 22).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) { Text(title).font(.ui(15.5, 600)); Text(text).font(.ui(14.5)).lineSpacing(3.5).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true) }
    }
    .accessibilityElement(children: .combine)
  }
}

struct General: View {
  @EnvironmentObject var app: AppModel
  @ObservedObject var updates: Updates
  // Scrolls only when it must, see NoEdgeEffect.
  var body: some View { ViewThatFits(in: .vertical) { content; ScrollView { content }.modifier(NoEdgeEffect()) } }
  private var content: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack(spacing: 12) {
        Text("Appearance").font(.ui(15.5, 600)); Spacer(minLength: 0)
        Picker("Appearance", selection: $app.look) { ForEach(AppModel.Look.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
          .pickerStyle(.segmented).labelsHidden().controlSize(.large).fixedSize()
      }
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Check for updates once a day").font(.ui(15.5, 600)).accessibilityHidden(true)
          Text("Earshot only asks GitHub for the list of versions. Like any web server, GitHub sees your IP address.").font(.ui(14)).lineSpacing(3).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        Toggle("Check for updates once a day", isOn: $updates.daily).labelsHidden().toggleStyle(Lever())
      }
      ShortcutRow(dictation: app.dictation, kind: .mark, title: "Mark a moment", text: "Press it in any app while Earshot records, to find the moment again later.")
      Offers()
    }
    .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 24)
  }
}

/// The switch for asking when a call begins, and the apps it no longer asks about.
struct Offers: View {
  @EnvironmentObject var app: AppModel
  var body: some View {
    let title = "Offer to record calls"
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.ui(15.5, 600)).accessibilityHidden(true)
          Text("When a call app or browser uses the microphone and plays sound, Earshot asks. It never starts by itself and does not listen before you say yes.").font(.ui(14)).lineSpacing(3).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        Toggle(title, isOn: $app.offers).labelsHidden().toggleStyle(Lever())
      }
      if app.offers {
        ForEach(app.never.sorted { $0.value < $1.value }, id: \.key) { id, name in
          HStack(spacing: 8) {
            Text("Never for \(name)").font(.ui(14.5, 600)).lineLimit(1); Spacer(minLength: 0)
            Button("Ask again") { app.askAgain(id) }.buttonStyle(Pill(kind: .soft)).accessibilityLabel("Ask again for \(name)")
          }
        }
      }
    }
    .animation(Theme.row, value: app.never).animation(Theme.row, value: app.offers)
  }
}

/// The switch for the MCP server, and what other apps need to start it.
struct AIApps: View {
  @EnvironmentObject var app: AppModel
  @State private var copied: String?
  var fleeting = Setup.fleeting()
  var body: some View { ViewThatFits(in: .vertical) { content; ScrollView { content }.modifier(NoEdgeEffect()) } }
  private let title = "Let AI apps read transcripts"
  private var content: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.ui(15.5, 600)).accessibilityHidden(true)
          small("Earshot stays offline, but an AI app may send the text it reads to its company. AI apps can change nothing here, and they do not get transcripts you mark as private.")
        }
        Spacer(minLength: 0)
        Toggle(title, isOn: $app.shared).labelsHidden().toggleStyle(Lever())
      }
      if app.shared {
        if fleeting {
          small("To connect AI apps, first move Earshot to Applications and open it from there. The place it runs from now does not last.")
        } else {
          setup("Claude Code", "Copy the command for Terminal.", Setup.claude())
          setup("Codex", "Copy the command for Terminal.", Setup.codex())
          setup("Claude Desktop, Cursor and others", "Copy the JSON for its MCP settings.", Setup.json())
        }
      }
    }
    .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 24).animation(Theme.row, value: app.shared)
  }
  private func small(_ t: String) -> some View { Text(t).font(.ui(14)).lineSpacing(3).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true) }
  private func setup(_ name: String, _ text: String, _ what: String) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) { Text(name).font(.ui(14.5, 600)); small(text) }
      Spacer(minLength: 0)
      Button { app.copy(what); copied = name; Task { try? await Task.sleep(for: .seconds(1.6)); if copied == name { copied = nil } } } label: { (copied == name ? Icon.check : .copy).label(copied == name ? "Copied" : "Copy") }
        .buttonStyle(Pill(kind: .soft)).fixedSize().accessibilityLabel(copied == name ? "Copied" : "Copy the setup for \(name)")
    }
  }
}

struct About: View {
  @ObservedObject var updates: Updates
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Mark().frame(height: 36)
        Text("Earshot \(updates.installed)").font(.ui(17, 600))
        Spacer()
        Button(updates.checking ? "Checking…" : "Check now") { Task { await updates.check(manual: true) } }
          .buttonStyle(Pill(kind: .soft)).disabled(updates.checking)
      }
      if !updates.status.isEmpty { Text(verbatim: updates.status).font(.ui(15, 600)) }
      if !updates.notes.isEmpty { Text(verbatim: updates.notes).lineLimit(3) }
      Text("Audio, files and text stay on this Mac. Language packs you choose come from huggingface.co.")
      Text("Recordings and transcripts are kept in your Library, in Application Support, until you delete them.")
      Text("Speech recognition is based on [tinyasr](https://github.com/dkaraush/tinyasr). Earshot is free software under the GPL-3.0: [source code](https://github.com/MohammadMRD/earshot). The Onest and Vazirmatn fonts are under the SIL Open Font License. Icons by Lucide and Feather.")
      Button("Show licenses") { if let u = Bundle.main.resourceURL { NSWorkspace.shared.activateFileViewerSelecting([u.appending(path: "Licenses"), u.appending(path: "Fonts")]) } }.buttonStyle(Pill(kind: .soft))
    }
    .font(.ui(15.5)).lineSpacing(5).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 22).padding(.top, 16)
  }
}
