import SwiftUI
import EarshotCore

struct RootView: View {
  @EnvironmentObject var app: AppModel
  @ObservedObject var page: Page
  @Environment(\.accessibilityReduceMotion) private var still
  @Environment(\.openWindow) private var openWindow
  @State private var dropping = false
  @State private var toast = CGRect.zero
  @State private var clear = EdgeInsets()  // what floats over the transcript above and below
  private var glass = GlassPreference()
  init(page: Page) { self.page = page }

  var body: some View {
    GeometryReader { box in
      let blank = page.session == nil
      let dropping = dropping && app.panel == nil && app.deleting == nil  // a panel takes no files
      let blocked = app.deleting != nil || app.importing || app.exporting || dropping, covered = blocked || app.panel != nil
      ZStack {
        VStack(spacing: 0) {
          Header(wide: box.size.width >= 900)
          Notices()
          if blank { Opening(size: box.size).frame(maxHeight: .infinity) } else { SessionView(page: page, wide: box.size.width >= 700, still: still, toast: toast, height: box.size.height, clear: $clear) }
          Dock(call: page.session?.kind == .call)
            .background(alignment: .top) {
              if !blank, !glass.enabled { LinearGradient(colors: [Theme.background.color.opacity(0), Theme.background.color], startPoint: .top, endPoint: .bottom).frame(height: 40).offset(y: -40).allowsHitTesting(false) }
            }
            .background(glass.enabled ? .clear : Theme.background.color)
          if blank { Color.clear.frame(height: box.size.height * 0.11) }  // the dock sinks to the edge when text arrives
        }
        .background { if glass.enabled, !blank {
          // Under everything that floats, so that the glass has words to bend below and none to fight with above.
          TranscriptText(page: page, guess: page.guess, player: app.player, still: still, toast: toast, clear: clear)
            .mask { VStack(spacing: 0) {
              // lines dissolve right under what floats above; behind it, half a line would only be noise
              // slowly at first: the tips of letters above would show as dots
              Color.clear.frame(height: max(0, clear.top - 4))
              LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.05), location: 0.4), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom).frame(height: 24)
              Color.black
              LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.35), location: 0.3), .init(color: .clear, location: 0.6)], startPoint: .top, endPoint: .bottom).frame(height: clear.bottom)
            } }
            .transition(.opacity)
        } }
        .modifier(Haze(on: app.panel != nil || app.deleting != nil))
        .covered(covered)
        Toasts()
          .onGeometryChange(for: CGRect.self) { g in
            let r = g.frame(in: .named("window"))
            return CGRect(x: r.minX, y: box.size.height - r.maxY, width: r.width, height: r.height)
          } action: { toast = $0 }
          .padding(.horizontal, 24).padding(.bottom, blank ? 20 : glass.enabled ? 208 : 178).frame(maxHeight: .infinity, alignment: .bottom)
          .covered(covered)
        Panels(size: box.size).modifier(Haze(on: app.deleting != nil)).covered(blocked || app.panel == nil)
        if dropping { DropHint() }
        if let s = app.deleting {
          DeleteQuestion(session: s).transition(still ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
        }
      }
      .coordinateSpace(name: "window")
      .animation(still ? .easeOut(duration: 0.15) : Theme.panel, value: app.deleting?.id)
    }
    .background { if glass.enabled { Depth() } else { Theme.background.color } }
    .foregroundStyle(Theme.ink.color).font(.ui(14)).tint(Theme.string.color)
    .ignoresSafeArea()
    .frame(minWidth: 480, minHeight: 560)
    .onAppear { app.showWindow = { openWindow(id: "main"); NSApp.activate() }; app.string.still = still; app.bar.still = still }.onChange(of: still) { app.string.still = still; app.bar.still = still }
    .onChange(of: glass.enabled && (app.panel != nil || app.deleting != nil)) { app.string.slow = $1 }
    .background(WindowWatch { app.string.visible = $0; page.guess.visible = $0; if $0 { app.looked() } })
    .onDrop(of: [.fileURL], isTargeted: $dropping.animation(.easeOut(duration: 0.15))) { items in
      guard app.deleting == nil, app.panel == nil, let item = items.first else { return false }
      _ = item.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in app.transcribe(url) } } }
      return true
    }
    .fileImporter(isPresented: $app.importing, allowedContentTypes: AppModel.fileTypes) { if case .success(let url) = $0 { app.transcribe(url) } }
  }
}

/// Out of focus while something lies on top. The glass above still finds shapes to bend.
struct Haze: ViewModifier {
  let on: Bool
  private var glass = GlassPreference()
  @Environment(\.accessibilityReduceMotion) private var still
  init(on: Bool) { self.on = on }
  func body(content: Content) -> some View {
    content.blur(radius: on && glass.enabled ? Glass.haze : 0).animation(still ? nil : Theme.panel, value: on)
  }
}

