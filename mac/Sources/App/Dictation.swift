import SwiftUI
import Carbon.HIToolbox
import AVFoundation
import EarshotCore

/// Hold a shortcut in any app and speak at the cursor. A second shortcut works hands-free: press to
/// start, press again to finish. Off until turned on.
/// The text is never kept or logged, and its audio is deleted at once.
@MainActor final class Dictation: ObservableObject {
  enum Phase: Equatable { case hidden, starting, listening, finishing, said(String, bad: Bool) }
  @Published private(set) var phase = Phase.hidden
  enum Kind: CaseIterable { case hold, free, mark }  // the third is not a dictation: it marks a moment of a recording
  @Published private(set) var kind = Kind.hold       // which panel shows: the hands-free one takes clicks
  @Published private(set) var since: Date?
  @Published private(set) var words = [Word]()   // the last ones of the dictation being shown; it may run for half an hour
  @Published private(set) var guess = [Word]()
  @Published private(set) var shortcuts: [Kind: Shortcut]
  @Published private(set) var trouble = [Kind: String]()  // why a shortcut does not work
  @Published private(set) var trusted = false
  enum Mic { case unasked, refused, fine }
  @Published private(set) var mic = Mic.fine
  @Published private(set) var on: Bool

  let string = StringMotion()
  private unowned let app: AppModel
  private let keys = HotKeys()
  private lazy var windows = [Kind.hold: DictationWindow(self, .hold), .free: DictationWindow(self, .free)]
  var busy: Bool { hold != nil }
  private var hold: Hold?, last: Hold?, hiding: Task<Void, Never>?, watch: Timer?, tokens = [NSObjectProtocol]()
  private var open = Set<ObjectIdentifier>() { didSet { app.bar.dictating = !open.isEmpty } }  // holds with the microphone on
  private var later: String?  // a message that must not cover the hold being spoken now
  /// Replaced in the checks, which must not press keys, read them, or touch the clipboard.
  var front: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
  var spot: LiveWriter.Find = { try AXSpot.focused($0) }
  var insert: (_ text: String, _ target: pid_t?, _ copyOnly: String?) async -> Insertion.Result = Insertion.insert
  var stopping: (any Recording) async throws -> RecordingFiles = { try await $0.stop() }
  var keyIsDown: (UInt32) -> Bool = { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }
  static let tap = 0.35  // seconds; anything shorter is a slip of the finger
  static let limit = 600.0  // no hold is longer, whatever the keyboard says

  /// One press of the shortcut with everything that belongs to it, so that an earlier one can never disturb a later one.
  @MainActor private final class Hold {
    let kind: Kind, from = Date()
    var target: pid_t?  // hands-free: replaced when it is finished
    var previous: Hold?  // while its text is not placed yet
    var words = [Word](), guess = [Word](), missing = 0.0, warning: String?
    var copyOnly: String?, cancelled = false, seenDown = false
    let released = Gate(), settled = Gate()  // let go or cancelled; its text is placed, or there is none
    let moved = Gate()  // the start has ended, or the key was let go first
    var task: Task<Void, Never>?, starting: Task<Void, Never>?, opening = true, startError: Error?
    var recording: (any Recording)?, stop: Task<Result<RecordingFiles, Error>, Never>?
    var late = false  // it opened only after the key was let go: nothing of it is wanted
    var closed = false  // stop() has returned: whatever the core sends now was not said into this dictation
    init(_ k: Kind, after h: Hold?) { kind = k; previous = h.flatMap { $0.settled.isOpen ? nil : $0 } }
  }
  @MainActor private final class Gate {
    private(set) var isOpen = false
    private var waiting = [CheckedContinuation<Void, Never>]()
    func open() { isOpen = true; for w in waiting { w.resume() }; waiting = [] }
    func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
  }

