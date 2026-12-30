import SwiftUI
import EarshotCore

struct RootView: View {
  @EnvironmentObject var app: AppModel
  @ObservedObject var page: Page
  @Environment(\.accessibilityReduceMotion) private var still
  @State private var dropping = false

  var body: some View {
    GeometryReader { box in
      let blank = page.session == nil
      ZStack {
        VStack(spacing: 0) {
          Header(wide: box.size.width >= 900)
          Notices()
          if blank { Opening(size: box.size).frame(maxHeight: .infinity) } else { SessionView(page: page, wide: box.size.width >= 700, still: still) }
          Dock(call: page.session?.kind == .call)
            .background(alignment: .top) {
              if !blank { LinearGradient(colors: [Theme.background.color.opacity(0), Theme.background.color], startPoint: .top, endPoint: .bottom).frame(height: 40).offset(y: -40).allowsHitTesting(false) }
            }
            .background(Theme.background.color)
          if blank { Color.clear.frame(height: box.size.height * 0.11) }  // the dock sinks to the edge when text arrives
        }
        .disabled(app.panel != nil).accessibilityHidden(app.panel != nil)
        Toasts().padding(.bottom, blank ? 20 : 178).frame(maxHeight: .infinity, alignment: .bottom)
        if dropping { DropHint() }
        Panels(size: box.size)
      }
    }
    .background(Theme.background.color)
    .foregroundStyle(Theme.ink.color).font(.ui(14)).tint(Theme.string.color)
    .ignoresSafeArea()
    .frame(minWidth: 480, minHeight: 560)
    .onAppear { app.string.still = still; app.bar.still = still }.onChange(of: still) { app.string.still = still; app.bar.still = still }
    .background(WindowWatch { app.string.visible = $0; page.guess.visible = $0; if $0 { app.looked() } })
    .onDrop(of: [.fileURL], isTargeted: $dropping.animation(.easeOut(duration: 0.15))) { items in
      guard let item = items.first else { return false }
      _ = item.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in app.transcribe(url) } } }
      return true
    }
    .alert("Delete “\(app.deleting?.name ?? "")”?", isPresented: Binding(get: { app.deleting != nil }, set: { if !$0 { app.deleting = nil } }), presenting: app.deleting) { s in
      Button("Delete", role: .destructive) { app.delete(s) }
      Button("Cancel", role: .cancel) {}
    } message: { s in
      Text(s.kind == .file ? "The text moves to the Trash. The audio or video file stays where it is." : "The text and its recording move to the Trash.")
    }
    .fileImporter(isPresented: $app.importing, allowedContentTypes: AppModel.fileTypes) { if case .success(let url) = $0 { app.transcribe(url) } }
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
      change(w.occlusionState.contains(.visible) || Launch.shots != nil)
      token = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.change(w.occlusionState.contains(.visible) || Launch.shots != nil) }
      }
    }
  }
  func makeNSView(context: Context) -> V { let v = V(); v.change = change; return v }
  func updateNSView(_ v: V, context: Context) {}
}

/// The string through the key, as on the app icon.
struct Mark: View {
  var body: some View {
    Canvas { g, s in
      let k = s.width / 40
      var p = Path()
      for (x, d) in [(1.0, 1.0), (39.0, -1.0)] {
        p.move(to: CGPoint(x: x, y: 12))
        for (a, b) in [(2.5, -5.0), (5, 10), (4, -5)] { let c = p.currentPoint!
          p.addCurve(to: CGPoint(x: c.x + d * a * (a == 4 ? 1 : a == 5 ? 1 : 2), y: c.y + d * b), control1: CGPoint(x: c.x + d * 2.5, y: c.y), control2: CGPoint(x: c.x + d * a * (a == 2.5 ? 1 : 0.5), y: c.y + d * b)) }
      }
      g.stroke(p.applying(CGAffineTransform(scaleX: k, y: k)), with: .color(Theme.string.color), style: StrokeStyle(lineWidth: 1.8 * k, lineCap: .round))
      g.fill(Path(ellipseIn: CGRect(x: 13.5 * k, y: 5.5 * k, width: 13 * k, height: 13 * k)), with: .color(Theme.primary.color))
    }
    .aspectRatio(40 / 24, contentMode: .fit).accessibilityHidden(true)
  }
}