/// Nothing is drawn while the window is hidden, minimised or covered.
struct WindowWatch: NSViewRepresentable {
  let change: (Bool) -> Void
  final class V: NSView {
    var change: (Bool) -> Void = { _ in }, token: NSObjectProtocol?
    override func viewDidMoveToWindow() {
      token.map(NotificationCenter.default.removeObserver)
      guard let w = window else { change(false); return }
      if Launch.has("--check") { w.alphaValue = 0; w.ignoresMouseEvents = true }
      if w.toolbar == nil { w.toolbar = NSToolbar(); w.toolbarStyle = .unified; w.titlebarSeparatorStyle = .none }  // centres the window buttons on the header
      // With any toolbar, SwiftUI answers a window layout during an animation by setting the frame again, larger every
      // time, until AppKit ends the app. It happens when the window shrinks in one step: tiling, a window manager.
      // That answer only serves a minimum size that animates, and this one never changes.
      if let host = w.contentView { NotificationCenter.default.removeObserver(host, name: NSNotification.Name("NSWindowDidLayoutNotification"), object: w) }
      change(w.occlusionState.contains(.visible) || Launch.shots != nil)
      token = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.change(w.occlusionState.contains(.visible) || Launch.shots != nil) }
      }
    }
  }
  func makeNSView(context: Context) -> V { let v = V(); v.change = change; return v }
  func updateNSView(_ v: V, context: Context) {}
}

/// The string curled into an ear around the key, as on the app icon.
struct Mark: View {
  /// In a square of 24, from the top: the string, how thick it is, and the key. The menu bar draws the same ear.
  nonisolated static let string: Path = {
    var p = Path()
    p.move(to: CGPoint(x: 1.92, y: 11.34))
    p.addCurve(to: CGPoint(x: 13.18, y: 1.71), control1: CGPoint(x: 6.66, y: 11.34), control2: CGPoint(x: 3.85, y: 1.71))
    p.addCurve(to: CGPoint(x: 22.08, y: 10.28), control1: CGPoint(x: 18.47, y: 1.71), control2: CGPoint(x: 22.08, y: 5.43))
    p.addCurve(to: CGPoint(x: 17.09, y: 19.28), control1: CGPoint(x: 22.08, y: 14.54), control2: CGPoint(x: 18.76, y: 15.42))
    p.addCurve(to: CGPoint(x: 7.57, y: 18.12), control1: CGPoint(x: 15.04, y: 23.91), control2: CGPoint(x: 8.37, y: 22.93))
    return p
  }()
  nonisolated static let width = 3.43, key = CGRect(x: 8.88, y: 6.20, width: 8.6, height: 8.6)
  var body: some View {
    Canvas { g, s in
      let k = s.width / 24, scale = CGAffineTransform(scaleX: k, y: k)
      g.stroke(Self.string.applying(scale), with: .color(Theme.string.color), style: StrokeStyle(lineWidth: Self.width * k, lineCap: .round))
      g.fill(Path(ellipseIn: Self.key.applying(scale)), with: .color(Theme.primary.color))
    }
    .aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
  }
}

struct Header: View {
  @EnvironmentObject var app: AppModel
  let wide: Bool
  private var status: String {
    if app.resuming { return "Resuming" }
    if app.mode == .paused { return "Paused" }
    if app.muted || app.mode == .idle && app.callApp != nil && app.startMuted { return "Your microphone is off" }
    if app.behind >= 5 { return "Writing \(clock(app.behind)) behind" }
    return switch app.mode {
    case .starting: "Starting"
    case .live: app.page.session?.kind == .call ? !wide ? "Recording a call" : "Recording you and \(app.page.session?.app ?? "the call")" : "Recording your microphone"
    case .paused: "Paused"
    case .stopping: "Finishing the text"
    case .file: "Transcribing"
    case .idle: !app.loaded ? "Starting" : app.ready ? "Ready" : "Needs a language pack"
    }
  }
  var body: some View {
    HStack(spacing: 2) {
      HStack(spacing: 11) {
        Mark().frame(height: 26)
        VStack(alignment: .leading, spacing: 0) {
          Text("Earshot").font(.ui(17, 600)).tracking(-0.3).accessibilityAddTraits(.isHeader)
          Text(status).font(.ui(12.5, tabular: true)).foregroundStyle(Theme.muted.color).lineLimit(1).contentTransition(.opacity).animation(.easeOut(duration: 0.2), value: status)
        }
      }
      .padding(.leading, glass.enabled ? 10 : 0).padding(.trailing, glass.enabled ? 16 : 0).frame(height: 42).modifier(Sheet(shape: Capsule()))
      .padding(.leading, 88)  // clear of the window buttons
      Spacer(minLength: 8)
      HStack(spacing: 2) { actions }.padding(glass.enabled ? 4 : 0).modifier(Sheet(shape: Capsule()))
        .opacity(glass.enabled && app.panel != nil ? 0 : 1).animation(Theme.panel, value: app.panel == nil)  // the panel grows out of it
    }
    .padding(.trailing, glass.enabled ? 10 : 14).frame(height: glass.enabled ? 62 : 54)
  }
  private var glass = GlassPreference()
  init(wide: Bool) { self.wide = wide }
  @ViewBuilder private var actions: some View {
    nav("Open file", .fileHeadphone) { app.importing = true }.disabled(app.mode != .idle || !app.ready)
    nav("Transcripts", .rotateCcwClock) { app.open(.history) }
    nav("Settings", .settings) { app.openSettings() }
  }
  private func nav(_ title: String, _ icon: Icon, _ act: @escaping () -> Void) -> some View {
    Button(action: act) { icon.label(title, wide: wide) }
      .buttonStyle(Pill(tint: glass.enabled ? nil : Theme.muted.color, icon: !wide)).help(title).accessibilityLabel(title)
  }
}