  init(app: AppModel) {
    self.app = app
    if app.isFake { front = { nil }; spot = { _ in nil } }
    on = app.prefs.bool(forKey: "dictation")
    shortcuts = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, Shortcut(app.prefs.string(forKey: $0.key)) ?? $0.standard) })
    keys.pressed = { [weak self] in switch $0 { case .hold: self?.press(); case .free: self?.toggle(); case .mark: self?.app.mark() } }
    keys.released = { [weak self] in self?.release() }
    keys.escaped = { [weak self] in self?.cancel() }
  }
  func start() {
    // Dictations cut short by a crash leave audio behind: it was never meant to stay.
    for id in ids { erase(id) }
    if let before = app.prefs.stringArray(forKey: "dictationStarting"), let now = folders() {  // the crash came before the folder had told its name
      let new = now.filter { !before.contains($0) }.map { recordings.appending(path: $0) }
        .filter { FileManager.default.fileExists(atPath: $0.appending(path: "open").path) && !FileManager.default.fileExists(atPath: $0.appending(path: "others.caf").path) }
      if new.count == 1 { try? FileManager.default.removeItem(at: new[0]) }
      app.prefs.removeObject(forKey: "dictationStarting")
    }
    // The key's release goes elsewhere when the Mac locks, sleeps or changes user: end the hold and keep the text.
    let end: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.interrupt("The Mac was locked or asleep.") } }
    for n in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] { tokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main, using: end)) }
    tokens.append(DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: end))
    refresh(); register()
  }
  func refresh() {
    let t = AXIsProcessTrusted(), s = AVCaptureDevice.authorizationStatus(for: .audio)
    let m: Mic = app.isFake ? .fine : s == .notDetermined ? .unasked : s == .authorized ? .fine : .refused
    if t != trusted { trusted = t }; if m != mic { mic = m }
  }
  private var recordings: URL { app.root.appending(path: "Recordings") }
  /// nil when the folder cannot be read: that must never look like an empty one.
  private func folders() -> [String]? { try? FileManager.default.contentsOfDirectory(atPath: recordings.path) }
  private var ids: [String] { get { app.prefs.stringArray(forKey: "dictationAudio") ?? [] } set { app.prefs.set(newValue, forKey: "dictationAudio") } }
  func owns(_ audio: URL) -> Bool { ids.contains(audio.deletingLastPathComponent().lastPathComponent) }

  // ---- settings ----
  func turn(_ on: Bool) { self.on = on; app.prefs.set(on, forKey: "dictation"); if !on { cancel() }; register() }
  func change(_ k: Kind, _ s: Shortcut) {
    let old = shortcuts[k]
    shortcuts[k] = s; register()
    if let why = trouble[k] { shortcuts[k] = old; register(); trouble[k] = why } else { app.prefs.set(s.stored, forKey: k.key) }
  }
  func pause(_ yes: Bool) { if yes { interrupt("The shortcut was being changed."); keys.unregister() } else { register() } }  // while a new shortcut is typed
  /// The shortcuts Earshot takes from other apps now: those of dictation while it is on, the one for marks while a recording runs.
  private(set) var taken = Set<Kind>()
  func arm(_ recording: Bool) {
    guard recording != taken.contains(.mark), typing == nil else { return }
    if recording { take(.mark) } else { keys.unregister(.mark); taken.remove(.mark) }
  }
  private func take(_ k: Kind) { if trouble[k] == nil, app.isFake || keys.register(shortcuts[k]!, k) { taken.insert(k) } }  // the fake app takes no keys from anyone
  private func register() {
    keys.unregister(); trouble = [:]; taken = []
    for k in Kind.allCases where on || k == .mark {
      let s = shortcuts[k]!
      if let other = Kind.allCases.first(where: { $0 != k && shortcuts[$0] == s && (on || $0 == .mark) }) { trouble[k] = "The shortcuts must be different. Choose another one."; trouble[other] = trouble[k] }
      else if s.usedByMac { trouble[k] = "macOS already uses \(s.label), often to switch keyboards. Choose another one, or turn that off in System Settings, Keyboard, Keyboard Shortcuts." }
      else { take(k); if !taken.contains(k) { trouble[k] = "Another app already uses \(s.label). Choose another one." } }
    }
    if !app.recorded { keys.unregister(.mark); taken.remove(.mark) }  // it was only tried
  }
  /// The settings page is waiting for this shortcut to be typed.
  @Published private(set) var typing: Kind?
  @Published private(set) var refused = false
  private var monitor: Any?
  func listen(_ k: Kind) {
    quiet(); refused = false; typing = k; pause(true)
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
      if e.keyCode == UInt16(kVK_Escape) { self?.quiet() } else if let s = Shortcut(e) { self?.quiet(); self?.change(k, s) } else { self?.refused = true }
      return nil
    }
  }
  func quiet() { if let m = monitor { NSEvent.removeMonitor(m); monitor = nil; typing = nil; pause(false) } }
  var lang: String {
    get {
      let all = app.installed.flatMap(\.langs)
      if let l = app.prefs.string(forKey: "dictationLang"), all.contains(l) { return l }
      if app.lang != "auto" { return app.lang }
      let mine = Locale.preferredLanguages.map { String($0.split(separator: "-")[0]) }
      return mine.lazy.compactMap { m in all.first { $0.split(separator: "-")[0] == m } }.first ?? all.first ?? "auto"
    }
    set { objectWillChange.send(); app.prefs.set(newValue, forKey: "dictationLang") }
  }
  func askMicrophone() { Task { _ = await AVCaptureDevice.requestAccess(for: .audio); refresh() } }
  /// macOS shows its own prompt and adds Earshot to the list; the switch itself is the user's.
  func askTrust() { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) }
  func openMicSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!) }
  func openTrustSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }

  // ---- one dictation ----
  private var speaking: Hold? { hold.flatMap { $0.released.isOpen ? nil : $0 } }
  func press() { if speaking == nil { begin(.hold) } }
  /// The hands-free shortcut: starts, and the next press finishes. It leaves a held one alone.
  func toggle() { if let h = speaking { if h.kind == .free { finish() } } else { begin(.free) } }
  private func begin(_ k: Kind) {
    guard on else { return }
    hiding?.cancel()
    guard app.ready else { return say("Open Earshot and download a language first.", bad: true) }
    app.updates.interrupt(); app.updates.schedule()
    let h = Hold(k, after: last); h.target = front()
    hold = h; last = h; words = []; guess = []; since = nil
    withAnimation(Theme.key) { kind = k }
    if k == .hold, !app.isFake { keys.watchEscape(shortcuts[.hold]!) }  // hands-free, Escape stays with the app being used
    string.mode = .busy; show(.starting)
    h.task = Task { await run(h) }
    watch?.invalidate()
    guard k == .hold else { return }
    watch = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look(h) } }
  }
  /// The release can get lost. Believe the keyboard, but only after it has shown the key as down once.
  private func look(_ h: Hold) {
    guard hold === h, !h.released.isOpen else { watch?.invalidate(); return }
    let down = keyIsDown(shortcuts[.hold]!.key)
    if down { h.seenDown = true }
    if h.seenDown && !down || Date().timeIntervalSince(h.from) > Self.limit { release() }
  }
  func release() {
    guard let h = speaking, h.kind == .hold else { return }
    Date().timeIntervalSince(h.from) < Self.tap ? cancel() : finish()
  }
  /// Closes the microphone; the text follows.
  func finish() {
    guard let h = speaking else { return }
    if h.kind == .free { h.target = front() }
    watch?.invalidate()
    string.mode = .busy; show(.finishing)
    letGo(h)
  }
  /// The end of listening, whatever ends it: from this moment nothing is heard. An open recording is closed, a start
  /// that has not come that far is cancelled, and one that opens later all the same is closed as it opens.
  private func letGo(_ h: Hold) {
    h.released.open(); h.moved.open()
    if h.recording != nil { close(h) } else { h.starting?.cancel(); open.remove(ObjectIdentifier(h)) }  // nothing listens: the menu bar says so at once
  }
  @discardableResult private func close(_ h: Hold) -> Task<Result<RecordingFiles, Error>, Never>? {
    if h.stop == nil, let r = h.recording {
      h.stop = Task { [stopping] in
        let result: Result<RecordingFiles, Error>
        do { result = .success(try await stopping(r)) } catch { result = .failure(error) }
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }  // events sent before stop() returned
        h.closed = true; h.recording = nil  // or the last dictation would keep its files open until the next one
        return result
      }
    }
    return h.stop
  }
  /// The core has a recording, told by its first event or by the start returning, whichever comes first.
  private func opened(_ h: Hold, _ r: any Recording) {
    guard h.recording == nil, !h.closed else { return }
    h.recording = r; ids.append(r.id.uuidString)
    guard h.released.isOpen else { return }
    h.late = true
    Task { _ = await close(h)?.value; open.remove(ObjectIdentifier(h)); erase(r.id.uuidString) }
  }
  /// Close the microphone now. Finish in the same field if possible, otherwise copy.
  func interrupt(_ why: String) {
    guard let h = speaking else { return }
    h.copyOnly = why; finish()
  }
  func cancel() {
    guard let h = hold, !h.cancelled else { return }
    h.cancelled = true; watch?.invalidate(); keys.forgetEscape()
    hold = nil; words = []; guess = []
    string.mode = .idle; show(.hidden)
    letGo(h)
  }
  /// Before quitting: one still held is dropped; a hands-free one is finished, and one being written is waited for.
  func wrapUp() async {
    let held = speaking.flatMap { $0.kind == .hold ? $0 : nil }, dropped = held != nil
    if let held {
      cancel()
      await atMost(3) { await held.settled.wait() }  // its field gets its text back before anything else
    } else { interrupt("Earshot was closed.") }
    var all = [Task<Void, Never>](), h = last
    while let x = h { if let t = x.task { all.append(t) }; h = x.previous }
    // a cancelled start may hang on a macOS question; writing takes as long as the core allows
    await atMost(dropped && all.count == 1 ? 3 : 90) { [all] in for t in all { await t.value } }
  }

  private func on(_ e: CoreEvent, _ h: Hold) {
    if h.closed { return }
    let shown = hold === h
    switch e {
    case .opened(let r): opened(h, r)
    case .started: if shown, !h.released.isOpen { since = Date(); string.mode = .live(call: false); show(.listening) }
    case .level(_, let v): if shown { string.level(.me, v); app.bar.mic = v }
    case .partial(_, let open, let tail): h.guess = open + tail
    case .commit(_, let w): h.words += w; h.guess = []
    case .replace(_, let w): h.words = w; h.guess = []
    case .reset: h.words = []; h.guess = []
    case .behind(let s): h.missing = s
    case .warning(let text, _): h.warning = text
    case .leftOpen(let side): app.leftOpen(side)
    default: break
    }
    if case .level = e { return }
    let recent = Array(h.words.dropFirst(max(0, h.words.count / 20 * 20 - 60)))  // in steps, so that lines do not reflow at every word
    if shown, recent != words { words = recent }
    if shown, h.guess != guess { guess = h.guess }
  }

  /// After a recognition error the last guess may be the only record of the end.
  static func finalWords(_ words: [Word], guess: [Word], incomplete: Bool) -> [Word] {
    incomplete ? words + guess : words
  }

  private func run(_ h: Hold) async {
    let me = ObjectIdentifier(h), writer = LiveWriter()
    guard !h.released.isOpen else {  // let go before this began: the microphone is not even asked for
      await h.previous?.settled.wait(); h.previous = nil
      return done(h, nil, bad: false)
    }
    open.insert(me)
    Task { [spot] in await writer.bind(h.target, find: spot, free: h.kind == .free) }  // now, while the keyboard is where the key was pressed
    if app.mode != .starting, let now = folders() { app.prefs.set(now, forKey: "dictationStarting") }  // see start()
    h.starting = Task {
      // weakly: the core keeps this for as long as the recording lives, and the hold keeps the recording
      do { opened(h, try await app.core.record(.microphone, lang: lang) { [weak h] e in DispatchQueue.main.async { MainActor.assumeIsolated { if let h { self.on(e, h) } } } }) }
      catch { h.startError = error }
      app.prefs.removeObject(forKey: "dictationStarting")
      h.opening = false
      if h.recording == nil { open.remove(me) }
      h.moved.open()
    }
    await h.moved.wait()
    // A start that failed, or one the key was let go of before it had a recording (see `opened` for a late one).
    guard let r = h.recording, !h.late, h.released.isOpen || h.startError == nil else {
      if let r = h.recording, !h.late { h.late = true; Task { _ = await close(h)?.value; open.remove(me); erase(r.id.uuidString) } }
      await h.previous?.settled.wait(); h.previous = nil
      let quiet = h.cancelled || h.released.isOpen && (h.opening || h.late || h.startError is CancellationError || h.startError as? CoreError == .aborted)
      return done(h, quiet ? nil : h.startError.map(AppModel.explain), bad: true)
    }
    let id = r.id.uuidString
    let ticks = Task {
      while !h.released.isOpen {
        try? await Task.sleep(for: .milliseconds(250))
        if h.released.isOpen { break }
        if h.previous?.settled.isOpen == false || h.words.isEmpty && h.guess.isEmpty { continue }
        _ = await writer.show(h.words + h.guess, in: front(), find: spot)
      }
    }
    await h.released.wait()
    ticks.cancel()
    // The microphone first. Recognition may need half a minute to stop, and what gives a field its text back must not wait for that.
    let stopped = close(h)!
    await ticks.value
    if h.cancelled {  // Escape, or quitting with the key held
      let lost = await takeBack(writer, h)
      let closing = Task { _ = await stopped.value; open.remove(me); erase(id) }
      await h.previous?.settled.wait(); h.previous = nil  // settled only after the one before it, or a later text could overtake that one
      done(h, lost, bad: true, stays: true)
      return await closing.value
    }
    var failed: Error?, files: RecordingFiles?
    switch await stopped.value { case .success(let f): files = f; case .failure(let e): failed = e }
    open.remove(me)
    // Recognition was still behind when the core stopped waiting: read the saved sound again rather than lose words.
    if !h.cancelled, h.missing > 0 || failed != nil, let sound = files?.me {
      let whole = Hold(h.kind, after: nil)
      if (try? await app.core.transcribe(sound, lang: lang, onEvent: { e in DispatchQueue.main.async { MainActor.assumeIsolated { self.on(e, whole) } } })) != nil {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        if whole.words.count >= h.words.count && !whole.words.isEmpty { h.words = whole.words; h.guess = []; h.missing = 0; failed = nil }
      }
    }
    await h.previous?.settled.wait(); h.previous = nil  // texts arrive in the order they were spoken
    defer { erase(id) }
    if h.cancelled { return done(h, await takeBack(writer, h), bad: true, stays: true) }
    let incomplete = h.missing > 0 || failed != nil || h.warning != nil
    let final = Self.finalWords(h.words, guess: h.guess, incomplete: incomplete)
    let text = Insertion.oneLine(final)
    if text.isEmpty {
      let lost = await takeBack(writer, h)
      return done(h, [failed.map(AppModel.explain) ?? h.warning ?? "No speech recognized.", lost].compactMap { $0 }.joined(separator: " "), bad: failed != nil || lost != nil, stays: lost != nil)
    }
    let shown = await writer.show(final, in: h.copyOnly == nil ? front() : nil, find: spot, last: true)
    let placement = await writer.settle(shown)
    if h.cancelled { return done(h, await takeBack(writer, h), bad: true, stays: true) }
    if hold === h { keys.forgetEscape() }
    let short = incomplete ? "The text may be incomplete." : nil
    let result: Insertion.Result
    switch placement {
    case .placed: result = .inserted
    case .copy:
      let began = await writer.began, foreign = await writer.foreign
      result = await insert(text, h.target, h.copyOnly ?? (began ? "The field could not be updated." : foreign ? "Text is selected where the words would go." : "The cursor is not where you started."))
    case .paste: result = await insert(text, h.target, h.copyOnly)
    }
    switch result {
    case .inserted: done(h, short, bad: short != nil)
    case .copied(let why): done(h, [why, "The text is copied: press ⌘V to paste it.", short].compactMap { $0 }.joined(separator: " "), bad: false, stays: h.copyOnly != nil)
    }
  }
  /// Takes the live words out of the field. A selection they replaced that cannot be put back for certain is copied instead.
  private func takeBack(_ writer: LiveWriter, _ h: Hold) async -> String? {
    guard let lost = await writer.undo(), case .copied(let why) = await insert(lost, h.target, "The text you had selected could not be put back.") else { return nil }
    return why + " It is copied: press ⌘V to paste it."
  }
  /// The end of a hold. Only the one being shown may change the panel; the message of an earlier one waits its turn.
  private func done(_ h: Hold, _ message: String?, bad: Bool, stays: Bool = false) {
    h.settled.open()
    if h.cancelled {  // its panel is gone; only a loss is worth coming back for
      if let message { if hold == nil { say(message, bad: bad, stays: stays) } else { later = message } }
      return
    }
    guard hold === h else { if let message { later = message }; return }
    hold = nil; watch?.invalidate(); keys.forgetEscape(); words = []; guess = []
    let all = [later, message].compactMap { $0 }.joined(separator: "\n")
    later = nil
    if all.isEmpty { string.mode = .idle; string.pluck(); show(.said("", bad: false)); hide(after: 0.45) } else { say(all, bad: bad, stays: stays) }
  }
  private func erase(_ id: String) { try? FileManager.default.removeItem(at: recordings.appending(path: id)); ids.removeAll { $0 == id } }

  // ---- the floating panel ----
  private func show(_ p: Phase) {
    if p != .hidden { hiding?.cancel(); windows[kind]!.appear(); windows[kind == .hold ? .free : .hold]!.leave() }
    if p == .listening { app.announce("Listening") }
    withAnimation(Theme.key) { phase = p }
    if p == .hidden { for w in windows.values { w.leave() } }
  }
  /// `stays`: until the user closes it, because nobody may be looking now.
  private func say(_ text: String, bad: Bool, stays: Bool = false) {
    string.mode = .idle; since = nil
    if stays { kind = .free }
    show(.said(text, bad: bad)); app.announce(text)
    if !stays { hide(after: text.count > 90 ? 7 : 4) }
  }
  func close() { if hold == nil { show(.hidden) } }
  private func hide(after s: Double) { hiding = Task { try? await Task.sleep(for: .seconds(s)); if !Task.isCancelled { show(.hidden) } } }
  var picture: NSView? { windows[kind]!.contentView }  // for the development pictures
}

