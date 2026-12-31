import SwiftUI
import EarshotCore

/// Development arguments: --fake [--persian] [--first-run] [--left] [--deny-mic] [--deny-audio] [--speed=n], --shots=<folder>, --measure, --check.
/// Without --fake: --check-live=<file>,<file> transcribes them with the real core. Only in a home folder under /tmp (CFFIXED_USER_HOME).
/// `--mcp`, first, is for AI apps: see MCP.swift.
/// One word each: AppKit takes a separate path for a document to open.
enum Launch {
  static let args = CommandLine.arguments
  static func has(_ a: String) -> Bool { args.contains(a) }
  static func value(_ a: String) -> String? { args.first { $0.hasPrefix(a + "=") }.map { String($0.dropFirst(a.count + 1)) } }
  static let fake = has("--fake"), shots = fake ? value("--shots") : nil

  static let root = URL.applicationSupportDirectory.appending(path: "Earshot")

  @MainActor static func model() -> AppModel {
    guard fake else {
      return AppModel(core: LiveCore(), root: root, prefs: .standard, isFake: false)
    }
    let root = URL.temporaryDirectory.appending(path: "earshot-fake-\(ProcessInfo.processInfo.processIdentifier)"), suite = "local.earshot.fake"
    UserDefaults().removePersistentDomain(forName: suite)
    let core = FakeCore(.init(persian: has("--persian"), installed: !has("--first-run"), speed: value("--speed").flatMap(Double.init) ?? 1,
                              deny: has("--deny-mic") ? .micDenied : has("--deny-audio") ? .systemAudioDenied : nil, left: has("--left")), root: root)
    return AppModel(core: core, root: root, prefs: UserDefaults(suiteName: suite)!, isFake: true)
  }
}

@main enum Main {
  static func main() {
    if Launch.args.dropFirst().first == MCP.argument { MCP.run() }  // before anything makes this process an app
    EarshotApp.main()
  }
}

struct EarshotApp: App {
  @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
  @StateObject private var app = Delegate.model

  var body: some Scene {
    Window("Earshot", id: "main") { RootView(page: app.page).environmentObject(app) }
      .windowStyle(.hiddenTitleBar).defaultSize(width: 960, height: 740).windowResizability(.contentMinSize).defaultLaunchBehavior(.presented)
      .commands { Commands(app: app, page: app.page) }
    MenuBarExtra { BarMenu(bar: app.bar).environmentObject(app) } label: { BarLabel(bar: app.bar) }
  }
}

final class Delegate: NSObject, NSApplicationDelegate {
  @MainActor static let model: AppModel = { Fonts.register(); return Launch.model() }()
  func applicationWillFinishLaunching(_ n: Notification) { if Launch.shots != nil || Launch.has("--measure") || Launch.has("--check") { NSApp.setActivationPolicy(.accessory) } }
  func applicationDidFinishLaunching(_ n: Notification) {
    let app = Self.model
    Task { await app.start(); if Launch.fake { await Director(app: app).run() } else if let files = Launch.value("--check-live") { await Director(app: app).checkLive(files.components(separatedBy: ",")) } }
    NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { app.refreshApps(); app.looked() } }
  }
  /// Closing the window leaves a recording running; the menu bar item shows it.
  func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
  func application(_ a: NSApplication, open urls: [URL]) { if let u = urls.first { Self.model.transcribe(u) } }
  func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
    let app = Self.model
    app.askedToQuit()
    if app.recorded || app.mode == .stopping {
      let q = NSAlert(), paused = app.mode == .paused
      // while starting there is nothing to lose yet: quitting just cancels
      q.messageText = paused ? "A recording is paused" : "Earshot is recording"
      q.informativeText = paused ? "Quitting finishes it. What was said so far is saved." : "Quitting stops the recording. What was said so far is saved."
      q.addButton(withTitle: paused ? "Finish and Quit" : "Stop and Quit"); q.addButton(withTitle: paused ? "Stay Paused" : "Keep Recording")
      if q.runModal() != .alertFirstButtonReturn { return .terminateCancel }
    }
    Task {
      let quit = await app.mayQuit { name in
        let q = NSAlert()
        q.messageText = "“\(name)” is not saved"
        q.informativeText = "There may be no space on this Mac. Free some, then try again. What is not saved is lost when Earshot quits; recorded sound stays on this Mac."
        for b in ["Try Again", "Don’t Quit", "Quit Anyway"] { q.addButton(withTitle: b) }
        return switch q.runModal() { case .alertFirstButtonReturn: .again; case .alertThirdButtonReturn: .leave; default: .stay }
      }
      a.reply(toApplicationShouldTerminate: quit)
    }
    return .terminateLater
  }
}