struct Header: View {
  @EnvironmentObject var app: AppModel
  let wide: Bool
  private var status: String {
    if app.muted || app.mode == .idle && app.callApp != nil && app.startMuted { return "Your microphone is off" }
    if app.behind >= 5 { return "Writing \(clock(app.behind)) behind" }
    return switch app.mode {
    case .starting: "Starting"
    case .live: app.page.session?.kind == .call ? !wide ? "Recording a call" : "Recording you and \(app.page.session?.app ?? "the call")" : "Recording your microphone"
    case .stopping: "Finishing the text"
    case .file: "Transcribing"
    case .idle: !app.loaded ? "Starting" : app.ready ? "Ready for offline use" : "Needs a language pack"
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
      .padding(.leading, 88)  // clear of the window buttons
      Spacer(minLength: 8)
      nav("Open file", "waveform.badge.plus") { app.importing = true }.disabled(app.mode != .idle || !app.ready)
      nav("Transcripts", "clock.arrow.circlepath") { app.open(.history) }
      nav("Settings", "gearshape") { app.openSettings() }
    }
    .padding(.trailing, 14).frame(height: 54)
  }
  private func nav(_ title: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
    Button(action: act) { if wide { Label(title, systemImage: icon) } else { Image(systemName: icon).font(.system(size: 15, weight: .medium)) } }
      .buttonStyle(Pill(tint: Theme.muted.color, icon: !wide)).help(title).accessibilityLabel(title)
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
  @State private var copied = false
  var body: some View {
    if let s = page.session {
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          VStack(alignment: .leading, spacing: 1) {
            TranscriptTitle(session: s, editing: Binding(get: { app.renaming == s.id }, set: { app.renaming = $0 ? s.id : nil }))
              .id(s.id)
            HStack(spacing: 10) {
              if let l = s.lang { Text(langName(l)).fontWeight(.medium) }
              Text(when(s.at)); if !page.live, s.duration > 0 { Text(clock(s.duration)) }
            }
            .font(.ui(13, tabular: true)).foregroundStyle(Theme.muted.color).lineLimit(1)
          }
          Spacer(minLength: 8)
          if !page.live, app.renaming != s.id {
            Button { app.newRecording() } label: { Label("New", systemImage: "plus") }
              .buttonStyle(Pill(kind: .soft)).help("New recording").accessibilityLabel("New recording").disabled(app.dictation.busy)
          }
          if app.renaming != s.id { tools(s) }
        }
        .frame(maxWidth: 696).padding(.horizontal, 28).frame(height: 52).padding(.top, 6)
        if let gap = s.missing, !page.live {
          HStack(spacing: 12) {
            Text("The text is incomplete: \(clock(max(1, gap))) of sound was not written yet. The recording is safe.").font(.ui(14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button("Finish the text") { app.finishText() }.buttonStyle(Pill(kind: .filled)).fixedSize()
          }
          .padding(.leading, 16).padding([.trailing, .vertical], 8).background(Theme.secondary.color, in: RoundedRectangle(cornerRadius: 18)).frame(maxWidth: 712).padding(.horizontal, 18).padding(.vertical, 4)
        }
        ZStack(alignment: .top) {
          TranscriptText(page: page, guess: page.guess, player: app.player, still: still, toast: app.toast != nil)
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
  @ViewBuilder private func tools(_ s: Session) -> some View {
    let quiet = Pill(tint: Theme.muted.color, icon: !wide)
    Group {
      if !page.live, s.files != nil { PlayButton(player: app.player, wide: wide) }
      if !page.live, !s.isEmpty {
        Button { app.copy(s); copied = true; Task { try? await Task.sleep(for: .seconds(1.6)); copied = false } } label: {
          tool(copied ? "Copied" : "Copy", copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
        }
        ShareLink(item: s.text) { tool("Share", "square.and.arrow.up") }
        Button { app.export(s) } label: { tool("Save text", "arrow.down.to.line") }
      }
      Menu {
        Button("Rename…") { app.renaming = s.id }
        if !page.live {
          if s.files != nil { Button("Show Audio in Finder") { app.reveal(s) } }
          Button("Delete…", role: .destructive) { app.deleting = s }
        }
      } label: { Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium)) }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pill(tint: Theme.muted.color, icon: true)).fixedSize().accessibilityLabel("More")
    }
    .buttonStyle(quiet)
  }
  @ViewBuilder private func tool(_ t: String, _ i: String) -> some View { if wide { Label(t, systemImage: i) } else { Image(systemName: i).font(.system(size: 14, weight: .medium)).accessibilityLabel(t) } }
}
struct PlayButton: View {
  @ObservedObject var player: Player
  let wide: Bool
  var body: some View {
    let on = player.playing != nil
    Button { player.toggle() } label: {
      if wide { Label(on ? "Pause" : "Play", systemImage: on ? "pause" : "play").contentTransition(.symbolEffect(.replace)) }
      else { Image(systemName: on ? "pause" : "play").font(.system(size: 14, weight: .medium)).accessibilityLabel(on ? "Pause" : "Play") }
    }
  }
}

// ---- the dock ----
struct Dock: View {
  @EnvironmentObject var app: AppModel
  let call: Bool
  var body: some View {
    let offer = app.offer, load = offer.flatMap { app.installs[$0.file] }, loading = load?.task != nil
    VStack(spacing: 0) {
      ZStack {
        SoundString(motion: app.string, rings: offer == nil)
        if call, app.mode == .live {
          HStack { Text("Others").foregroundStyle(Theme.string.color); Spacer(); Text(app.muted ? "Your microphone is off" : "Me").foregroundStyle(Theme.danger.color) }
            .font(.ui(13, 600)).padding(.horizontal, 22).offset(y: -46).transition(.opacity).accessibilityHidden(true)
        }
        Key(offer: offer, loading: loading, failed: load?.error != nil)
        if app.canMute { MicButton(off: app.muted).offset(x: 86) }
      }
      .frame(height: 128)
      Group {
        if let offer { DownloadInfo(pack: offer, load: load).transition(.opacity) } else { Controls().transition(.opacity) }
      }
      .frame(height: offer == nil ? 44 : 84, alignment: .top)
    }
    .padding(.bottom, 12)
  }
}

/// One shape for the whole life of the app: the Download capsule becomes the record key when the language is ready.
struct Key: View {
  @EnvironmentObject var app: AppModel
  let offer: Pack?, loading: Bool, failed: Bool
  @State private var pressed: String?
  @Environment(\.accessibilityReduceMotion) private var still

  private var action: String { "\(app.mode) \(app.run) \(offer?.file ?? "") \(loading)" }
  private var name: String {
    if let offer { return loading ? "Cancel" : failed ? "Try again" : "Download \(megabytes(offer.bytes))" }
    return switch app.mode { case .idle: app.page.session == nil ? "Record" : "New recording"; case .starting: "Cancel recording"; case .live: "Stop recording"; case .stopping: "Finishing"; case .file: "Cancel transcription" }
  }
  private var busy: Bool { app.mode == .stopping }

  var body: some View {
    let pill = offer != nil, quiet = busy || app.done || app.mode == .starting
    let fill = pill && loading ? Theme.secondary : quiet ? Theme.string : Theme.primary
    Button {
      // A press belongs to the action it started on: if a file ends while Cancel is held, letting go must not record.
      if let p = pressed, p != action { return }
      // the second click of a double click on Record is not a Cancel
      if app.mode == .starting, let e = NSApp.currentEvent, e.type == .leftMouseUp, e.clickCount > 1 { return }
      if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.isARepeat == true { return }
      if let offer { loading ? app.cancelInstall(offer.file) : app.install(offer.file) } else { app.press() }
    } label: {
      ZStack {
        if pill { Swap(text: name).font(.ui(17, 600)).foregroundStyle(loading ? Theme.ink.color : Theme.onPrimary.color).transition(.opacity) }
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
/// Circle to record, square to stop or cancel, a drop while finishing, a check when done.
struct Lamp: View {
  let mode: AppModel.Mode, done: Bool
  var body: some View {
    let busy = mode == .stopping, check = done && mode == .idle
    let size: CGFloat = check ? 0 : busy ? 12 : mode == .idle ? 30 : 26
    ZStack {
      RoundedRectangle(cornerRadius: busy || mode == .idle ? size / 2 : 7, style: .circular).fill(busy ? Theme.background.color : Theme.onPrimary.color).frame(width: size, height: size)
      Check().trim(from: 0, to: check ? 1 : 0).stroke(Theme.background.color, style: StrokeStyle(lineWidth: 3.8, lineCap: .round, lineJoin: .round))
        .frame(width: 36, height: 36).opacity(check ? 1 : 0).animation(check ? .easeOut(duration: 0.35).delay(0.12) : .easeOut(duration: 0.12), value: check)
    }
    .animation(Theme.key, value: size)
  }
  struct Check: SwiftUI.Shape {
    func path(in r: CGRect) -> Path { let k = r.width / 32; return Path { p in p.move(to: CGPoint(x: 7 * k, y: 17 * k)); p.addLine(to: CGPoint(x: 13 * k, y: 23 * k)); p.addLine(to: CGPoint(x: 25 * k, y: 10 * k)) } }
  }
}

struct MicButton: View {
  @EnvironmentObject var app: AppModel
  let off: Bool
  var body: some View {
    Button { app.toggleMic() } label: {
      Image(systemName: off ? "mic.slash.fill" : "mic.fill").font(.system(size: 19, weight: .medium))
        .frame(width: 44, height: 44)
    }
    .buttonStyle(Pill(kind: off ? .filled : .soft, icon: true))
    .accessibilityLabel(app.micCommand).help("Only stops Earshot. Your call still hears you.")
  }
}

struct Controls: View {
  @EnvironmentObject var app: AppModel
  var body: some View {
    let idle = app.mode == .idle
    HStack(spacing: 0) {
      HStack(spacing: 0) {
        SourceMenu()
        if idle && app.callApp != nil { MicButton(off: app.startMuted) }
      }.frame(maxWidth: .infinity, alignment: .leading).opacity(idle ? 1 : 0).disabled(!idle)
      HStack(spacing: 8) {
        switch app.mode {
        case .starting: Swap(text: "Cancel")
        case .stopping: Shiny(text: "Finishing")
        case .live: Swap(text: "Stop"); Elapsed(from: app.startedAt)
        case .file: Swap(text: "Cancel"); Text("\(Int(app.progress * 100))%").fontWeight(.regular).foregroundStyle(Theme.muted.color).contentTransition(.numericText(value: app.progress)).animation(Theme.key, value: app.progress)
        case .idle: Swap(text: app.page.session == nil ? "Record" : "New recording")
        }
      }
      .font(.ui(17, 600, tabular: true)).fixedSize().accessibilityHidden(true)
      LanguageMenu().frame(maxWidth: .infinity, alignment: .trailing).opacity(idle ? 1 : 0).disabled(!idle)
    }
    .animation(.easeOut(duration: 0.25), value: idle)
    .frame(maxWidth: 720).padding(.horizontal, 14).frame(height: 44)
  }
}
struct Elapsed: View {
  let from: Date?
  var body: some View {
    TimelineView(.periodic(from: from ?? .now, by: 1)) { t in Text(clock(from.map { t.date.timeIntervalSince($0) } ?? 0)).fontWeight(.regular).foregroundStyle(Theme.muted.color) }
  }
}
struct MenuFace: View {
  let title: String; var symbol: String? = nil; var image: NSImage? = nil
  var body: some View {
    HStack(spacing: 7) {
      if let image { Image(nsImage: image).resizable().frame(width: 18, height: 18) } else if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .medium)) }
      Text(title).lineLimit(1).truncationMode(.tail)
      Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.muted.color)
    }
  }
}
struct SourceMenu: View {
  @EnvironmentObject var app: AppModel
  var body: some View {
    Menu {
      Picker("Source", selection: $app.callApp) {
        Label("Microphone", systemImage: "mic").tag(String?.none)
      }.pickerStyle(.inline).labelsHidden()
      Picker("Call: your microphone and", selection: $app.callApp) {
        ForEach(choices) { a in Label { Text(a.playing ? "\(a.name), playing now" : a.name) } icon: { if let i = AppIcon.image(a.bundleID) { Image(nsImage: i) } else { Image(systemName: "app") } }.tag(String?.some(a.bundleID)) }
        Label("All sound on this Mac", systemImage: "speaker.wave.2").tag(String?.some(""))
      }.pickerStyle(.inline)
    } label: { MenuFace(title: app.appName, symbol: app.callApp == nil ? "mic" : "speaker.wave.2", image: app.callApp.flatMap { $0.isEmpty ? nil : AppIcon.image($0) }) }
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
  var body: some View {
    Menu {
      Picker("Language", selection: $app.lang) { Text("Detect automatically").tag("auto") }.pickerStyle(.inline).labelsHidden()
      ForEach(app.installed) { p in Picker(p.name, selection: $app.lang) { ForEach(p.langs, id: \.self) { Text(langName($0)).tag($0) } }.pickerStyle(.inline) }
      Divider()
      Button("More Languages…") { app.open(.languages) }
    } label: { MenuFace(title: app.lang == "auto" ? "Auto-detect" : langName(app.lang), symbol: "character.bubble") }
      .menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pill())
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
          if load.done == 0 { Shiny(text: "Connecting") } else if load.done >= load.total { Shiny(text: "Checking the download") }
          else {
            HStack(spacing: 4) {
              Text(String(format: "%.1f", Double(load.done) / 1e6)).font(.ui(17, 600, tabular: true)).contentTransition(.numericText(value: Double(load.done))).animation(.easeOut(duration: 0.15), value: load.done)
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
          .id(n.id).transition(.opacity.combined(with: .offset(y: -12)).combined(with: .scale(scale: 0.98)))
      }
    }
    .frame(maxWidth: 712).padding(.horizontal, 18)
  }
  private func row(_ text: String, bad: Bool, _ actions: [(String, @MainActor () -> Void)], close: (() -> Void)?) -> some View {
    let words = Text(text).font(.ui(14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    let buttons = HStack(spacing: 4) { ForEach(Array(actions.enumerated()), id: \.offset) { i, a in Button(a.0, action: a.1).buttonStyle(Pill(kind: i == 0 ? .filled : .ghost)) } }.fixedSize()
    return HStack(alignment: .top, spacing: 8) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) { words.frame(minWidth: 280); buttons }
        VStack(alignment: .leading, spacing: 2) { words; buttons }
      }
      if let close { Button(action: close) { Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)) }.buttonStyle(Pill(icon: true)).accessibilityLabel("Dismiss message") }
    }
    .padding(.leading, 16).padding([.trailing, .vertical], 6)
    .background(bad ? Theme.primary.color.opacity(0.14) : Theme.secondary.color, in: RoundedRectangle(cornerRadius: 18))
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
            Button { app.dismissToast() } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)) }.buttonStyle(Pill(tint: Theme.background.color, icon: true)).accessibilityLabel("Dismiss")
          }
        }
        .foregroundStyle(Theme.background.color).padding(.leading, 18).padding(.trailing, 4).frame(minHeight: 42)
        .background(Theme.ink.color, in: Capsule()).shadow(color: Color(red: 0, green: 0.12, blue: 0.1).opacity(0.35), radius: 14, y: 9)
        .id(t.id).transition(.opacity.combined(with: .offset(y: 18)).combined(with: .scale(scale: 0.94)))
      }
    }
    .padding(.horizontal, 24)
  }
}
struct DropHint: View {
  var body: some View {
    RoundedRectangle(cornerRadius: 24).fill(Theme.background.color.opacity(0.93)).overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.primary.color, style: StrokeStyle(lineWidth: 2, dash: [8, 6])))
      .overlay(Text("Drop to transcribe").font(.ui(34, 600)).tracking(-0.8)).padding(12).transition(.opacity.combined(with: .scale(scale: 1.02))).allowsHitTesting(false)
  }
}