extension Dictation.Kind {
  var key: String { switch self { case .hold: "dictationShortcut"; case .free: "dictationHandsFree"; case .mark: "markShortcut" } }
  var standard: Shortcut { switch self { case .hold: .standard; case .free: .handsFree; case .mark: .mark } }
}

struct Shortcut: Equatable {
  var key: UInt32, mods: UInt32  // Carbon codes
  static let standard = Shortcut(key: UInt32(kVK_Space), mods: UInt32(controlKey | optionKey))
  static let handsFree = Shortcut(key: UInt32(kVK_ANSI_D), mods: UInt32(controlKey | optionKey))
  /// Three modifiers: with two, M belongs to Zoom (⌃⌘M) or to VoiceOver (⌃⌥M).
  static let mark = Shortcut(key: UInt32(kVK_ANSI_M), mods: UInt32(controlKey | optionKey | cmdKey))
  init(key: UInt32, mods: UInt32) { self.key = key; self.mods = mods }
  init?(_ stored: String?) { let p = (stored ?? "").split(separator: " ").compactMap { UInt32($0) }; guard p.count == 2 else { return nil }; self.init(key: p[0], mods: p[1]) }
  /// Needs two of ⌃ ⌥ ⌘, or a function key.
  init?(_ e: NSEvent) {
    var m = 0
    if e.modifierFlags.contains(.command) { m |= cmdKey }; if e.modifierFlags.contains(.option) { m |= optionKey }
    if e.modifierFlags.contains(.control) { m |= controlKey }; if e.modifierFlags.contains(.shift) { m |= shiftKey }
    let f = e.specialKey.map { (NSEvent.SpecialKey.f1.rawValue...NSEvent.SpecialKey.f35.rawValue).contains($0.rawValue) } ?? false
    // One modifier alone belongs to other apps (⌘C, ⌃C) or types a character (⌥A).
    guard f || [cmdKey, optionKey, controlKey].filter({ m & $0 != 0 }).count >= 2, e.keyCode != UInt16(kVK_Escape) else { return nil }
    self.init(key: UInt32(e.keyCode), mods: UInt32(m))
  }
  var stored: String { "\(key) \(mods)" }
  var label: String {
    let m = Int(mods), signs = (m & controlKey != 0 ? "⌃" : "") + (m & optionKey != 0 ? "⌥" : "") + (m & shiftKey != 0 ? "⇧" : "") + (m & cmdKey != 0 ? "⌘" : "")
    let named = [kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                 kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13"]
    return signs + (named[Int(key)] ?? Keyboard.character(UInt16(key))?.uppercased() ?? "Key \(key)")
  }
  /// The system's own shortcuts win silently, so look for a clash first.
  var usedByMac: Bool {
    var list: Unmanaged<CFArray>?
    guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
    return all.contains { $0[kHISymbolicHotKeyEnabled as String] as? Bool == true && $0[kHISymbolicHotKeyCode as String] as? Int == Int(key) && $0[kHISymbolicHotKeyModifiers as String] as? Int == Int(mods) }
  }
}

/// Global shortcuts that report press and release and need no permission.
@MainActor final class HotKeys {
  var pressed: (Dictation.Kind) -> Void = { _ in }, released = {}, escaped = {}
  private var main = [Dictation.Kind: EventHotKeyRef](), escapes = [EventHotKeyRef](), handler: EventHandlerRef?
  private static let sign: OSType = 0x4541_5253  // EARS