struct Commands: SwiftUI.Commands {
  @Environment(\.openWindow) private var openWindow
  @ObservedObject var app: AppModel
  @ObservedObject var page: Page
  private var mine: Session? { page.live || app.deleting != nil ? nil : page.session }
  var body: some SwiftUI.Commands {
    CommandGroup(replacing: .newItem) {
      Button("New Recording") { app.newRecording(); openWindow(id: "main"); NSApp.activate() }
        .keyboardShortcut("n").disabled(app.deleting != nil || app.mode != .idle || app.dictation.busy)
      Button("Open Audio or Video…") { app.importing = true }.keyboardShortcut("o").disabled(app.deleting != nil || app.mode != .idle || !app.ready)
      Button("Rename…") { openWindow(id: "main"); app.open(nil); app.renaming = page.session?.id }.disabled(app.deleting != nil || app.panel != nil || page.session == nil)
    }
    CommandGroup(replacing: .saveItem) {
      Button("Save Text…") { if let s = mine { app.export(s) } }.keyboardShortcut("s").disabled(mine?.isEmpty ?? true)
      Button("Show Audio in Finder") { if let s = mine { app.reveal(s) } }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(mine?.files == nil)
      Divider()
      Button("Delete Transcript…") {
        // in a text field this key clears the line; behind a panel nobody sees what it would delete
        if let t = NSApp.keyWindow?.firstResponder as? NSTextView, t.isFieldEditor { return t.deleteToBeginningOfLine(nil) }
        if app.panel == nil, let s = mine { app.deleting = s }
      }.keyboardShortcut(.delete).disabled(mine == nil)
    }
    CommandGroup(after: .pasteboard) { Button("Copy Transcript") { if let s = mine { app.copy(s) } }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(mine?.isEmpty ?? true) }
    CommandGroup(after: .textEditing) {
      Button("Find…") { let i = NSMenuItem(); i.tag = NSTextFinder.Action.showFindInterface.rawValue; NSApp.keyWindow?.contentView?.words?.performTextFinderAction(i) }.keyboardShortcut("f").disabled(app.deleting != nil || app.panel != nil || page.session == nil)
    }
    CommandMenu("Recording") {
      if app.canMute { Button(app.micCommand) { app.toggleMic() }.keyboardShortcut("m", modifiers: [.command, .shift]) }
      Button(app.mode == .live ? "Stop" : app.pausing ? "Pausing" : app.mode == .paused ? "Resume" : app.mode == .starting ? "Cancel" : app.mode == .file ? "Cancel Transcription" : "Record") { if NSApp.currentEvent?.type != .keyDown || NSApp.currentEvent?.isARepeat == false { app.press() } }
        .keyboardShortcut("r").disabled(app.deleting != nil || !app.ready && app.mode == .idle || app.mode == .stopping || app.pausing)
      if app.mode == .live || app.resuming { Button("Pause") { if NSApp.currentEvent?.type != .keyDown || NSApp.currentEvent?.isARepeat == false { app.pause() } }.keyboardShortcut("p", modifiers: [.command, .shift]) }
      if app.mode == .paused { Button("Finish") { app.stopPressed() } }
      if app.recorded { Button("Mark This Moment") { app.mark() } }
      Divider()
      Button("Play or Pause") { app.player.toggle() }.keyboardShortcut("p", modifiers: [.command, .option]).disabled(mine?.files == nil)
      Button("Play from Selection") { NSApp.keyWindow?.contentView?.words?.playSelection() }.keyboardShortcut(.return).disabled(mine?.files == nil)
      Group {
        Button("Next Mark") { NSApp.transcript?.goToMark(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
        Button("Previous Mark") { NSApp.transcript?.goToMark(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
        Button("Remove Mark") { if let t = page.flag { NSApp.transcript?.removeMark(t) } }.disabled(page.flag == nil)
      }.disabled(app.deleting != nil || app.panel != nil || page.session?.marks == nil)
    }
    CommandGroup(before: .toolbar) {
      Button("Transcripts") { app.open(app.panel == .history ? nil : .history) }.keyboardShortcut("l")
      Button("Languages") { app.open(app.panel == .languages ? nil : .languages) }.keyboardShortcut("l", modifiers: [.command, .shift])
      Button("Dictation") { app.open(app.panel == .dictation ? nil : .dictation) }.keyboardShortcut("d", modifiers: [.command, .shift])
      Divider()
    }
    CommandGroup(replacing: .appInfo) {
      Button("About Earshot") { openWindow(id: "main"); app.open(.about) }
      Button("Check for Updates…") {
        openWindow(id: "main"); app.open(.about)
        Task { await app.updates.check(manual: true) }
      }
    }
    CommandGroup(replacing: .appSettings) { Button("Settings…") { openWindow(id: "main"); app.openSettings() }.keyboardShortcut(",") }
    CommandGroup(replacing: .help) {}
  }
}
extension NSView {
  var words: WordView? { (self as? WordView) ?? subviews.lazy.compactMap(\.words).first }
}
extension NSApplication { var transcript: WordView? { windows.lazy.compactMap { $0.contentView?.words }.first } }

struct BarLabel: View {
  @ObservedObject var bar: Bar  // not a TimelineView: in a status item that never stops laying itself out
  var body: some View {
    if bar.image.isTemplate, bar.unread { Image(systemName: "exclamationmark.triangle.fill").accessibilityLabel("Earshot needs attention") }
    else { Image(nsImage: bar.image).renderingMode(bar.image.isTemplate ? .template : .original).accessibilityLabel(bar.face.rawValue + (bar.muted ? ", your microphone is off" : "")) }
  }
}
struct BarMenu: View {
  @EnvironmentObject var app: AppModel
  @Environment(\.openWindow) private var openWindow
  private func window() { openWindow(id: "main"); NSApp.activate() }
  @ObservedObject var bar: Bar
  var body: some View {
    if let n = app.notice { Button(n.text.count > 90 ? n.text.prefix(88) + "…" : n.text) { window() }
      ForEach(Array(n.actions.enumerated()), id: \.offset) { _, action in Button(action.0, action: action.1) }
      if n.call == nil { Button("Dismiss Message") { app.closeNotice() } }
      Divider()
    }
    if bar.dictating { Text("Dictating"); Button("Finish Dictation") { app.dictation.finish() }; Button("Cancel Dictation") { app.dictation.cancel() }; Divider() }
    if app.canMute {
      if app.muted { Text("Your microphone is off") }
      Button(app.micCommand) { app.toggleMic() }
    }
    switch app.mode {
    case .live: Text((app.page.session?.kind == .call ? "Recording a call" : "Recording") + (app.startedAt.map { ", " + clock(Date().timeIntervalSince($0)) } ?? "")); Button("Mark This Moment") { app.mark() }; Button("Pause") { app.pause() }; Button("Stop") { app.press() }
    case .paused: Text((app.resuming ? "Resuming" : "Paused") + (app.pausedAt.map { ", " + clock($0) } ?? "")); if app.resuming { Button("Pause") { app.pause() } } else { Button(app.pausing ? "Pausing" : "Resume") { app.resume() }.disabled(app.pausing) }; Button("Mark This Moment") { app.mark() }; Button("Finish") { app.stopPressed() }
    case .starting: Text("Starting"); Button("Cancel") { app.press() }
    case .stopping: Text("Finishing the text")
    case .file: Text("Transcribing a file, \(Int(app.progress * 100))%")
    case .idle:
      Text(app.ready ? "Ready" : "Needs a language pack")
      if app.ready { Button(app.callApp == nil ? "Record Microphone" : "Record Call: \(app.appName)") {
        if !(app.callApp != nil && app.startMuted), !app.prefs.bool(forKey: app.callApp == nil ? "primedMic" : "primedCall") { window() }  // the explanation is shown there
        app.press()
      } }
      if app.ready { ForEach(app.calls.filter { $0.bundleID != app.notice?.call?.bundleID }) { a in Button("Record \(a.name) Call") { app.recordCall(a) } } }
    }
    Divider()
    Button("Show Window") { window() }
    Button("Quit Earshot") { NSApp.terminate(nil) }
  }
}

/// Walks the fake app through its states and saves pictures of its own window, or measures what the interface costs.
@MainActor struct Director {
  let app: AppModel
  var window: NSWindow? { NSApp.windows.first { $0.contentView?.subviews.isEmpty == false && $0.styleMask.contains(.titled) } }
  private func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

  func run() async {
    if Launch.has("--measure") { return await measure() }
    if Launch.has("--check") { return await check() }
    await wait(0.5)
    guard let out = Launch.shots, let w = window else { print("windows:", NSApp.windows.map { "\(type(of: $0)) \($0.identifier?.rawValue ?? "-") \($0.styleMask.rawValue) visible \($0.isVisible)" }); exit(3) }
    let size = (Launch.value("--size") ?? "960x740").split(separator: "x").compactMap { Double($0) }, dark = Launch.has("--dark"), fa = Launch.has("--persian")
    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.setContentSize(NSSize(width: size[0], height: size[1])); w.orderFrontRegardless()
    app.string.visible = true
    var n = 0
    func shot(_ name: String) {
      n += 1
      guard let v = w.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
      v.cacheDisplay(in: v.bounds, to: rep)
      try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appending(path: String(format: "%.0f-%@-%@%02d-%@.png", size[0], dark ? "dark" : "light", fa ? "fa-" : "", n, name)))
    }
    await wait(0.9)
    if Launch.has("--first-run") {
      shot("first-run"); app.install("fa.tzf"); await wait(1.6); shot("download"); while app.mode == .idle, !app.ready { await wait(0.02) }
      await wait(0.12); shot("ready-morph"); await wait(1.2); shot("idle")
    } else {
      shot("idle"); await app.record(); await wait(0.6); shot("primer"); app.open(nil); await wait(0.4)
      app.prefs.set(true, forKey: "primedMic"); app.prefs.set(true, forKey: "primedCall")
      app.lang = fa ? "fa" : "auto"
      await app.record(); await wait(5.2); shot("dictation"); await app.stop(); await wait(0.45); shot("done"); await wait(1.2)
      app.callApp = "com.microsoft.teams2"; app.show(nil); await wait(0.9); shot("call-idle")
      await app.record(); await wait(Launch.value("--talk").flatMap(Double.init) ?? 9); shot("call"); await app.stop(); await wait(1.8)
      app.player.play(from: 2); await wait(0.9); shot("transcript"); app.player.pause()
      app.open(.history); await wait(0.7); shot("history"); app.open(.languages); await wait(0.7); shot("languages"); app.open(.about); await wait(0.7); shot("about"); app.open(nil); await wait(0.5)
      app.dictation.turn(true); app.open(.dictation); await wait(0.8); shot("dictation-settings"); app.open(nil); await wait(0.4)
      func float(_ name: String) {
        guard let v = app.dictation.picture, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appending(path: "float-\(dark ? "dark" : "light")\(fa ? "-fa" : "")-\(name).png"))
      }
      app.dictation.insert = { _, _, _ in .copied("Another app came to the front.") }
      app.dictation.press(); await wait(0.9); float("1-listening"); await wait(3.4); float("2-words"); app.dictation.release(); await wait(0.4); float("3-finishing"); await wait(1.2); float("4-copied"); await wait(4.5)
      app.dictation.toggle(); await wait(1.1); float("5-free"); await wait(11); float("6-free-long"); app.dictation.interrupt("The Mac was locked or asleep."); await wait(1.6); float("7-free-locked"); app.dictation.close(); app.dictation.turn(false)
      app.transcribe(URL(fileURLWithPath: "/tmp/interview.m4a")); await wait(1.3); shot("file"); app.press(); await wait(0.5)
      app.transcribe(URL(fileURLWithPath: "/tmp/notes.txt")); await wait(0.6); shot("error")
      if let s = app.sessions.first { app.delete(s); await wait(0.6); shot("undo") }
    }
    await quit()
  }
  private func quit() async { await app.wrapUp(); exit(0) }

  private func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
  /// Dictation, checked with the fake core, a private pasteboard and a text view of our own. Presses no keys.
  private func check() async {
    setbuf(stdout, nil)
    var bad = 0
    func expect(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { bad += 1 } }
    app.prefs.set(true, forKey: "offerHint")  // its own check asks for it
    await checkUpdates(expect)
    await checkRecording(expect)
    await checkStops(expect)
    await checkPause(expect)
    await checkMCP(expect)
    await checkMarks(expect)
    await checkCalls(expect)
    final class Field: Spot, @unchecked Sendable {
      private let lock = NSLock()
      private var contents: String, available = true
      var text: String { lock.withLock { contents } }
      var readable: Bool { get { lock.withLock { available } } set { lock.withLock { available = newValue } } }
      var from: Int, to: Int, delay = 0
      private var stale: Around?, reads = 0
      let timedOut = false
      var readsMade = 0, onRead: (() -> Void)?, beforeWrite: (() -> Void)?
      var takes = true, limit = Int.max, deleted = 0
      init(_ text: String = "", _ start: Int? = nil, _ end: Int? = nil) {
        contents = text; from = start ?? text.utf16.count; to = end ?? from
      }
      func around(_ count: Int) -> Around? {
        readsMade += 1; onRead?()
        guard readable else { return nil }
        if reads > 0 { reads -= 1; return stale }
        let s = text as NSString, n = min(count, from)
        return Around(cursor: from, before: s.substring(with: NSRange(location: from - n, length: n)), selected: s.substring(with: NSRange(location: from, length: to - from)), after: s.substring(from: to).first)
      }
      func same(_ other: Spot) -> Bool { other === self }
      func write(_ delete: Int, _ value: String, seen: Around) -> Bool {
        beforeWrite?()
        guard around(seen.before.utf16.count)?.matches(seen) == true else { return false }
        return write(delete, value)
      }
      @discardableResult func write(_ delete: Int, _ value: String) -> Bool {
        guard takes else { return true }
        if delay > 0 { stale = around(32); reads = delay }
        deleted += delete
        let next = (text as NSString).replacingCharacters(in: NSRange(location: from - delete, length: to - from + delete), with: value)
        if next.utf16.count <= limit { lock.withLock { contents = next }; from += value.utf16.count - delete; to = from }
        return true
      }
    }
    func w(_ s: String) -> [Word] {
      var t = 0.0
      return s.split(separator: " ").map { let from = t; t += Double($0.utf16.count) / 10; return Word(text: String($0), start: from, end: t) }
    }
    expect(Insertion.oneLine(Dictation.finalWords(w("first"), guess: w("last"), incomplete: true)) == "first last " &&
           Dictation.finalWords([], guess: w("last"), incomplete: true) == w("last") &&
           Dictation.finalWords([], guess: w("last"), incomplete: false).isEmpty, "only incomplete recognition keeps the final guess")
    var time = 0.0
    func live(_ f: Field) -> LiveText { LiveText(f) { time } }
    var f = Field("Hi !", 3), l = live(f)
    l.show(w("meat me")); expect(f.text == "Hi meat me!", "live words before punctuation")
    l.show(w("meat me by")); expect(f.deleted == 0, "extending words deletes nothing")
    l.show(w("Meet me")); l.show([]); expect(f.text == "Hi Meet me!" && l.show(w("Meet me"), last: true) && l.settled(), "corrections survive an empty guess")
    l.undo(); expect(f.text == "Hi !", "undo leaves surrounding text alone")
    f = Field("one two three", 4, 7); l = live(f); l.show(w("2")); expect(f.text == "one 2 three", "replaces a selection")
    l.undo(); expect(f.text == "one two three", "undo restores it")
    f = Field("keep this", 0, 4); l = live(f); l.show(w("one")); f.readable = false
    expect(l.undo() == "keep" && f.text == "one this", "a selection that cannot be put back is handed over instead")
    f = Field("keep this", 0, 4); l = live(f); l.show(w("one")); f.write(0, "x"); time += 2; l.show(w("one two")); time += 2; l.show(w("one two"))
    expect(l.undo() == "keep", "also when typing has moved the words on")
    f = Field("keep this", 0, 4); l = live(f); l.show(w("one")); expect(l.undo() == nil && f.text == "keep this", "and nothing is handed over when it is back")
    f = Field("keep this", 0, 4); l = live(f); l.show(w("one")); f.takes = false
    expect(l.undo() == "keep" && f.text == "one this", "an editor that accepts the undo and changes nothing does not count as put back")
    f = Field(); l = live(f); l.show(w("a😀")); l.show(w("a😁")); expect(f.text == "a😁" && f.deleted == 2, "keeps surrogate pairs together")
    l.show(w("👩‍💻")); f.deleted = 0; l.show(w("👩‍🔬")); expect(f.deleted == 5, "keeps joined emoji together")
    l.show(w("كَ")); f.deleted = 0; l.show(w("كُ")); expect(f.text == "كُ" && f.deleted == 2, "keeps accents with letters")
    f = Field(); l = live(f); l.show(w("one two")); f.write(0, "x"); l.show(w("ONE TWO three"))
    expect(f.text == "one twox", "typing pauses corrections")
    time += 1; f.write(0, "y"); l.show(w("one two three")); time += 1; l.show(w("one two three")); l.undo()
    expect(f.text == "one twoxy", "typing restarts the pause and prevents undo")
    time += 0.6; l.show(w("one two three")); expect(f.text == "one twoxy three", "resumes after the pause")
    l.show(w("one two tree house")); f.from = 0; time += 5; l.show(w("one two tree house now"))
    expect(!l.show(w("one two tree house now"), last: true) && f.text == "one twoxy tree house", "leaves a new selection alone")
    f = Field(); l = live(f); l.show(w("one two")); l.show(w("one two")); f.write(0, "x")
    expect(l.show(w("one two"), last: true) && l.settled() && f.text == "one twox", "finishes while typing")
    f = Field("a"); f.takes = false; l = live(f); l.show(w("one")); l.show(w("one two")); expect(l.active, "allows a late write")
    time += 2; l.show(w("one two")); l.show(w("one two"), last: true); expect(!l.settled(), "detects ignored writes")
    f = Field("a"); f.readable = false; l = live(f); expect(!l.show(w("one"), last: true) && !l.readable && f.text == "a", "leaves unreadable fields alone")
    f = Field(); f.limit = 5; l = live(f); l.show(w("one")); l.show(w("one two three")); l.show(w("one two three"), last: true)
    expect(!l.settled(), "detects a length limit")
    f = Field("go "); l = live(f); l.show(w("go")); f.from = 2; f.to = 2; l.undo(); l.show(w("no"))
    time += 5; l.show(w("no")); l.show(w("no"), last: true); expect(f.text == "go go", "an identical word elsewhere is never ours")
    f = Field("keep this"); l = live(f); f.from = 0; f.to = 4
    expect(!l.show(w("one")) && !l.show(w("one"), last: true) && f.text == "keep this", "a later selection is protected before the first write")
    f.from = 9; f.to = 9; l.show(w("one")); expect(f.text == "keep thisone", "can write again after deselection")
    f = Field(); l = live(f); l.show(w("ice cream")); l.show(w("ice cream")); f.write(0, "X"); l.show(w("icecream now"), last: true)
    expect(f.text == "ice creamX now ", "resumes by time after two words become one")
    f = Field(); l = live(f); l.show(w("icecream")); f.write(0, "X"); l.show(w("ice cream now"), last: true)
    expect(f.text == "icecreamX now ", "resumes by time after one word becomes two")
    f = Field("a"); l = live(f); expect(l.here(), "recognizes the initial position"); f.write(0, "b"); expect(!l.here(), "notices typing before the first word")
    l.show(w("one")); expect(l.here(), "recognizes its last write"); let reads = f.readsMade
    l.show(w("one")); expect(f.readsMade == reads, "unchanged verified words do not read the field")
    f.write(0, "c"); expect(!l.here(), "notices typing after a write")
    f = Field(); l = live(f); let tail = String(repeating: "x", count: 60); l.show(w("a" + tail))
    f.from = 0; f.to = 1; f.write(0, "b"); f.from = 61; f.to = 61
    expect(!l.settled(), "checks the entire change even when its tail matches")
    f = Field("a"); l = live(f); f.beforeWrite = { [weak f] in f?.from = 0; f?.to = 1; f?.write(0, "b") }
    expect(!l.show(w("one")) && f.text == "b", "checks text again even if the cursor stayed put")
    f = Field("a"); l = live(f); f.beforeWrite = { [weak f] in f?.from = 0 }
    expect(!l.show(w("one")) && f.text == "a", "checks selection again before writing")
    f = Field(); l = live(f); f.onRead = { time += 0.6 }; l.show(w("one")); let slowReads = f.readsMade
    l.show(w("two"), last: true); l.undo(); expect(f.readsMade == slowReads && f.text.isEmpty, "Stop and Cancel skip a slow field")
    f = Field(); l = live(f); let all = (0..<2000).map { "word\($0)" }
    for n in stride(from: 1, through: 2000, by: 40) { l.show(w(all.prefix(n).joined(separator: " "))) }
    let long = all.joined(separator: " "); l.show(w(long), last: true); expect(f.text == long + " ", "2000 words and a final space")

    let delayed = Field("one"), writer = LiveWriter()
    delayed.readable = false
    _ = await writer.show(w("one"), in: 1, find: { _ in delayed })
    delayed.readable = true; delayed.delay = 2
    _ = await writer.show(w("one"), in: 1, find: { _ in delayed })
    let final = await writer.show(w("two"), in: 1, find: { _ in nil }, last: true)
    if case .placed = await writer.settle(final) { expect(delayed.text == "onetwo ", "retries unreadable fields and waits for delayed corrections") }
    else { expect(false, "delayed corrections settle") }
    let b = NSPasteboard.withUniqueName(), rich = NSPasteboard.PasteboardType.rtf, own = NSPasteboard.PasteboardType("local.earshot.odd")
    func fill() { b.clearContents(); let i = NSPasteboardItem(), j = NSPasteboardItem(); i.setString("before", forType: .string); i.setData(Data("{\\rtf1 before}".utf8), forType: rich); j.setData(Data([1, 2, 3]), forType: own); b.writeObjects([i, j]); for x in b.pasteboardItems ?? [] { for t in x.types { _ = x.data(forType: t) } } }
    fill()
    // Give the background reader time to run on a busy machine. The timeout check below
    // exercises the short deadline separately.
    func snapshot() async -> Clipboard.Kept {
      guard let saved = await Clipboard.save(b, within: 3) else { print("FAIL the private pasteboard cannot be saved"); exit(1) }
      return saved
    }
    let kept = await snapshot()
    let mark = Clipboard.lend("سلام Android ", to: b)
    expect(Clipboard.quiet.prefix(2).allSatisfy { b.types!.contains($0) }, "lent text is marked transient and concealed")
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100)); view.string = "ab"; view.setSelectedRange(NSRange(location: 1, length: 0))
    expect(!mark.read && view.readSelection(from: b) && mark.read, "a text view reads it, and we notice")
    expect(view.string == "aسلام Android b", "it lands once, at the cursor")
    var t0 = Date(), gave = await Clipboard.settle(mark, kept, on: b)
    expect(gave && Date().timeIntervalSince(t0) >= 1, "11: whoever reads first, the clipboard stays lent for a second")
    let again = await snapshot(); expect(again.items == kept.items && b.pasteboardItems?.count == 2 && b.pasteboardItems?[1].data(forType: own) == Data([1, 2, 3]) && b.pasteboardItems?[0].data(forType: rich) != nil, "every item and type comes back")
    fill(); var old = await snapshot(), unread = Clipboard.lend("nobody wants me ", to: b); gave = await Clipboard.settle(unread, old, on: b, most: 0.5)
    expect(!gave && b.string(forType: .string) == "nobody wants me", "3: text nobody took stays on the clipboard, never the old content")
    fill(); old = await snapshot(); unread = Clipboard.lend("spoken ", to: b); b.clearContents(); b.setString("copied meanwhile", forType: .string); gave = await Clipboard.settle(unread, old, on: b, most: 0.3)
    expect(!gave && b.string(forType: .string) == "spoken", "3: not even another copy makes it vanish")
    fill(); old = await snapshot(); let taken = Clipboard.lend("x", to: b); _ = b.string(forType: .string); b.clearContents(); b.setString("copied meanwhile", forType: .string); gave = await Clipboard.settle(taken, old, on: b, least: 0.1)
    expect(gave && b.string(forType: .string) == "copied meanwhile", "something copied after the paste is left alone")
    b.clearContents(); let none = await snapshot(), last = Clipboard.lend("x", to: b); expect(Clipboard.restore(none, to: b, ifStill: last.count) && b.string(forType: .string) == nil, "an empty clipboard ends empty")
    final class Slow: NSObject, NSPasteboardItemDataProvider { let wait: Double; init(_ w: Double) { wait = w }; func pasteboard(_ p: NSPasteboard?, item: NSPasteboardItem, provideDataForType t: NSPasteboard.PasteboardType) { if wait > 0 { Thread.sleep(forTimeInterval: wait); item.setString("late", forType: t) } } }
    let never = Slow(0), hole = NSPasteboardItem(); hole.setDataProvider(never, forTypes: [own]); b.clearContents(); b.writeObjects([hole])
    let whole = await Clipboard.save(b); expect(whole == nil, "10: a part that cannot be read means the clipboard is not borrowed")
    b.clearContents(); b.setData(Data(count: 3_000_000), forType: own); let big = await Clipboard.save(b, bytes: 1_000_000); expect(big == nil, "10: nor is a very large one")
    fill(); t0 = Date(); let late = await Clipboard.save(b, within: 0); expect(late == nil && Date().timeIntervalSince(t0) < 0.1, "10: nor one that takes too long")
    b.releaseGlobally()

    expect(Insertion.oneLine([Word(text: "One", start: 0, end: 1), Word(text: "\n\n", start: 1, end: 1, join: true), Word(text: "two\r\nthree\u{2028}four", start: 1, end: 2)]) == "One two three four ", "no line break survives")
    let v = Keyboard.commandV(down: true).flatMap { NSEvent(cgEvent: $0) }
    expect(Keyboard.character(Keyboard.v) == "v" && v?.characters == "v" && v?.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, "Command-V is Command and v, nothing else, with a Persian layout too")
    expect(Shortcut.standard.label == "⌃⌥Space" && Shortcut(Shortcut.standard.stored) == .standard, "default shortcut")
    let keys = HotKeys(), rare = Shortcut(key: 105, mods: UInt32(6400)), other = HotKeys()  // Control-Option-F13
    expect(keys.register(rare, .hold), "a free shortcut registers"); expect(!other.register(rare, .free), "a taken one is reported"); keys.unregister()

    // a call whose sound never starts must still be stoppable
    app.prefs.set(true, forKey: "primedMic"); app.prefs.set(true, forKey: "primedCall"); app.callApp = "com.microsoft.teams2"
    let made = { (try? FileManager.default.contentsOfDirectory(atPath: app.root.appending(path: "Recordings").path).count) ?? 0 }
    FakeCore.mute = true
    await app.record(); expect(app.mode == .starting && FakeCore.running == 1, "a silent start stays in Starting")
    app.press(); await wait(0.9); expect(app.mode == .idle && FakeCore.running == 0 && app.page.session == nil && made() == 0, "Cancel stops the microphone and keeps nothing")
    app.press(); await wait(0.1); app.press(); await wait(0.1); expect(app.mode == .idle, "Cancel works before the core has answered"); await wait(1.2)
    expect(app.mode == .idle && FakeCore.running == 0 && made() == 0, "and the late recording is ended")
    await app.record(); await app.wrapUp(); expect(FakeCore.running == 0, "quitting while starting stops it"); FakeCore.mute = false
    await app.record(); await wait(0.5); expect(app.inUse(app.installed[0]), "a language in use is known"); await app.stop(); expect(!app.inUse(app.installed[0]), "and free afterwards")
    // stop() came back before the text was complete
    FakeCore.lag = true; await app.record(); await wait(3); await app.stop(); FakeCore.lag = false
    let half = app.page.session
    expect(half?.missing == 12 && app.sessions.first?.missing == 12, "an incomplete text is marked, and saved so")
    app.finishText(); await wait(1); app.press(); await wait(0.6); expect(app.page.session == half && app.mode == .idle, "cancelling the rest keeps the old text")
    app.finishText(); while app.mode == .file { await wait(0.05) }
    expect(app.page.session?.missing == nil && app.page.session!.me.count > half!.me.count && app.page.session!.others.count > half!.others.count && app.page.session?.id == half?.id, "Finish the text replaces both sides")
    for s in app.sessions { app.delete(s); app.dismissToast() }; app.show(nil); app.callApp = nil; await wait(0.3); try? FileManager.default.removeItem(at: app.root.appending(path: "Recordings"))

    // 1, 2: a good transcript is never replaced by something worse
    let files = { Store.read(app.root) }, words = (0..<3000).map { Word(text: "w\($0)", start: Double($0) / 4, end: Double($0) / 4 + 0.2) }
    let core = app.core as! FakeCore, sound = core.files(app.root.appending(path: "Recordings/\(UUID().uuidString)"), core.lines(2), call: true)
    var good = Session(kind: .call, me: words, files: sound); good.missing = 5
    app.adopt(good); FakeCore.readSlowly = true
    app.finishText(); await wait(6); expect(app.mode == .file && !app.page.session!.isEmpty && files().first?.me.count == 3000 && files().first?.missing == 5, "1: while the text is written again, the old one stays on disk")
    await app.wrapUp(); expect(files().first == good && app.page.session == good, "1: quitting in the middle keeps it, and the offer to finish")
    app.delete(good); app.dismissToast(); FakeCore.readSlowly = false
    for (n, fail) in [("an error", CoreError.decode as CoreError?), ("Cancel", nil)] {
      let id = UUID(), left = core.files(app.root.appending(path: "Recordings/\(id.uuidString)"), core.lines(2), call: true)
      app.adopt(Session(kind: .call, me: words, recording: id)); app.show(nil)
      FakeCore.readFails = fail; app.recover(left); await wait(1); if fail == nil { app.press() }; while app.mode == .file { await wait(0.05) }; FakeCore.readFails = nil
      let kept = files().first
      expect(kept?.me.count == 3000 && kept?.files == left && (kept?.missing ?? 0) > 0, "2: after \(n), recovery keeps the text from before the crash and can be tried again")
      app.finishText(); while app.mode == .file { await wait(0.05) }; expect(files().first?.missing == nil && files().first?.others.isEmpty == false, "2: and trying again completes it")
      app.delete(app.sessions[0]); app.dismissToast()
    }
    // 7: quitting while the text is being finished
    app.dismissNotice(); await app.record(); await wait(3); let stopping = Task { await app.stop() }; await wait(0.1); expect(app.mode == .stopping, "7: finishing"); await app.wrapUp()
    expect(files().first?.files != nil && files().first?.isEmpty == false && FakeCore.running == 0, "7: quitting waits for the text and the audio"); await stopping.value
    // 14: messages and undo
    let first = app.sessions[0]; app.adopt(Session(kind: .dictation, me: Array(words.prefix(3)))); app.delete(first); app.toast("Something else happened.")
    expect(app.toast?.undo != nil && app.notice?.text == "Something else happened.", "14: another message leaves the undo alone"); app.delete(app.sessions[0]); app.toast?.undo?(); expect(app.sessions.count == 2 && files().count == 2, "14: two deletions, one undo")
    // 15, 21
    app.string.visible = false; app.say("Hidden."); expect(app.bar.unread && !app.bar.alert, "15: a message nobody can see marks the menu bar"); app.dismissNotice(); expect(!app.bar.unread, "15: until it is read"); app.string.visible = true
    window?.orderOut(nil); FakeCore.plan = [(0.1, .micDenied)]; await app.record(); expect(!NSApp.isActive && app.notice?.priority == .failure && app.bar.alert, "15: a failed start offers help without taking focus")
    // 6: Cancel reaches a start that is still waiting for macOS
    FakeCore.plan = [(30, nil)]; let waiting = Task { await app.record() }; await wait(0.3); app.press(); let asked = Date(); await waiting.value; expect(Date().timeIntervalSince(asked) < 1 && app.mode == .idle && FakeCore.running == 0, "6: Cancel ends a start that is still waiting")
    for s in app.sessions { app.delete(s) }; app.dismissToast(); app.dismissNotice(); app.show(nil); app.callApp = nil; try? FileManager.default.removeItem(at: app.root.appending(path: "Recordings"))

    let d = app.dictation
    var down = true; d.keyIsDown = { _ in down }
    var typed = [String]()
    d.insert = { t, _, _ in typed.append(t); return .inserted }
    let folder = app.root.appending(path: "Recordings"), left = { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0 }, front: pid_t = 42
    d.front = { front }
    d.press(); await wait(0.2); expect(d.phase == .hidden, "off until turned on")
    d.turn(true)
    d.press(); await wait(0.1); expect(d.phase == .starting, "says Starting before the microphone runs"); await wait(0.6); expect(d.phase == .listening, "says Listening once it does")
    expect(d.picture?.window?.isKeyWindow == false && d.picture?.window?.canBecomeKey == false, "the panel leaves focus where it was")
    await wait(2); d.release(); d.release(); await wait(1.2)
    expect(typed.count == 1 && typed[0].hasSuffix(" ") && typed[0].count > 8, "release types the text once"); expect(left() == 0, "its audio is gone"); expect(app.sessions.isEmpty, "it is not in the history")
    await wait(1); expect(d.phase == .hidden && d.picture?.window?.isVisible == false, "the panel leaves")
    d.press(); await wait(0.1); d.release(); await wait(1.5); expect(typed.count == 1 && left() == 0 && d.phase == .hidden, "a short tap does nothing")
    d.press(); await wait(1.5); d.cancel(); d.release(); await wait(1.2); expect(typed.count == 1 && left() == 0, "Escape cancels")
    // 4: a release that never arrives
    var only: String?; d.insert = { t, _, why in only = why; typed.append(t); return why.map { .copied($0) } ?? .inserted }
    d.press(); await wait(2); expect(app.bar.dictating, "4: the menu bar shows a dictation"); down = false; await wait(0.3); expect(d.phase != .listening, "4: the key is up, so the hold ends without a release"); await wait(1.5)
    expect(typed.count == 2 && only == nil && FakeCore.running == 0 && !app.bar.dictating, "4: with its text, and the microphone closed"); down = true
    d.press(); await wait(2); d.pause(true); await d.wrapUp(); expect(typed.count == 3 && only != nil && FakeCore.running == 0, "4: opening the shortcut setting ends it too, and copies the text"); d.pause(false)
    // 5: an earlier hold cannot touch a later one
    FakeCore.plan = [(1.0, .micMissing), (0.1, nil)]
    d.press(); await wait(0.1); d.release(); await wait(0.1); d.press(); await wait(2.2); expect(d.phase == .listening && !d.words.isEmpty || !d.guess.isEmpty, "5: a failed earlier start leaves the running one alone"); d.release(); await wait(1.2); expect(typed.count == 4 && FakeCore.running == 0, "5: and its text arrives")
    // 8: speaking again while the last text is still being placed
    d.insert = { t, _, _ in await wait(2.5); typed.append(t); return .inserted }
    d.press(); await wait(2); d.release(); await wait(0.9); d.press(); await wait(1.8); expect(d.phase == .listening && FakeCore.running == 1, "8: a second hold records at once"); d.release(); await wait(5.5); expect(typed.count == 6 && left() == 0 && d.phase == .hidden, "8: and both texts arrive, in order")
    // 9
    d.insert = { t, _, _ in typed.append(t); return .inserted }
    FakeCore.missing = 25; FakeCore.readFails = .decode; d.press(); await wait(2); d.release(); await wait(2.5); FakeCore.readFails = nil
    if case .said(let m, _) = d.phase { expect(m.contains("incomplete"), "9: an incomplete dictation says so") } else { expect(false, "9: an incomplete dictation says so") }
    d.press(); await wait(2); d.release(); while d.busy { await wait(0.1) }; FakeCore.missing = nil
    expect(typed.last!.count > 200 && d.phase == .said("", bad: false), "9: and when its sound can be read again, nothing is missing"); typed.removeLast()
    // 7: quitting during a dictation
    d.press(); await wait(1.5); await d.wrapUp(); expect(FakeCore.running == 0 && left() == 0, "7: quitting closes a dictation and removes its audio")
    d.press(); await wait(1.5); d.release(); await d.wrapUp(); expect(typed.count == 8 && left() == 0, "7: but finishes one that is being written")
    // 7: a crash before the folder told its name
    app.prefs.set([String](), forKey: "dictationStarting"); let orphan = folder.appending(path: UUID().uuidString); _ = core.files(orphan, core.lines(), call: false); try? Data().write(to: orphan.appending(path: "open")); d.start(); expect(left() == 0, "7: audio left by a crash in the first moment is removed")
    // 18
    func key(_ c: String, _ code: UInt16, _ f: NSEvent.ModifierFlags) -> Shortcut? { Shortcut(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: 0, windowNumber: 0, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!) }
    expect(key("c", 8, .command) == nil && key("q", 12, .command) == nil && key("a", 0, .option) == nil && key("c", 8, .control) == nil && key("d", 2, [.control, .option]) != nil && key("d", 2, [.command, .shift]) == nil, "18: shortcuts other apps need are refused")
    // The panels on screen ignore the mouse during these checks, so ask two that are never shown.
    expect(!DictationWindow(d, .free).ignoresMouseEvents && DictationWindow(d, .hold).ignoresMouseEvents, "hands-free: its panel takes clicks, the held one lets them through")
    // hands-free
    typed = []; var goal: pid_t?; d.insert = { t, to, why in goal = to; only = why; typed.append(t); return why.map { .copied($0) } ?? .inserted }
    // Live dictation uses the same field until the last correction, or until undo.
    let held = Field("replace", 0, 7), otherField = Field()
    d.spot = { $0 == front ? held : otherField }
    d.press(); await wait(1.6); expect(held.text != "replace" && !d.guess.isEmpty, "hold writes the guess before release")
    d.cancel(); await d.wrapUp(); expect(held.text == "replace" && typed.isEmpty, "Escape restores the selection without pasting")
    let gone = Field("replace", 0, 7); d.spot = { _ in gone }
    d.press(); await wait(1.6); gone.readable = false; d.cancel(); await d.wrapUp()
    if case .said(let m, _) = d.phase { expect(typed == ["replace"] && m.contains("copied"), "a selection Escape cannot put back is copied, and the panel says so") } else { expect(false, "a selection Escape cannot put back is copied, and the panel says so") }
    d.close(); typed = []
    // quitting with the key held, while recognition takes long to stop
    let slow = Field("replace", 0, 7); d.spot = { _ in slow }
    d.stopping = { r in try? await Task.sleep(for: .seconds(5)); return try await r.stop() }
    d.press(); await wait(1.6); let quit = Date(), spoken = slow.text; await d.wrapUp()
    expect(spoken != "replace" && slow.text == "replace" && typed.isEmpty && Date().timeIntervalSince(quit) < 4.5, "quitting with the key held puts the selection back before it leaves, whatever recognition does")
    d.stopping = { try await $0.stop() }; while FakeCore.running > 0 { await wait(0.1) }; await wait(0.8)
    // the key is pressed in one app, and another comes to the front before the first word
    let mine = Field("mine", 0, 4), theirs = Field("theirs", 0, 6); var ahead = front
    d.spot = { $0 == front ? mine : theirs }; d.front = { ahead }
    d.press(); await wait(0.15); ahead = 43; await wait(1.8)
    expect(theirs.text == "theirs" && mine.text == "mine", "words never go to an app that came to the front after the press")
    d.release(); await d.wrapUp()
    expect(theirs.text == "theirs" && mine.text == "mine" && typed.count == 1 && only != nil, "its selection stays, and the text is only copied")
    d.close(); typed = []
    d.spot = { _ in nil }; d.press(); await wait(1); core.latest?.send(.leftOpen(.me)); await wait(0.2)
    expect(app.notice?.text.contains("microphone did not close") == true, "a microphone that a dictation could not close is said in the window")
    d.cancel(); await d.wrapUp(); app.closeNotice()
    // hands-free: the shortcut first, then a click into the field that is meant
    let origin = Field("one"), clicked = Field(); ahead = front; d.spot = { $0 == front ? origin : clicked }
    d.toggle(); await wait(0.15); ahead = 43; await wait(1.8)
    expect(!clicked.text.isEmpty && origin.text == "one", "hands-free: the words go to the field that has the keyboard when they come")
    d.toggle(); await d.wrapUp(); expect(clicked.text.hasSuffix(" ") && origin.text == "one" && typed.isEmpty, "hands-free: and stay there to the end")
    let chosen = Field("theirs", 0, 6); ahead = front; d.spot = { $0 == front ? origin : chosen }
    d.toggle(); await wait(0.15); ahead = 43; await wait(1.8); d.toggle(); await d.wrapUp()
    expect(chosen.text == "theirs" && origin.text == "one" && typed.count == 1 && only != nil, "hands-free: but never over something selected there, then the text is only copied")
    d.close(); typed = []
    // no field has the keyboard at the press: the first one without a selection is right
    final class Flag: @unchecked Sendable { var on = false }
    let arriving = Field(), there = Flag(); ahead = front; d.spot = { _ in there.on ? arriving : nil }
    d.press(); await wait(0.15); there.on = true; ahead = 43; await wait(1.8); d.release(); await d.wrapUp()
    expect(arriving.text.hasSuffix(" ") && typed.isEmpty, "no field at the press: the first one without a selection takes the words")
    d.close(); typed = []; d.spot = { _ in nil }; d.front = { front }
    // the key is let go while the start is still slow: that ends it, and nothing heard afterwards is used
    var stops = 0; d.stopping = { r in stops += 1; return try await r.stop() }
    FakeCore.plan = [(0.1, nil)]; FakeCore.hang = true; d.press(); await wait(0.7); d.release(); await wait(0.3)
    expect(FakeCore.running == 0 && stops == 1, "letting go closes a recording whose start has not returned yet")
    await wait(1.2); expect(!d.busy, "and ends the dictation without waiting for that start")
    FakeCore.hang = false; await wait(1.5); expect(typed.isEmpty && stops == 1 && left() == 0, "nothing of it arrives later")
    d.close(); stops = 0; FakeCore.plan = [(2, nil)]; d.press(); await wait(0.7); d.release(); await wait(0.4)
    expect(!d.busy && !app.bar.dictating, "letting go during the question of macOS ends the dictation, in the menu bar too")
    await wait(2.2); expect(stops == 0 && FakeCore.running == 0 && typed.isEmpty && left() == 0, "and the microphone is not opened afterwards")
    d.close(); FakeCore.plan = [(2, nil)]; d.press(); await wait(0.1); d.release(); await wait(2.6)
    expect(stops == 0 && FakeCore.running == 0 && typed.isEmpty && d.phase == .hidden, "nor after a short press during that question")
    d.close(); stops = 0; d.press(); d.release(); await wait(1.4)
    expect(stops == 0 && FakeCore.running == 0, "a key let go before the dictation has begun opens no microphone")
    // one text is still being placed, the next dictation is cancelled, a third one speaks: the first text comes first
    var placing = 0, together = false, order = [Int]()
    d.insert = { t, _, _ in let n = order.count; order.append(n); placing += 1; if placing > 1 { together = true }; await wait(n == 0 ? 3 : 0.1); placing -= 1; typed.append(t); return .inserted }
    d.press(); await wait(1.5); d.release(); await wait(0.9)
    d.press(); await wait(0.2); d.cancel(); await wait(0.1)
    d.press(); await wait(1.5); d.release(); await d.wrapUp()
    expect(typed.count == 2 && !together, "a cancelled dictation between two others does not let the later text overtake the earlier one")
    // quick presses in every order, with a slow start, a slow stop and a slow field
    let slowField = Field(); slowField.onRead = { Thread.sleep(forTimeInterval: 0.12) }
    typed = []; placing = 0; together = false; d.spot = { _ in slowField }
    d.stopping = { r in try? await Task.sleep(for: .seconds(0.8)); return try await r.stop() }
    let acts: [() -> Void] = [{ d.press() }, { d.release() }, { d.toggle() }, { d.cancel() }]
    for round in 0..<16 {
      if round % 2 == 0 { FakeCore.plan = [(0.9, nil)] }
      for step in 0..<4 { acts[(round / 4 + round * step + step) % 4](); await wait([0.05, 0.3, 0.6, 0.15][(round + step) % 4]) }
    }
    down = false; d.release(); d.cancel(); await d.wrapUp()
    for _ in 0..<100 where d.busy || FakeCore.running > 0 || placing > 0 { await wait(0.1) }
    await wait(1.2); FakeCore.plan = []; down = true
    expect(!d.busy && FakeCore.running == 0 && left() == 0 && !together, "quick presses in every order leave no microphone open, no audio and no two texts at once")
    d.close(); typed = []; d.stopping = { try await $0.stop() }; d.insert = { t, to, why in goal = to; only = why; typed.append(t); return why.map { .copied($0) } ?? .inserted }
    d.front = { front }; d.spot = { $0 == front ? held : otherField }
    d.toggle(); await wait(1.6); expect(!held.text.isEmpty && held.text != "replace", "hands-free writes while listening")
    d.front = { 43 }; d.toggle(); await d.wrapUp()
    expect(held.text.hasSuffix(" ") && otherField.text.isEmpty && typed.isEmpty, "finishes in the original field after switching apps")
    d.toggle(); await wait(1.6); d.interrupt("Locked"); await d.wrapUp()
    expect(otherField.text.hasSuffix(" ") && typed.isEmpty, "interruption finishes a working field")
    d.toggle(); await wait(1.6); otherField.readable = false; d.interrupt("Locked"); await d.wrapUp()
    expect(typed.count == 1 && only == "Locked", "interruption copies when the field disappears")
    let ignored = Field(); ignored.takes = false; d.spot = { _ in ignored }
    d.press(); await wait(1.6); d.release(); await d.wrapUp()
    expect(typed.count == 2 && only != nil && ignored.text.isEmpty && typed.last!.count > 8, "an ignored write copies the whole text without pasting")
    let second = Field()
    d.spot = { _ in nil }
    d.insert = { t, _, _ in await wait(2); typed.append(t); return .inserted }
    d.press(); await wait(1.5); d.release(); await wait(0.8)
    d.spot = { _ in second }; d.toggle(); await wait(1.4)
    expect(second.text.isEmpty && !d.guess.isEmpty, "live words wait for the preceding paste")
    await wait(1); expect(!second.text.isEmpty && typed.count == 3, "then appear while still speaking")
    d.cancel(); await d.wrapUp(); expect(second.text.isEmpty, "hands-free Cancel takes back the words")
    d.spot = { _ in nil }; d.front = { front }; typed = []
    d.insert = { t, to, why in goal = to; only = why; typed.append(t); return why.map { .copied($0) } ?? .inserted }

    down = false; d.toggle(); await wait(1.5); expect(d.phase == .listening && d.since != nil, "hands-free: one press starts it, and no key needs to stay down")
    d.press(); d.release(); await wait(0.3); expect(d.phase == .listening && FakeCore.running == 1, "hands-free: the hold shortcut neither starts nor ends anything")
    let panel = d.picture?.window; expect(panel?.isVisible == true && panel?.isKeyWindow == false, "hands-free: its panel does not take the keyboard")
    func click(_ x: CGFloat, _ y: CGFloat) async {
      for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { panel!.postEvent(NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false); await wait(0.1) }
    }
    await click(520 - 30 - 12 - 30, 26 + 12 + 17); expect(d.phase == .finishing, "hands-free: a click on Finish finishes"); await wait(1.2)
    let now = d.front()
    expect(typed.count == 1 && goal == now && now == front && !NSApp.isActive && left() == 0, "hands-free: the text goes to the app in front, which is still the user's")
    down = true; d.press(); await wait(1); d.toggle(); await wait(0.3); expect(d.phase == .listening && FakeCore.running == 1, "both: the hands-free shortcut leaves a held one alone"); d.release(); await wait(1.2); expect(typed.count == 2, "both: which ends as usual")
    d.toggle(); await wait(1.5); d.cancel(); await wait(1.2); expect(typed.count == 2 && FakeCore.running == 0 && left() == 0 && d.phase == .hidden, "hands-free: Cancel leaves nothing")
    d.toggle(); await wait(1.5); d.interrupt("The Mac was locked or asleep."); await wait(9)
    if case .said(let m, _) = d.phase { expect(typed.count == 3 && only != nil && FakeCore.running == 0 && m.contains("copied"), "lock: the text is copied, not pasted, and the message waits") } else { expect(false, "lock: the message waits") }
    d.close(); await wait(0.6); expect(d.phase == .hidden, "lock: until it is closed")
    d.toggle(); await wait(1.5); await d.wrapUp(); expect(typed.count == 4 && only != nil && left() == 0, "quit: a hands-free dictation is finished and copied")
    d.close(); d.change(.free, d.shortcuts[.hold]!); expect(d.trouble[.free] != nil && d.shortcuts[.free] == .handsFree, "the two shortcuts must differ"); d.turn(false); d.turn(true)
    // half an hour of speech: 6000 words in 200 pieces, one of them kept back
    var most = 0; FakeCore.flood = 6000; d.toggle(); let began = cpu(); while d.phase != .listening { await wait(0.05) }
    for _ in 0..<60 { await wait(0.1); most = max(most, d.words.count) }; let used = cpu() - began
    d.toggle(); while typed.count < 5 { await wait(0.1) }; FakeCore.flood = 0
    let count = typed[4].split(separator: " ").count; expect(count == 6000 && !typed[4].contains("\n") && most <= 80, "long: every word of 6000 arrives in one line, and the panel holds only the last \(most)")
    print(String(format: "     %.0f%% CPU while 1000 words a second arrive", used / 6 * 100))
    typed = ["x"]
    d.insert = { _, _, _ in .copied("A password field is active.") }
    d.press(); await wait(2.5); d.release(); await d.wrapUp(); expect(d.phase == .said("A password field is active. The text is copied: press ⌘V to paste it.", bad: false), "a fallback says so")
    d.insert = { t, _, _ in typed.append(t); return .inserted }
    app.prefs.set(true, forKey: "primedMic"); app.prefs.set(true, forKey: "primedCall"); app.callApp = "com.microsoft.teams2"; app.startMuted = true; await app.record(); await wait(2)
    d.press(); await wait(2.5); d.release(); await wait(1.2)
    expect(typed.count == 2 && app.mode == .live && app.page.live && app.muted && app.page.session?.me.isEmpty == true, "dictation works without unmuting the call"); let n = app.page.session!.others.count; await wait(6)
    expect(app.page.session!.me.isEmpty && app.page.session!.others.count > n, "only the others are recorded"); await app.stop(); expect(app.sessions.count == 1 && left() == 1, "only the call is kept")
    d.turn(false); print(bad == 0 ? "ALL PASSED" : "\(bad) FAILED"); await app.wrapUp(); exit(bad == 0 ? 0 : 1)
  }