/// Before there is any text: the language on offer, or an invitation to speak.
struct Opening: View {
  @EnvironmentObject var app: AppModel
  let size: CGSize
  var body: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      if let p = app.offer {
        let names = p.nativeNames, big = names.count < 3
        VStack(spacing: 4) {
          Text(names.joined(separator: ", ")).font(.ui(min(big ? 124 : 50, size.width * (big ? 0.18 : 0.075)), 700)).tracking(hasArabic(names[0]) ? 0 : -1.5).multilineTextAlignment(.center).minimumScaleFactor(0.5)
          Text(p.name).font(.ui(17)).foregroundStyle(Theme.muted.color)
        }
        .modifier(FocusIn()).id(p.file)
        Text("Download a language once, then transcribe with no connection.").font(.ui(17, 500)).multilineTextAlignment(.center).frame(maxWidth: 300).padding(.top, 24)
        Text("Your audio never leaves this Mac.").font(.ui(14)).foregroundStyle(Theme.muted.color).padding(.top, 8)
      } else if app.ready {
        VStack(spacing: 14) {
          Text(app.callApp == nil ? "Say something." : "Join the call.").font(.ui(min(68, size.width * 0.105), 600)).tracking(-2).accessibilityAddTraits(.isHeader)
            .contentTransition(.opacity)
          Text(app.callApp == nil ? "Press Record and speak, or open an audio or video file. You can drop one here too."
               : app.startMuted ? "Earshot records only the call. Your call still hears you." : "Press Record when it starts. Your microphone becomes Me, and \(app.callApp == "" ? "everything this Mac plays" : app.appName) becomes Others.")
            .font(.ui(17)).lineSpacing(5).foregroundStyle(Theme.muted.color).multilineTextAlignment(.center).frame(maxWidth: 400).fixedSize(horizontal: false, vertical: true)
        }
        .modifier(FocusIn()).id(app.callApp == nil)
      }
    }
    .padding(.horizontal, 24).padding(.bottom, 22).frame(maxWidth: .infinity)
  }
}