  private func install() {
    guard handler == nil else { return }
    let kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
    InstallEventHandler(GetEventDispatcherTarget(), { _, event, me in
      var id = EventHotKeyID()
      GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
      let down = GetEventKind(event) == UInt32(kEventHotKeyPressed), number = id.id
      MainActor.assumeIsolated {
        let k = Unmanaged<HotKeys>.fromOpaque(me!).takeUnretainedValue()
        switch number {
        case 1: down ? k.pressed(.hold) : k.released()
        case 3: if down { k.pressed(.free) }
        case 4: if down { k.pressed(.mark) }
        default: if down { k.escaped() }
        }
      }
      return noErr
    }, kinds.count, kinds, Unmanaged.passUnretained(self).toOpaque(), &handler)
  }
  private func add(_ s: Shortcut, _ id: UInt32) -> EventHotKeyRef? {
    var ref: EventHotKeyRef?
    return RegisterEventHotKey(s.key, s.mods, EventHotKeyID(signature: Self.sign, id: id), GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &ref) == noErr ? ref : nil
  }
  func register(_ s: Shortcut, _ k: Dictation.Kind) -> Bool { install(); return add(s, k == .hold ? 1 : k == .free ? 3 : 4).map { main[k] = $0 } != nil }
  func unregister(_ k: Dictation.Kind) { if let m = main.removeValue(forKey: k) { UnregisterEventHotKey(m) } }
  func unregister() { for k in Dictation.Kind.allCases { unregister(k) }; forgetEscape() }
  /// Escape belongs to Earshot only while the shortcut is held.
  func watchEscape(_ s: Shortcut) { forgetEscape(); escapes = Set([0, s.mods]).compactMap { add(Shortcut(key: UInt32(kVK_Escape), mods: $0), 2) } }
  func forgetEscape() { for e in escapes { UnregisterEventHotKey(e) }; escapes = [] }
}

enum Keyboard {
  /// What a key types on the current Latin layout. With Persian or Arabic active this is the layout macOS uses for ⌘ keys.
  static func character(_ code: UInt16) -> String? {
    guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(), let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    var dead: UInt32 = 0, n = 0, out = [UniChar](repeating: 0, count: 4)
    let ok = data.withUnsafeBytes { UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &n, &out) }
    return ok == noErr && n > 0 ? String(utf16CodeUnits: out, count: n) : nil
  }
  static var v: UInt16 { (0..<50).first { character($0) == "v" } ?? UInt16(kVK_ANSI_V) }
  static func commandV(down: Bool) -> CGEvent? {
    let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: v, keyDown: down)
    e?.flags = .maskCommand
    return e
  }
}