  func checkLive(_ files: [String]) async {
    guard app.root.path.contains("/tmp/") else { print("refused: this would use the real Application Support"); exit(2) }
    print("packs installed:", app.installed.map(\.file), "of", app.packs.count, "| suggested", app.suggested)
    for f in files {
      app.transcribe(URL(fileURLWithPath: f)); let t = Date()
      while app.mode == .file { await wait(0.05) }
      let s = app.page.session
      print(String(format: "%.1f s", Date().timeIntervalSince(t)), s?.lang ?? "-", s?.name ?? "-", "|", s?.text ?? app.notice?.text ?? "nothing")
    }
    let disk = { (try? FileManager.default.contentsOfDirectory(atPath: app.root.appending(path: "Transcripts").path).count) ?? 0 }
    print("history", app.sessions.count, "on disk", disk())
    if let s = app.sessions.first {
      app.rename(s.id, "Renamed"); print("renamed:", app.sessions[0].name)
      app.delete(s); print("deleted: history", app.sessions.count, "on disk", disk(), "(kept until the undo is gone)")
      app.toast?.undo?(); print("undone: history", app.sessions.count, "on disk", disk())
      app.delete(app.sessions[0]); app.dismissToast(); print("deleted for good: history", app.sessions.count, "on disk", disk(), "| the audio file still there:", files.allSatisfy { FileManager.default.fileExists(atPath: $0) })
    }
    if let w = window, let v = w.contentView?.superview {
      let p = NSPoint(x: w.frame.width - 40, y: w.frame.height - 27); print("click at About lands in:", v.hitTest(p).map { String(describing: type(of: $0)) } ?? "nothing", "| window buttons at y", w.standardWindowButton(.closeButton).map { $0.convert($0.bounds, to: nil).midY - w.frame.height + 27 } ?? 0)
    }
    await quit()
  }

  private func measure() async {
    setbuf(stdout, nil)
    func sample(_ name: String) async { let a = cpu(), t = Date(); await wait(5); print(String(format: "%@: %.1f%% CPU", name, (cpu() - a) / Date().timeIntervalSince(t) * 100)) }
    guard let w = window else { return }
    w.level = .floating; w.orderFrontRegardless()  // on top, or macOS would call it covered and nothing would be drawn
    app.prefs.set(true, forKey: "primedMic"); app.prefs.set(true, forKey: "primedCall")
    await wait(2); await sample("idle"); app.callApp = "com.microsoft.teams2"
    await app.record(); await wait(1.5); await sample("recording a call")
    print("really visible:", w.occlusionState.contains(.visible), "| drawing:", app.string.visible && app.string.awake)
    w.orderOut(nil); await wait(1); print("drawing while closed:", app.string.visible); await sample("recording, window closed"); w.orderFrontRegardless()
    await app.stop(); await wait(6); await sample("idle with a transcript"); await quit()
  }
}