struct SessionView: View {
  @EnvironmentObject var app: AppModel
  @ObservedObject var page: Page
  let wide: Bool, still: Bool
  let toast: CGRect, height: CGFloat
  @Binding var clear: EdgeInsets
  @State private var copied = false
  @Namespace private var bar
  private var glass = GlassPreference()
  init(page: Page, wide: Bool, still: Bool, toast: CGRect, height: CGFloat, clear: Binding<EdgeInsets>) {
    self.page = page; self.wide = wide; self.still = still; self.toast = toast; self.height = height; _clear = clear
  }
  var body: some View {
    if let s = page.session {
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          VStack(alignment: .leading, spacing: 4) {
            TranscriptTitle(session: s, editing: Binding(get: { app.renaming == s.id }, set: { app.renaming = $0 ? s.id : nil }), hugs: glass.enabled)
              .id(s.id)
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 10) { about(s) }
              if glass.enabled { Text(when(s.at)) }
              HStack(spacing: 10) { about(s) }
            }
            .font(.ui(13, tabular: true)).foregroundStyle(Theme.muted.color).lineLimit(1)
          }
          .padding(.leading, glass.enabled ? 24 : 0).padding(.trailing, glass.enabled ? 18 : 0).frame(height: 50).modifier(Sheet(shape: Capsule()))
          Spacer(minLength: 8)
          if app.renaming != s.id { side(s) }  // room for a long name
        }
        .frame(maxWidth: glass.enabled ? 744 : 696).padding(.horizontal, glass.enabled ? 12 : 28).frame(height: 52).padding(.top, glass.enabled ? 2 : 6)
        if let gap = s.missing, !page.live {
          HStack(spacing: 12) {
            Text("The text is incomplete: \(clock(max(1, gap))) of sound was not written yet. The recording is safe.").font(.ui(14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button("Finish the text") { app.finishText() }.buttonStyle(Pill(kind: .filled)).fixedSize()
          }
          .padding(.leading, 16).padding([.trailing, .vertical], 8).background(glass.enabled ? .clear : Theme.secondary.color, in: RoundedRectangle(cornerRadius: 18)).modifier(Sheet(shape: RoundedRectangle(cornerRadius: 18))).frame(maxWidth: 712).padding(.horizontal, 18).padding(.vertical, 4)
        }
        ZStack(alignment: .top) {
          if glass.enabled {  // the text itself lies under the whole window
            Color.clear.allowsHitTesting(false).onGeometryChange(for: EdgeInsets.self) {
              let r = $0.frame(in: .named("window")); return EdgeInsets(top: r.minY, leading: 0, bottom: max(0, height - r.maxY), trailing: 0)
            } action: { clear = $0 }
          } else { TranscriptText(page: page, guess: page.guess, player: app.player, still: still, toast: toast) }
          if s.isEmpty, !page.live, s.missing == nil { Text("No speech recognized.").font(.ui(17)).foregroundStyle(Theme.muted.color).padding(.top, 24) }
        }
      }
      .transition(.opacity.combined(with: .offset(y: 24)))
    }
  }
  private func when(_ d: Date) -> String {
    let time = d.formatted(date: .omitted, time: .shortened)
    return Calendar.current.isDateInToday(d) ? "Today, \(time)" : "\(d.formatted(.dateTime.month(.abbreviated).day().year())), \(time)"
  }
  @ViewBuilder private func about(_ s: Session) -> some View {
    if s.isPrivate == true { Private() }
    if let l = s.lang { Text(langName(l)).fontWeight(.medium) }
    Text(when(s.at)); if !page.live, s.duration > 0 { Text(clock(s.duration)) }
  }
  /// New and the tools: two drops of glass, one while there is only the menu.
  @ViewBuilder private func side(_ s: Session) -> some View {
    let new = Button { app.newRecording() } label: { Icon.plus.label("New", wide: wide || !glass.enabled) }.help("New recording").accessibilityLabel("New recording").disabled(app.dictation.busy)
    if #available(macOS 26, *), glass.enabled {
      GlassEffectContainer(spacing: 12) {
        HStack(spacing: 8) {
          if !page.live { new.buttonStyle(Pill(icon: !wide)).fixedSize().padding(4).modifier(Sheet(shape: Capsule())).glassEffectID("new", in: bar) }
          HStack(spacing: 0) { tools(s) }.fixedSize().padding(4).modifier(Sheet(shape: Capsule())).glassEffectID("tools", in: bar)
        }
      }
      .animation(still ? nil : Theme.sink, value: page.live)
      .opacity(app.panel == nil ? 1 : 0).animation(Theme.panel, value: app.panel == nil)
    } else {
      if !page.live { new.buttonStyle(Pill(kind: .soft)) }
      tools(s)
    }
  }
  @ViewBuilder private func tools(_ s: Session) -> some View {
    let tint = glass.enabled ? nil : Theme.muted.color, quiet = Pill(tint: tint, icon: !wide)
    Group {
      if !page.live, s.files != nil { PlayButton(player: app.player, wide: wide) }
      if !page.live, !s.isEmpty {
        let wide = wide && !glass.enabled && s.marks == nil  // the glass and the marks leave the room to the name
        Button { app.copy(s); copied = true; Task { try? await Task.sleep(for: .seconds(1.6)); copied = false } } label: {
          (copied ? Icon.check : .copy).label(copied ? "Copied" : "Copy", wide: wide)
        }
        .buttonStyle(Pill(tint: tint, icon: !wide)).help("Copy")
        ShareLink(item: s.text) { Icon.share.label("Share", wide: wide) }.buttonStyle(Pill(tint: tint, icon: !wide)).help("Share")
        Button { app.export(s) } label: { Icon.download.label("Save text", wide: wide) }.buttonStyle(Pill(tint: tint, icon: !wide)).help("Save text")
      }
      if let n = s.marks?.count {
        Button { NSApp.transcript?.goToMark(1) } label: { HStack(spacing: 5) { Icon.flag.view(); Text("\(n)").font(.ui(13, 500, tabular: true)) }.padding(.horizontal, wide ? 0 : 6) }
          .help("Go to the next marked moment").accessibilityLabel("Next of \(n) marked moment\(n == 1 ? "" : "s")")
      }
      More(s: s) { app.renaming = s.id }
    }
    .buttonStyle(quiet)
  }
}
/// The sign of a transcript that AI apps do not get.
struct Private: View {
  var body: some View {
    HStack(spacing: 4) { Icon.lock.view(12); Text("Private") }.fixedSize().help("Hidden from AI apps connected to Earshot").accessibilityElement(children: .combine)
  }
}
struct PlayButton: View {
  @ObservedObject var player: Player
  let wide: Bool
  var body: some View {
    let on = player.playing != nil
    Button { player.toggle() } label: {
      (on ? Icon.pause : .play).label(on ? "Pause" : "Play", wide: wide)
    }
    .help(on ? "Pause" : "Play")
  }
}