enum Insertion {
  enum Result: Equatable { case inserted, copied(String) }

  /// One line, always: a line break would send a chat message. The space keeps the next dictation apart.
  static func oneLine(_ words: [Word], trailing: Bool = true) -> String {
    let t = plain(words).components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    return t.isEmpty || !trailing ? t : t + " "
  }

  @MainActor static func insert(_ text: String, into target: pid_t?, copyOnly: String?) async -> Result {
    let board = NSPasteboard.general
    func copied(_ why: String) -> Result { Clipboard.copy(text.trimmingCharacters(in: .whitespaces), to: board); return .copied(why) }
    /// What speaks against pressing ⌘V at this moment.
    func obstacle() -> String? {
      !AXIsProcessTrusted() ? "Earshot may not type into other apps yet." : IsSecureEventInputEnabled() ? "A password field is active."
        : target == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier != target ? "Another app came to the front." : nil
    }
    if let why = copyOnly ?? obstacle() { return copied(why) }
    // the shortcut's own modifiers must be up, or the app would see them together with ⌘V
    for _ in 0..<40 where !CGEventSource.flagsState(.combinedSessionState).intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand]).isEmpty { try? await Task.sleep(for: .milliseconds(25)) }
    guard let kept = await Clipboard.save(board) else { return copied("What was on the clipboard could not be set aside.") }
    // both took time: look again right before pressing
    if let why = obstacle() { return copied(why) }
    guard board.changeCount == kept.count, let down = Keyboard.commandV(down: true), let up = Keyboard.commandV(down: false) else { return copied("The text could not be typed.") }
    let mark = Clipboard.lend(text, to: board)
    down.post(tap: .cgSessionEventTap); up.post(tap: .cgSessionEventTap)
    return await Clipboard.settle(mark, kept, on: board) ? .inserted : .copied("Nothing took the text.")
  }
}

