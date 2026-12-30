import SwiftUI
import EarshotCore

/// The rounded sheet at the right edge, on a spring that can be interrupted.
struct Panels: View {
  @EnvironmentObject var app: AppModel
  let size: CGSize
  @State private var card: Panel?  // stays until the panel is out of sight, so it can be called back halfway
  @State private var out = false
  @Environment(\.accessibilityReduceMotion) private var still
  var body: some View {
    ZStack(alignment: .trailing) {
      Color(red: 0.01, green: 0.06, blue: 0.055).opacity(out ? 0.45 : 0).allowsHitTesting(out).onTapGesture { app.open(nil) }.accessibilityHidden(true)
      if let p = card {
        let settings = Panel.settings.contains(p)
        VStack(alignment: .leading, spacing: 0) {
          HStack {
            Text(settings ? "Settings" : title(p)).font(.ui(23, 600)).tracking(-0.5).accessibilityAddTraits(.isHeader)
            Spacer()
            Button { app.open(nil) } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)) }
              .buttonStyle(Pill(icon: true)).keyboardShortcut(.cancelAction).accessibilityLabel("Close \(settings ? "settings" : title(p).lowercased())")
          }
          .padding(.leading, 22).padding(.trailing, 12).padding(.top, 14)
          if settings {
            Picker("Page", selection: Binding(get: { p }, set: { app.open($0) })) { ForEach(Panel.settings, id: \.self) { Text(title($0)).tag($0) } }
              .pickerStyle(.segmented).labelsHidden().controlSize(.large).padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 4)
          }
          switch p {
          case .history: HistoryList()
          case .languages: LanguageList()
          case .dictation: DictationSettings(dictation: app.dictation)
          case .general: General(updates: app.updates)
          case .about: ViewThatFits(in: .vertical) { About(updates: app.updates); ScrollView { About(updates: app.updates) }.modifier(NoEdgeEffect()) }
          case .primer(let call): Primer(call: call)
          }
        }
        .frame(width: min(440, size.width - 24)).frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.card.color, in: RoundedRectangle(cornerRadius: 26)).clipShape(RoundedRectangle(cornerRadius: 26))
        .shadow(color: Color(red: 0, green: 0.12, blue: 0.1).opacity(0.4), radius: 32, y: 18)
        .padding(12).padding(.top, size.width < 560 ? 40 : 0)  // clear of the window buttons
        .offset(x: out || still ? 0 : min(440, size.width - 24) + 80).opacity(still && !out ? 0 : 1)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onChange(of: app.panel) {
      if let p = app.panel { card = p; DispatchQueue.main.async { withAnimation(Theme.panel) { out = app.panel != nil } } }
      else { withAnimation(Theme.panel) { out = false }; Task { try? await Task.sleep(for: .seconds(0.6)); if app.panel == nil { card = nil } } }
    }
  }
  private func title(_ p: Panel) -> String { switch p { case .history: "Transcripts"; case .languages: "Languages"; case .about: "About"; case .general: "General"; case .dictation: "Dictation"; case .primer(let call): call ? "Before your first call" : "Before you record" } }
}