// ---- the dock ----
struct Dock: View {
  @EnvironmentObject var app: AppModel
  let call: Bool
  private var glass = GlassPreference()
  private static let side: CGFloat = 86  // Pause sits on the string, this far right of the key, and Mark as far left
  init(call: Bool) { self.call = call }
  var body: some View {
    let offer = app.offer, load = offer.flatMap { app.installs[$0.file] }, loading = load?.task != nil
    VStack(spacing: 0) {
      ZStack {
        SoundString(motion: app.string, rings: offer == nil, open: glass.enabled, gap: app.recorded ? Self.side : nil)
        if call, app.mode == .live {
          HStack { Text("Others").foregroundStyle(Theme.string.color); Spacer(); Text(app.muted ? "Your microphone is off" : "Me").foregroundStyle(Theme.danger.color) }
            .font(.ui(13, 600)).padding(.horizontal, 22).offset(y: -46).transition(.opacity).accessibilityHidden(true)
        }
        Key(offer: offer, loading: loading, failed: load?.error != nil)
        if app.recorded { MarkButton().offset(x: -Self.side).transition(.opacity); PauseButton().offset(x: Self.side).transition(.opacity) }
      }
      .frame(height: 128)
      Group {
        if let offer { DownloadInfo(pack: offer, load: load).transition(.opacity) } else { Controls().transition(.opacity) }
      }
      .frame(height: offer == nil ? 44 : 84, alignment: .top)
    }
    .padding(.bottom, glass.enabled ? 6 : 12)
    .modifier(Sheet(shape: RoundedRectangle(cornerRadius: 34))).frame(maxWidth: glass.enabled ? 744 : nil).padding(glass.enabled ? 12 : 0)
  }
}

/// One shape for the whole life of the app: the Download capsule becomes the record key when the language is ready.
struct Key: View {
  @EnvironmentObject var app: AppModel
  let offer: Pack?, loading: Bool, failed: Bool
  @State private var pressed: String?
  @State private var resumed = 0.0  // when a click on this key resumed
  @Environment(\.accessibilityReduceMotion) private var still

  private var action: String { "\(app.mode) \(app.run) \(offer?.file ?? "") \(loading)" }
  private var name: String {
    if let offer { return loading ? "Cancel" : failed ? "Try again" : "Download \(megabytes(offer.bytes))" }
    return switch app.mode { case .idle: "Record"; case .starting: "Cancel recording"; case .live: "Stop recording"; case .paused: app.pausing ? "Pausing" : app.resuming ? "Resuming" : "Resume recording"; case .stopping: "Finishing"; case .file: "Cancel transcription" }
  }
  private var busy: Bool { app.mode == .stopping || app.pausing }  // a pause is finished before anything else