/// Lends the clipboard to a paste and gives it back.
enum Clipboard {
  struct Kept: Equatable { var items: [[NSPasteboard.PasteboardType: Data]], count: Int }
  static let quiet = ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType", "org.nspasteboard.AutoGeneratedType"].map { NSPasteboard.PasteboardType($0) }

  /// Everything on it, or nil if that is not possible in full: another app is slow to provide it, it is very large, it
  /// comes from another device, or a part cannot be read. Then it is better not to borrow the clipboard at all.
  @MainActor static func save(_ b: NSPasteboard, within seconds: Double = 0.4, bytes: Int = 50_000_000) async -> Kept? {
    final class Box: @unchecked Sendable { let lock = NSLock(); var over = false, kept: Kept? }
    if let r = restored, r.count == b.changeCount { return r }  // our own copy: no need to read it back
    let box = Box(), name = b.name.rawValue, count = b.changeCount
    // Reading waits for the app that owns the content, so never on the main thread; NSPasteboard warns about any other
    // thread, the Pasteboard Manager underneath it does not mind.
    Thread.detachNewThread {
      let items = read(name, bytes)
      box.lock.withLock { box.kept = items.map { Kept(items: $0, count: count) }; box.over = true }
    }
    let end = Date(timeIntervalSinceNow: seconds)
    while Date() < end { if box.lock.withLock({ box.over }) { break }; try? await Task.sleep(for: .milliseconds(5)) }
    return b.changeCount == count ? box.lock.withLock { box.kept } : nil
  }
  private nonisolated static func read(_ name: String, _ bytes: Int) -> [[NSPasteboard.PasteboardType: Data]]? {
    var ref: Pasteboard?, n = 0, size = 0, items = [[NSPasteboard.PasteboardType: Data]]()
    guard PasteboardCreate(name as CFString, &ref) == noErr, let p = ref else { return nil }
    PasteboardSynchronize(p)
    guard PasteboardGetItemCount(p, &n) == noErr else { return nil }
    for i in 0..<n {
      var id: PasteboardItemID?, list: CFArray?, types = [NSPasteboard.PasteboardType: Data]()
      guard PasteboardGetItemIdentifier(p, i + 1, &id) == noErr, let id, PasteboardCopyItemFlavors(p, id, &list) == noErr, let flavors = list as? [String] else { return nil }
      for f in flavors {
        var flags = PasteboardFlavorFlags(rawValue: 0), data: CFData?
        PasteboardGetItemFlavorFlags(p, id, f as CFString, &flags)
        if flags.contains(PasteboardFlavorFlags(rawValue: 1 << 8)) { continue }  // system translated: macOS makes it again from another type
        guard !["com.apple.is-remote-clipboard", "com.apple.pasteboard.promised"].contains(where: f.hasPrefix), PasteboardCopyItemFlavorData(p, id, f as CFString, &data) == noErr, let d = data as Data? else { return nil }
        types[.init(f)] = d; size += d.count
        if size > bytes { return nil }
      }
      items.append(types)
    }
    return items
  }
  /// Only for this Mac: without that, Universal Clipboard could offer the text on the user's other devices.
  private static func clear(_ b: NSPasteboard) { b.prepareForNewContents(with: .currentHostOnly) }
  static func copy(_ text: String, to b: NSPasteboard) { clear(b); b.setString(text, forType: .string) }