/// Right under the title bar, macOS 26 gives a scroll view an edge effect that hides the head of the panel with its close button.
struct NoEdgeEffect: ViewModifier {
  func body(content: Content) -> some View { if #available(macOS 26, *) { content.scrollEdgeEffectHidden() } else { content } }
}

struct SearchField: View {
  let hint: String
  @Binding var text: String
  @FocusState private var focused: Bool
  var body: some View {
    TextField(hint, text: $text, prompt: Text(hint).foregroundStyle(Theme.muted.color)).textFieldStyle(.plain).font(.ui(15)).focused($focused)
      .padding(.horizontal, 18).frame(height: 42).background(Theme.secondary.color, in: Capsule())
      .overlay(Capsule().strokeBorder(Theme.string.color, lineWidth: 2.5).opacity(focused ? 1 : 0))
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
      monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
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
  @State private var name = ""
  @State private var over = false
  @FocusState private var typing: Bool

  /// What an empty name gives.
  private var automatic: String { var s = session; s.title = nil; return s.name }
  private func save() {
    guard editing else { return }
    editing = false
    app.rename(session.id, name)
  }
  var body: some View {
    Group {
      if editing {
        HStack(spacing: 4) {
          TextField("Name", text: $name, prompt: Text(automatic).foregroundStyle(Theme.muted.color)).textFieldStyle(.plain).focused($typing)
            .padding(.horizontal, 10).frame(height: 30)
            .background(Theme.background.color, in: RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.string.color, lineWidth: 2))
            .onAppear { name = session.name; typing = true }  // the whole name is selected, so typing replaces it
            .onSubmit { save() }.onExitCommand { editing = false }
            .onChange(of: typing) { if !typing { save() } }
          Group {
            Button { save() } label: { Image(systemName: "checkmark") }.help("Save (Return)").accessibilityLabel("Save name")
            Button { editing = false } label: { Image(systemName: "xmark") }.help("Cancel (Escape)").accessibilityLabel("Cancel renaming")
          }
          .font(.system(size: 13, weight: .semibold)).buttonStyle(Pill(icon: true))
        }
        .frame(maxWidth: 440).environment(\.layoutDirection, .leftToRight)
        .background(OutsideClick { save() })
        .onDisappear { save() }
      } else {
        HStack(spacing: 4) {
          Text(session.name).lineLimit(1).truncationMode(.middle)
          if over { Image(systemName: "pencil").font(.system(size: 12)) }
        }
        .contentShape(Rectangle()).help("Rename")
        .onHover { inside in over = inside; if inside { NSCursor.iBeam.set() } else { NSCursor.arrow.set() } }
        .onTapGesture { over = false; editing = true }
        .accessibilityAction(named: "Rename") { editing = true }
      }
    }
    .font(.ui(15, 600)).environment(\.layoutDirection, hasArabic(editing ? name : session.name) ? .rightToLeft : .leftToRight)
  }
}

struct HistoryList: View {
  @EnvironmentObject var app: AppModel
  @State private var query = ""
  @State private var renaming: UUID?
  var body: some View {
    let q = fold(query), shown = q.isEmpty ? app.sessions : app.sessions.filter { fold($0.name + " " + plain($0.me) + " " + plain($0.others)).contains(q) }
    SearchField(hint: "Search transcripts", text: $query)
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 2) {
        ForEach(Self.days(shown), id: \.name) { day in
          Text(day.name).font(.ui(13, 600)).foregroundStyle(Theme.muted.color).padding(.horizontal, 12).padding(.top, 16).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
          ForEach(day.sessions) { s in Row(s: s, renaming: $renaming).transition(.opacity.combined(with: .scale(scale: 0.97))) }
        }
        if shown.isEmpty {
          Text(q.isEmpty ? "Your calls, dictations and files will be kept here, on this Mac." : "Nothing matches.").font(.ui(15)).foregroundStyle(Theme.muted.color).multilineTextAlignment(.center).frame(maxWidth: 260).frame(maxWidth: .infinity).padding(.top, 60)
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
    /// In words, so that nobody takes it for a time of day.
    static func length(_ seconds: Double) -> String {
      let t = Int(seconds.rounded()), h = t / 3600, m = t % 3600 / 60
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
          Image(systemName: s.kind == .call ? "phone.fill" : s.kind == .file ? "waveform" : "mic.fill").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.string.color)
            .frame(width: 30, height: 30).background(app.page.session?.id == s.id ? Theme.card.color : Theme.secondary.color, in: RoundedRectangle(cornerRadius: 9)).frame(width: 32, height: 32)
        }
      }
      .accessibilityHidden(true)
    }
    var body: some View {
      let live = app.page.live && app.page.session?.id == s.id, open = app.page.session?.id == s.id, tools = (over || here) && renaming != s.id && !live
      HStack(alignment: .top, spacing: 12) {
        tile.padding(.top, 1)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 10) {
            if renaming == s.id {
              TranscriptTitle(session: s, editing: Binding(get: { renaming == s.id }, set: { renaming = $0 ? s.id : nil }))
            } else { Text(s.name).lineLimit(1).truncationMode(.middle) }
            Spacer(minLength: 0)
            Text(Date().timeIntervalSince(s.at) < 6 * 86400 ? s.at.formatted(date: .omitted, time: .shortened) : s.at.formatted(.dateTime.month(.abbreviated).day())).font(.ui(12.5, tabular: true)).foregroundStyle(Theme.muted.color).fixedSize().opacity(tools ? 0 : 1).frame(width: renaming == s.id ? 0 : nil).clipped()
          }
          .font(.ui(15, 600))
          HStack(spacing: 10) {
            if live { Text("Recording").fontWeight(.semibold).foregroundStyle(Theme.danger.color) }
            else {
              if s.duration > 0 { Text(Self.length(s.duration)) }
              if let l = s.lang ?? s.langOthers { Text(langName(l)) }
              if s.missing != nil { Text("Text incomplete").foregroundStyle(Theme.danger.color) }
            }
          }
          .font(.ui(12.5, 500, tabular: true)).foregroundStyle(Theme.muted.color).lineLimit(1)
          let text = preview, rtl = hasArabic(text)
          Text(text).font(.ui(13.5)).foregroundStyle(Theme.muted.color).lineLimit(1).frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
            .environment(\.layoutDirection, .leftToRight)
        }
      }
      .overlay(alignment: .topTrailing) {
        if tools {
          HStack(spacing: 0) {
            Button { renaming = s.id } label: { Image(systemName: "pencil") }.help("Rename").accessibilityLabel("Rename \(s.name)")
            Button { app.deleting = s } label: { Image(systemName: "trash") }.help("Delete").accessibilityLabel("Delete \(s.name)")
          }
          .font(.system(size: 13, weight: .medium)).buttonStyle(Pill(tint: Theme.ink.color, icon: true))
          .background(Theme.secondary.color, in: Capsule()).padding(.top, -7).padding(.trailing, -4).transition(.opacity)
        }
      }
      .padding(.horizontal, 12).padding(.vertical, 10)
      .background(Theme.accent.color.opacity(open ? 1 : over ? 0.5 : 0), in: RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.string.color, lineWidth: 2).opacity(here && renaming != s.id ? 1 : 0))
      .contentShape(RoundedRectangle(cornerRadius: 16)).focusEffectDisabled()
      .onHover { over = $0 }.animation(.easeOut(duration: 0.15), value: over)
      .onTapGesture { if renaming == nil { app.show(s) } }
      .focusable(renaming != s.id).focused($here)  // arrows or Tab move here; Return opens, Delete deletes
      .onKeyPress(keys: [.return, .space]) { _ in app.show(s); return .handled }
      .onKeyPress(keys: [.delete]) { k in guard !live, k.modifiers.isEmpty else { return .ignored }; app.deleting = s; return .handled }
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
      .accessibilityAction { app.show(s) }.accessibilityAction(named: "Rename") { renaming = s.id }.accessibilityAction(named: "Delete") { app.deleting = s }
      .contextMenu {
        Button("Open") { app.show(s) }.disabled(app.mode != .idle)
        Button("Rename") { renaming = s.id }
        Button("Copy Text") { app.copy(s) }
        Button("Save Text…") { app.export(s) }
        if s.files != nil { Button("Show Audio in Finder") { app.reveal(s) } }
        Divider()
        Button("Delete…", role: .destructive) { app.deleting = s }.disabled(live)
      }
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
          Button { app.install(p.file) } label: { HStack(spacing: 6) { Image(systemName: "arrow.down.to.line").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.string.color); Text(st?.error == nil ? megabytes(p.bytes) : "Try again") } }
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
      point("mic", "Your microphone", "macOS will ask to let Earshot use the microphone. It hears your side\(call ? ", shown as Me" : "").")
      if call {
        point("speaker.wave.2", app.callApp == "" ? "Sound from this Mac" : "Sound from \(app.appName)", "Then macOS will ask for system audio. Earshot listens to what the call plays, shown as Others. It does not record your screen.")
        point("person.2", "Ask everyone first", "Tell the people on the call that you are recording, and get their consent.")
        point("headphones", "Headphones help", "Through speakers, the microphone also hears the others, and their words can appear twice.")
      }
      point("lock", "It stays on this Mac", "Sound is saved and turned into text here. Nothing is uploaded.")
      Button { app.primed(call: call) } label: { Text("Continue").font(.ui(16, 600)).frame(maxWidth: .infinity).frame(height: 44) }
        .buttonStyle(Pill(kind: .filled)).keyboardShortcut(.defaultAction).padding(.top, 6)
    }
    .padding(.horizontal, 22).padding(.top, 20)
  }
  private func point(_ icon: String, _ title: String, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: icon).font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.string.color).frame(width: 24, height: 22).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) { Text(title).font(.ui(15.5, 600)); Text(text).font(.ui(14.5)).lineSpacing(3.5).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true) }
    }
    .accessibilityElement(children: .combine)
  }
}

struct General: View {
  @EnvironmentObject var app: AppModel
  @ObservedObject var updates: Updates
  var body: some View {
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
    }
    .padding(.horizontal, 22).padding(.top, 14)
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
      Text("Speech recognition is based on [tinyasr](https://github.com/dkaraush/tinyasr). Earshot is free software under the GPL-3.0: [source code](https://github.com/MohammadMRD/earshot). The Onest and Vazirmatn fonts are under the SIL Open Font License.")
      Button("Show licenses") { if let u = Bundle.main.resourceURL { NSWorkspace.shared.activateFileViewerSelecting([u.appending(path: "Licenses"), u.appending(path: "Fonts")]) } }.buttonStyle(Pill(kind: .soft))
    }
    .font(.ui(15.5)).lineSpacing(5).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 22).padding(.top, 16)
  }
}