  var body: some View {
    let pill = offer != nil, quiet = busy || app.done || app.mode == .starting
    let fill = pill && loading ? Theme.secondary : quiet ? Theme.string : Theme.primary
    Button {
      // A press belongs to the action it started on: if a file ends while Cancel is held, letting go must not record.
      if let p = pressed, p != action { return }
      // the second click of a double click on Record is not a Cancel, nor is that on Resume a Stop
      if let e = NSApp.currentEvent, e.type == .leftMouseUp {
        if e.clickCount > 1, app.mode == .starting || app.mode == .live && e.timestamp - resumed < NSEvent.doubleClickInterval { return }
        if app.mode == .paused { resumed = e.timestamp }
      }
      if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.isARepeat == true { return }
      if let offer { loading ? app.cancelInstall(offer.file) : app.install(offer.file) } else { app.press() }
    } label: {
      ZStack {
        if pill { HStack(spacing: 7) { if !loading && !failed { Icon.arrowDownToLine.view(20) }; Text(name) }.font(.ui(17, 600)).foregroundStyle(loading ? Theme.ink.color : Theme.onPrimary.color).transition(.opacity) }
        else { Lamp(mode: app.mode, done: app.done).transition(.opacity) }
      }
      .frame(width: pill ? (loading ? 130 : failed ? 150 : 220) : 84, height: pill ? 62 : 84)
      .background { RoundedRectangle(cornerRadius: 42, style: .circular).fill(fill.color).shadow(color: quiet || loading ? .clear : Theme.primary.color.opacity(0.45), radius: 9, y: 8) }
      .contentShape(RoundedRectangle(cornerRadius: 42, style: .circular))
    }
    .buttonStyle(Press(still: still) { down in if down { pressed = action } else { DispatchQueue.main.async { pressed = nil } } })
    .disabled(busy).accessibilityLabel(name)
    .animation(Theme.key, value: action).animation(.easeOut(duration: 0.3), value: app.done)
  }
  struct Press: ButtonStyle {
    let still: Bool, change: (Bool) -> Void
    func makeBody(configuration c: Configuration) -> some View {
      c.label.scaleEffect(c.isPressed && !still ? 0.92 : 1).animation(Theme.key, value: c.isPressed).onChange(of: c.isPressed) { change(c.isPressed) }
    }
  }
}
/// Circle to record or resume, square to stop or cancel, a drop while finishing, a check when done.
struct Lamp: View {
  let mode: AppModel.Mode, done: Bool
  var body: some View {
    let busy = mode == .stopping, check = done && mode == .idle, round = mode == .idle || mode == .paused
    let size: CGFloat = check ? 0 : busy ? 12 : round ? 30 : 26
    ZStack {
      RoundedRectangle(cornerRadius: busy || round ? size / 2 : 7, style: .circular).fill(busy ? Theme.background.color : Theme.onPrimary.color).frame(width: size, height: size)
      Check().trim(from: 0, to: check ? 1 : 0).stroke(Theme.background.color, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        .frame(width: 36, height: 36).opacity(check ? 1 : 0).animation(check ? .easeOut(duration: 0.35).delay(0.12) : .easeOut(duration: 0.12), value: check)
    }
    .animation(Theme.key, value: size)
  }
  struct Check: SwiftUI.Shape {
    func path(in r: CGRect) -> Path { let k = r.width / 24; return Path { p in p.move(to: CGPoint(x: 4 * k, y: 12 * k)); p.addLine(to: CGPoint(x: 9 * k, y: 17 * k)); p.addLine(to: CGPoint(x: 20 * k, y: 6 * k)) } }
  }
}

struct MicButton: View {
  @EnvironmentObject var app: AppModel
  let off: Bool
  var body: some View {
    Button { app.toggleMic() } label: {
      (off ? Icon.micOff : .mic).view(22)
        .frame(width: 44, height: 44)
    }
    .buttonStyle(Pill(kind: off ? .filled : .soft, icon: true))
    .accessibilityLabel(app.micCommand).help("Only stops Earshot. Your call still hears you.")
  }
}

/// Beside the key while there is a recording: Pause, and in a pause Finish.
struct PauseButton: View {
  @EnvironmentObject var app: AppModel
  @State private var pressed: String?
  @State private var pausedAt = 0.0  // when a click on this button paused
  var body: some View {
    let paused = app.mode == .paused && !app.resuming, action = "\(paused) \(app.run)"
    Button {
      // A press belongs to what the button was when it began: Pause from the menu while it is held must not make it a Finish.
      if let p = pressed, p != action { return }
      if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.isARepeat == true { return }
      let click = NSApp.currentEvent.flatMap { $0.type == .leftMouseUp ? $0 : nil }
      // The second click of a double click on Pause is not a Finish. A Pause is never left out.
      if paused, let click, click.clickCount > 1, click.timestamp - pausedAt < NSEvent.doubleClickInterval { return }
      if paused { app.stopPressed() } else { app.pause(); pausedAt = click?.timestamp ?? 0 }
    } label: {
      ZStack {
        if paused { RoundedRectangle(cornerRadius: 3.5, style: .circular).frame(width: 14, height: 14) } else { Icon.pause.view(20) }
      }
      .frame(width: 44, height: 44)
    }
    .buttonStyle(Pill(kind: .soft, icon: true) { down in if down { pressed = action } else { DispatchQueue.main.async { pressed = nil } } })
    .accessibilityLabel(paused ? "Finish recording" : "Pause recording")
    .help(paused ? "Finish this recording" : "Nothing is recorded until you resume")
    .overlay(alignment: .bottom) { Text(paused ? "Finish" : "Pause").font(.ui(13, 500)).fixedSize().offset(y: 20).accessibilityHidden(true).allowsHitTesting(false) }
  }
}

/// Marks this moment as important, also in a pause. One press, and the button says that it worked.
struct MarkButton: View {
  @EnvironmentObject var app: AppModel
  var body: some View {
    let done = app.justMarked
    Button { if NSApp.currentEvent?.type != .keyDown || NSApp.currentEvent?.isARepeat == false { app.mark() } } label: {
      (done ? Icon.flagged : .flag).view(20).foregroundStyle(done ? Theme.primary.color : Theme.ink.color).frame(width: 44, height: 44)
    }
    .buttonStyle(Pill(kind: .soft, icon: true))
    .accessibilityLabel("Mark this moment")
    .help("Mark this moment as important, \(app.dictation.shortcuts[.mark]!.label) in any app")
    .overlay(alignment: .bottom) { Text(done ? "Marked" : "Mark").font(.ui(13, 500)).fixedSize().offset(y: 20).accessibilityHidden(true).allowsHitTesting(false) }
  }
}

struct Controls: View {
  @EnvironmentObject var app: AppModel
  @Environment(\.onGlass) private var onGlass
  var body: some View {
    let idle = app.mode == .idle
    HStack(spacing: onGlass ? 4 : 0) {
      HStack(spacing: 0) {
        if app.canMute { MicButton(off: app.muted) } else {
          SourceMenu().opacity(idle ? 1 : 0)
          if idle && app.callApp != nil { MicButton(off: app.startMuted) }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).disabled(!idle && !app.canMute)
      HStack(spacing: 8) {
        switch app.mode {
        case .starting: Text("Cancel")
        case .stopping: Text("Finishing").foregroundStyle(Theme.muted.color)
        case .live: Text("Stop"); Elapsed(from: app.startedAt)
        case .paused: Text(app.pausing ? "Pausing" : app.resuming ? "Resuming" : "Resume"); Text(clock(app.pausedAt ?? 0)).fontWeight(.regular).foregroundStyle(Theme.muted.color)
        case .file: Text("Cancel"); Text("\(Int(app.progress * 100))%").fontWeight(.regular).foregroundStyle(Theme.muted.color)
        case .idle: Text("Record")
        }
      }
      .font(.ui(17, 600, tabular: true)).fixedSize().accessibilityHidden(true)
      LanguageMenu().frame(maxWidth: .infinity, alignment: .trailing).opacity(idle ? 1 : 0).disabled(!idle)
    }
    .animation(.easeOut(duration: 0.25), value: idle)
    .frame(maxWidth: 720).padding(.horizontal, onGlass ? 8 : 14).frame(height: 44)
  }
}
struct Elapsed: View {
  let from: Date?
  var body: some View {
    TimelineView(.periodic(from: from ?? .now, by: 1)) { t in Text(clock(from.map { t.date.timeIntervalSince($0) } ?? 0)).fontWeight(.regular).foregroundStyle(Theme.muted.color) }
  }
}
struct MenuFace: View {
  let title: String; var symbol: Icon? = nil; var image: NSImage? = nil
  var body: some View {
    // in a narrow window the picture alone says it better than three letters and an ellipsis
    ViewThatFits(in: .horizontal) { face(named: true); face(named: false) }
  }
  private func face(named: Bool) -> some View {
    HStack(spacing: 7) {
      if let image { Image(nsImage: image).resizable().frame(width: 18, height: 18) } else if let symbol { symbol.view() }
      if named || image == nil && symbol == nil { Text(title).lineLimit(1) }
      Icon.chevronDown.view(14).foregroundStyle(Theme.muted.color)
    }
  }
}
struct SourceMenu: View {
  @EnvironmentObject var app: AppModel
  var body: some View {
    Menu {
      Group {
      Picker("Source", selection: $app.callApp) {
        Icon.mic.label("Microphone").tag(String?.none)
      }.pickerStyle(.inline).labelsHidden()
      Picker("Call: your microphone and", selection: $app.callApp) {
        ForEach(choices) { a in Label { Text(a.playing ? "\(a.name), playing now" : a.name) } icon: { if let i = AppIcon.image(a.bundleID) { Image(nsImage: i) } else { Image(nsImage: Icon.phone.image) } }.tag(String?.some(a.bundleID)) }
        Icon.volume2.label("All sound on this Mac").tag(String?.some(""))
      }.pickerStyle(.inline)
      }
      .menuIcons()
    } label: { MenuFace(title: app.appName, symbol: app.callApp == nil ? .mic : .volume2, image: app.callApp.flatMap { $0.isEmpty ? nil : AppIcon.image($0) }) }
      .menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pill()).labelStyle(.titleAndIcon)
      .onHover { if $0 { app.refreshApps() } }
      .accessibilityLabel("Record from: \(app.callApp == nil ? "microphone" : "call, \(app.appName)")").help("What to record")
  }
  /// The remembered app stays in the list while it is closed.
  private var choices: [AudioApp] {
    guard let id = app.callApp, !id.isEmpty, !app.apps.contains(where: { $0.bundleID == id }) else { return app.apps }
    return app.apps + [AudioApp(bundleID: id, name: app.appName, playing: false)]
  }
}
struct LanguageMenu: View {
  @EnvironmentObject var app: AppModel
  var card = false  // on the card that offers to record, away from the window
  var body: some View {
    Menu {
      Picker("Language", selection: $app.lang) { Text("Detect automatically").tag("auto") }.pickerStyle(.inline).labelsHidden()
      ForEach(app.installed) { p in Picker(p.name, selection: $app.lang) { ForEach(p.langs, id: \.self) { Text(langName($0)).tag($0) } }.pickerStyle(.inline) }
      if !card { Divider(); Button("More Languages…") { app.open(.languages) } }
    } label: { MenuFace(title: app.lang == "auto" ? "Auto-detect" : langName(app.lang), symbol: .languages) }
      .menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pill(kind: card ? .soft : .ghost))
      .accessibilityLabel("Spoken language: \(app.lang == "auto" ? "detected automatically" : langName(app.lang))").help("Spoken language")
  }
}