  /// Tells when the text has been read.
  final class Mark: NSObject, NSPasteboardItemDataProvider {
    let text: String; var count = 0, read = false
    init(_ t: String) { text = t }
    func pasteboard(_ b: NSPasteboard?, item: NSPasteboardItem, provideDataForType t: NSPasteboard.PasteboardType) { item.setString(text, forType: t); read = true }
  }
  static func lend(_ text: String, to b: NSPasteboard) -> Mark {
    let mark = Mark(text), item = NSPasteboardItem()
    item.setDataProvider(mark, forTypes: [.string])
    for t in quiet { item.setData(Data(), forType: t) }
    clear(b); b.writeObjects([item]); mark.count = b.changeCount
    return mark
  }
  /// After ⌘V: gives the clipboard back if the text was read. If nobody read it, the text stays there, so a slow app
  /// can only ever paste the text, never what was copied before. False then.
  @MainActor static func settle(_ mark: Mark, _ kept: Kept, on b: NSPasteboard, least: Double = 1, most: Double = 3) async -> Bool {
    let posted = Date()
    while Date().timeIntervalSince(posted) < (mark.read ? least : most) { try? await Task.sleep(for: .milliseconds(50)) }  // the reader may be a clipboard manager, not the app
    if mark.read { restore(kept, to: b, ifStill: mark.count); return true }
    copy(mark.text.trimmingCharacters(in: .whitespaces), to: b)  // even over something newer: it is the only copy of what was said
    return false
  }
  @MainActor private static var restored: Kept?
  /// Leaves the clipboard alone if anything else was copied meanwhile.
  @MainActor @discardableResult static func restore(_ kept: Kept, to b: NSPasteboard, ifStill count: Int) -> Bool {
    guard b.changeCount == count else { return false }
    clear(b)
    b.writeObjects(kept.items.map { types in let i = NSPasteboardItem(); for (t, d) in types { i.setData(d, forType: t) }; return i })
    restored = Kept(items: kept.items, count: b.changeCount)
    return true
  }
}

/// Floats over every space and full-screen app and never takes the keyboard. Only the hands-free one takes clicks, on its
/// card, without bringing Earshot to the front.
@MainActor final class DictationWindow: NSPanel {
  static let size = NSSize(width: 520, height: 250)
  private var leaving: Task<Void, Never>?
  private let motion: StringMotion
  init(_ d: Dictation, _ kind: Dictation.Kind) {
    motion = d.string
    super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    level = .statusBar; collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    isOpaque = false; backgroundColor = .clear; hasShadow = false; hidesOnDeactivate = false; isReleasedWhenClosed = false; animationBehavior = .none
    if kind == .hold { ignoresMouseEvents = true }  // otherwise left unset: then clicks beside the card go through
    contentView = Hosting(rootView: DictationView(d: d, mine: kind))
    motion.visible = false
  }
  private final class Hosting: NSHostingView<DictationView> { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  func appear() {
    leaving?.cancel()
    if !isVisible, let s = NSScreen.main { setFrameOrigin(NSPoint(x: s.visibleFrame.midX - Self.size.width / 2, y: s.visibleFrame.minY + 24)) }
    motion.visible = true
    if Launch.has("--check") { alphaValue = 0; ignoresMouseEvents = true }  // never in the way of whoever uses this Mac
    orderFrontRegardless()
  }
  func leave() {
    guard isVisible else { return }
    leaving?.cancel()
    leaving = Task { try? await Task.sleep(for: .seconds(0.4)); if !Task.isCancelled { orderOut(nil); if !NSApp.windows.contains(where: { $0 is DictationWindow && $0.isVisible }) { motion.visible = false } } }
  }
}

struct DictationView: View {
  @ObservedObject var d: Dictation
  let mine: Dictation.Kind
  @Environment(\.accessibilityReduceMotion) private var still
  var body: some View {
    let shown = d.phase != .hidden && d.kind == mine
    VStack { Spacer(minLength: 0); if shown { card.transition(still ? .opacity : .opacity.combined(with: .offset(y: 30)).combined(with: .scale(scale: 0.94, anchor: .bottom))) } }
      .padding(.horizontal, 30).padding(.bottom, 26).frame(width: DictationWindow.size.width, height: DictationWindow.size.height)
      .onAppear { d.string.still = still }.onChange(of: still) { d.string.still = still }
  }
  private var card: some View {
    let text = plain(d.words), guess = d.guess.first.map { gap(d.words.last, $0) + plain(d.guess) } ?? "", rtl = hasArabic(text + guess)
    return VStack(spacing: 0) {
      if case .said(let message, let bad) = d.phase, !message.isEmpty {
        Text(message).font(.ui(15, 500)).lineSpacing(3).foregroundStyle(bad ? Theme.danger.color : Theme.ink.color).multilineTextAlignment(.center).padding(.top, 16).padding(.horizontal, 24)
      } else if !(text + guess).isEmpty {
        (Text(text).foregroundStyle(Theme.ink.color) + Text(guess).foregroundStyle(Theme.muted.color))
          .font(.ui(17)).lineSpacing(4).multilineTextAlignment(rtl ? .trailing : .leading).frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
          .modifier(LastLines(height: mine == .free ? 72 : 47)).padding(.top, 16).padding(.horizontal, 24)
      }
      SoundString(motion: d.string, rings: false, clearing: 0).frame(height: 52)
        .overlay(alignment: .bottom) {
          Group { switch d.phase {
            case .starting: Text("Starting").foregroundStyle(Theme.muted.color)
            case .listening: if (text + guess).isEmpty { Text("Listening").foregroundStyle(Theme.muted.color) }
            case .finishing: Text("Finishing").foregroundStyle(Theme.muted.color)
            default: EmptyView()
          } }.font(.ui(12.5, 500)).offset(y: 6).transition(.opacity)
        }
        .padding(.bottom, mine == .free ? 4 : 14)
      if mine == .free { controls }
    }
    .frame(maxWidth: .infinity)
    .modifier(FloatingCard(radius: 26, dictating: true))
    .accessibilityElement(children: .contain)
  }
  @ViewBuilder private var controls: some View {
    HStack(spacing: 4) {
      if let from = d.since { Elapsed(from: from).font(.ui(14, 500, tabular: true)).padding(.leading, 12) }
      Spacer()
      switch d.phase {
      case .starting, .finishing: Button("Cancel") { d.cancel() }.buttonStyle(Pill())
      case .listening: Button("Cancel") { d.cancel() }.buttonStyle(Pill()); Button("Finish") { d.finish() }.buttonStyle(Pill(kind: .filled))
      case .said(let m, _) where !m.isEmpty: Button("OK") { d.close() }.buttonStyle(Pill(kind: .soft))
      default: EmptyView()
      }
    }
    .frame(height: 34).padding(.horizontal, 12).padding(.bottom, 12)
  }
}
/// As high as the text, up to a limit; then its last lines, the older ones fading out above.
struct LastLines: ViewModifier {
  let height: CGFloat
  func body(content: Content) -> some View {
    Bottom(height: height) { content }.clipped()
      .mask { LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .black, location: 0.3)], startPoint: .top, endPoint: .bottom).padding(-2) }
  }
  private struct Bottom: Layout {
    let height: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { let s = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil)); return CGSize(width: s.width, height: min(height, s.height)) }
    func placeSubviews(in r: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { subviews[0].place(at: CGPoint(x: r.minX, y: r.maxY), anchor: .bottomLeading, proposal: .init(width: r.width, height: nil)) }
  }
}