struct DownloadInfo: View {
  @EnvironmentObject var app: AppModel
  let pack: Pack, load: Install?
  var body: some View {
    VStack(spacing: 4) {
      if let load, load.task != nil {
        Group {
          if load.done == 0 { Text("Connecting").foregroundStyle(Theme.muted.color) } else if load.done >= load.total { Text("Checking the download").foregroundStyle(Theme.muted.color) }
          else {
            HStack(spacing: 4) {
              Text(String(format: "%.1f", Double(load.done) / 1e6)).font(.ui(17, 600, tabular: true))
              Text("of \(megabytes(load.total))").foregroundStyle(Theme.muted.color)
            }
          }
        }
        .font(.ui(17)).padding(.top, 8)
        .accessibilityElement(children: .ignore).accessibilityLabel("Downloading \(pack.name)").accessibilityValue("\(100 * load.done / load.total) percent")
      } else {
        if let e = load?.error { Text(e).font(.ui(14, 500)).foregroundStyle(load!.soft ? Theme.muted.color : Theme.danger.color).multilineTextAlignment(.center) }
        Button("Choose another language") { app.open(.languages) }.buttonStyle(Pill())
      }
    }
    .frame(maxWidth: 440)
  }
}

// ---- messages ----
struct Notices: View {
  @EnvironmentObject var app: AppModel
  var body: some View {
    VStack(spacing: 8) {
      if !app.unsaved.isEmpty {
        row("\(app.unsaved.count == 1 ? "One transcript" : "\(app.unsaved.count) transcripts") could not be saved on this Mac and will be lost when you quit.", bad: true,
            [("Save text", { app.exportUnsaved() }), ("Try again", { app.retrySaving() })], close: nil)
      }
      if let n = app.notice {
        row(n.text, bad: n.bad, n.actions, close: { app.closeNotice() })
          .id(n.id).transition(.opacity.combined(with: .offset(y: -12)))
      }
    }
    .frame(maxWidth: glass.enabled ? 744 : 712).padding(.horizontal, glass.enabled ? 12 : 18).padding(.bottom, glass.enabled && (app.notice != nil || !app.unsaved.isEmpty) ? 6 : 0)
  }
  private var glass = GlassPreference()
  private func row(_ text: String, bad: Bool, _ actions: [(String, @MainActor () -> Void)], close: (() -> Void)?) -> some View {
    let words = Text(text).font(.ui(14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    let buttons = HStack(spacing: 4) { ForEach(Array(actions.enumerated()), id: \.offset) { i, a in Button(a.0, action: a.1).buttonStyle(Pill(kind: i == 0 ? .filled : .ghost)) } }.fixedSize()
    return HStack(alignment: .top, spacing: 8) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) { words.frame(minWidth: 280); buttons }
        VStack(alignment: .leading, spacing: 2) { words; buttons }
      }
      if let close { Button(action: close) { Icon.x.view() }.buttonStyle(Pill(icon: true)).accessibilityLabel("Dismiss message") }
    }
    .padding(.leading, 16).padding([.trailing, .vertical], 6)
    .background(bad ? Theme.primary.color.opacity(0.14) : glass.enabled ? .clear : Theme.secondary.color, in: RoundedRectangle(cornerRadius: 18))
    .modifier(Sheet(shape: RoundedRectangle(cornerRadius: 18), wash: Glass.firm))
    .accessibilityElement(children: .contain)
  }
}
struct Toasts: View {
  @EnvironmentObject var app: AppModel
  var body: some View {
    ZStack {
      if let t = app.toast {
        HStack(spacing: 2) {
          Text(t.text).font(.ui(14)).lineLimit(1).truncationMode(.middle).padding(.trailing, t.undo == nil ? 14 : 4)
          if let undo = t.undo {
            Button("Undo") { undo() }.buttonStyle(Pill(tint: Theme.background.color)).fontWeight(.semibold)
            Button { app.dismissToast() } label: { Icon.x.view() }.buttonStyle(Pill(tint: Theme.background.color, icon: true)).accessibilityLabel("Dismiss")
          }
        }
        .foregroundStyle(Theme.background.color).padding(.leading, 18).padding(.trailing, 4).frame(minHeight: 42)
        .background(Theme.ink.color, in: Capsule()).shadow(color: Theme.shadow.opacity(0.35), radius: 14, y: 9)
        .id(t.id).transition(.opacity.combined(with: .offset(y: 18)))
      }
    }
  }
}
struct DropHint: View {
  var body: some View {
    RoundedRectangle(cornerRadius: 24).fill(Theme.background.color.opacity(0.93)).overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.primary.color, style: StrokeStyle(lineWidth: 2, dash: [8, 6])))
      .overlay(Text("Drop to transcribe").font(.ui(34, 600)).tracking(-0.8)).padding(12).transition(.opacity.combined(with: .scale(scale: 1.02))).allowsHitTesting(false)
  }
}