struct DictationSettings: View {
  @EnvironmentObject var app: AppModel
  @ObservedObject var dictation: Dictation
  var body: some View {
    // Scrolls only when it must, see NoEdgeEffect.
    ViewThatFits(in: .vertical) { content; ScrollView { content }.modifier(NoEdgeEffect()) }
      .task { while !Task.isCancelled { dictation.refresh(); try? await Task.sleep(for: .seconds(1)) } }  // notices the switch in System Settings
  }
  private var content: some View {
    let d = dictation
    return VStack(alignment: .leading, spacing: 22) {
        Text("Speak in any app, and your words appear at the cursor. They are not kept, and nothing presses Return for you.")
          .font(.ui(15)).lineSpacing(4).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true)
        row("Dictate into any app", "", show: false) {
          Toggle("Dictate into any app", isOn: Binding(get: { d.on }, set: { d.turn($0) })).labelsHidden().toggleStyle(Lever())
        }
        if d.on {
          ShortcutRow(dictation: d, kind: .hold, title: "Hold to talk", text: "Hold it while you speak, then let go. Escape cancels.")
          ShortcutRow(dictation: d, kind: .free, title: "Hands-free", text: "Press it to start and again to finish, for longer texts.")
          row("Language", "Persian also understands English words.", show: app.installed.contains { $0.langs.contains("fa") }) {
            Menu {
              ForEach(app.installed) { p in Picker(p.name, selection: Binding(get: { d.lang }, set: { d.lang = $0 })) { ForEach(p.langs, id: \.self) { Text(langName($0)).tag($0) } }.pickerStyle(.inline) }
            } label: { MenuFace(title: langName(d.lang)) }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pill(kind: .soft)).fixedSize()
          }
          if d.mic == .unasked { row("Microphone", "macOS will ask once to let Earshot hear you.") { Button("Allow") { d.askMicrophone() }.buttonStyle(Pill(kind: .filled)) } }
          if d.mic == .refused { row("Microphone", "Access is off. Turn on Earshot in the list that opens.") { Button("Open System Settings") { d.openMicSettings() }.buttonStyle(Pill(kind: .filled)) } }
          if d.mic == .fine { state("Microphone", true) }
          state("Typing into other apps", d.trusted)
          if !d.trusted {
            VStack(alignment: .leading, spacing: 10) {
              Text("Earshot needs Accessibility to write your words at the cursor. Until then, you paste them yourself. If it is already on in System Settings, that was for an earlier version: remove Earshot from the list there and allow it again.")
                .font(.ui(14)).lineSpacing(3.5).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true)
              HStack(spacing: 6) { Button("Allow…") { d.askTrust() }.buttonStyle(Pill(kind: .filled)); Button("Open System Settings") { d.openTrustSettings() }.buttonStyle(Pill()) }
            }
            .padding(.top, -12)
          }
        }
      }
      .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 24).animation(Theme.row, value: d.on).animation(Theme.row, value: d.trusted)
  }
  /// What macOS says now, whether good or bad.
  private func state(_ title: String, _ allowed: Bool) -> some View {
    HStack(spacing: 12) {
      Text(title).font(.ui(15.5, 600)); Spacer(minLength: 0)
      (allowed ? Icon.circleCheck : .circleExclamationPoint).label(allowed ? "Allowed" : "Not allowed").labelStyle(.tight)
        .font(.ui(14, 600)).foregroundStyle(allowed ? Theme.string.color : Theme.danger.color)
    }
    .accessibilityElement(children: .combine)
  }
  private func row(_ title: String, _ text: String, show: Bool = true, @ViewBuilder _ control: () -> some View) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) { Text(title).font(.ui(15.5, 600)); if show { Text(text).font(.ui(14)).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true) } }
      Spacer(minLength: 0); control()
    }
  }
}

/// A shortcut that can be changed, with what is wrong with it.
struct ShortcutRow: View {
  @ObservedObject var dictation: Dictation
  let kind: Dictation.Kind, title: String, text: String
  var body: some View {
    let label = dictation.shortcuts[kind]!.label, typing = dictation.typing == kind
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.ui(15.5, 600))
          Text(!typing ? text : dictation.refused ? "Hold two of Control, Option and Command with it." : "Press the new shortcut, or Escape.").font(.ui(14)).lineSpacing(3).foregroundStyle(Theme.muted.color).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        Button(typing ? "Type it" : label) { typing ? dictation.quiet() : dictation.listen(kind) }.buttonStyle(Pill(kind: .soft)).fixedSize().accessibilityLabel("\(title): \(label). Change")
      }
      if let t = dictation.trouble[kind] {
        Text(t).font(.ui(14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.primary.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
      }
    }
    .onDisappear { if dictation.typing == kind { dictation.quiet() } }
  }
}
