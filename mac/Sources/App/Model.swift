import SwiftUI
import Accessibility
import AVFoundation
import UniformTypeIdentifiers
import EarshotCore

struct Install { var done = 0, total = 1; var task: Task<Void, Never>?; var error: String?; var soft = false }
struct Notice: Identifiable {
  enum Priority: Int { case offer = -1, quiet, silence, language, missing, urgent, failure }
  let id = UUID()
  var text: String, bad = false
  var actions: [(String, @MainActor () -> Void)] = []
  var priority = Priority.quiet, side: Speaker?, file: String?, update = false  // `update`: news that can wait, so no sign in the menu bar
  var call: AudioApp?  // an offer to record this app's call
}
struct Toast: Identifiable { let id = UUID(); var text: String; var undo: (@MainActor () -> Void)? }
enum Panel: Hashable {
  case history, general, languages, ai, about, dictation, primer(call: Bool)
  /// The pages of Settings, in order.
  static let settings = [Panel.general, .dictation, .languages, .ai, .about]
}

@MainActor final class AppModel: ObservableObject {
  enum Mode { case idle, starting, live, paused, stopping, file }

  @Published private(set) var loaded = false
  @Published private(set) var packs = [Pack]()
  @Published private(set) var installs = [String: Install]()
  @Published private(set) var suggested = ""
  @Published private(set) var mode = Mode.idle { didSet { animateString(); bar.show(mode, progress: progress); tell(); if oldValue != mode { dictation.arm(recorded) } } }
  @Published private(set) var done = false
  @Published private(set) var progress = 0.0 { didSet { animateString(); bar.show(mode, progress: progress) } }
  @Published private(set) var behind = 0.0 { didSet { tell() } }
  @Published private(set) var startedAt: Date?  // now minus this is the recorded time: a pause moves it on
  @Published private(set) var pausedAt: Double?  // the recorded time at which a paused recording stands
  @Published private(set) var sessions = [Session]()  // the history; the open one lives in `page`
  @Published private(set) var unsaved = Set<UUID>()
  @Published private(set) var apps = [AudioApp]()
  @Published private(set) var notice: Notice?
  private var waiting = [Notice](), asked = Set<String>()
  private var pending = [Speaker: (file: String, language: String)]()
  private(set) var card: AttentionWindow?
  var now: () -> Double = { ProcessInfo.processInfo.systemUptime }
  private var lastSpeech = 0.0, remindAt = 0.0
  @Published private(set) var toast: Toast?
  @Published private(set) var panel: Panel?
  enum Look: String, CaseIterable {
    case system, light, dark
    /// nil follows macOS.
    @MainActor func apply() { NSApp.appearance = self == .system ? nil : NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
  }
  @Published var look: Look { didSet { prefs.set(look.rawValue, forKey: "look"); look.apply() } }
  private var settingsPage = Panel.general
  @Published private(set) var run = 0  // counts recordings and files, so a press can tell which one it was meant for
  @Published var renaming: UUID?
  @Published var deleting: Session?  // waits for the user to confirm
  var stopLimit = 45.0
  @Published var importing = false
  @Published private(set) var exporting = false
  @Published var lang: String { didSet { prefs.set(lang, forKey: "lang") } }
  /// AI apps may read transcripts, see MCP.swift.
  @Published var shared: Bool { didSet { prefs.set(shared, forKey: MCP.switchKey) } }
  /// Ask when a call begins in another app. Off: nothing watches for calls.
  @Published var offers: Bool { didSet { prefs.set(offers, forKey: "offerCalls"); watchCalls() } }
  @Published private(set) var never: [String: String] { didSet { prefs.set(never, forKey: "neverOffer") } }  // bundle ID and name
  @Published private(set) var calls = [AudioApp]()  // running now, the newest last; those that began during a recording are left out
  private var ringing: AudioApp? { didSet { if ringing?.bundleID != oldValue?.bundleID { spoken = false } } }  // not answered yet
  private var watch: AnyObject?, offering: Task<Void, Never>?, spoken = false, accepted: AudioApp?, menus = 0, tokens = [NSObjectProtocol]()
  private var cardUp = false
  var offerTime = 30.0
  var pointer: () -> NSPoint = { NSEvent.mouseLocation }
  var showWindow = {}  // set by the window
  @Published var startMuted: Bool { didSet { prefs.set(startMuted, forKey: "startMuted") } }
  @Published private(set) var muted = false { didSet { bar.muted = muted; string.muted = muted } }
  var canMute: Bool { (mode == .starting || recorded) && page.session?.kind == .call }
  /// There is a recording that can be stopped, paused or not.
  var recorded: Bool { mode == .live || mode == .paused }
  var micCommand: String { (mode == .idle ? startMuted : muted) ? "Unmute My Microphone" : "Mute My Microphone" }
  func toggleMic() {
    if mode == .idle, callApp != nil { startMuted.toggle(); return }
    guard canMute else { return }
    muted.toggle()
    if muted, mode == .starting, recording == nil, var s = page.session {
      // The core has no handle yet. Discard that start, including any sound already captured.
      recordTask?.cancel()
      s.id = UUID(); page.session = s
      recordTask = Task { await open(s, call: true) }
    } else { recording?.mute(muted) }
    if muted { string.level(.me, 0); bar.level(.me, 0) }
  }
  /// nil: microphone only. "": all sound on this Mac. Otherwise the bundle ID of an app in a call.
  @Published var callApp: String? { didSet { prefs.set(callApp ?? "-", forKey: "source") } }

  let page = Page(), player = Player(), string = StringMotion(), bar = Bar()
  let core: any SpeechCore, prefs: UserDefaults, isFake: Bool
  private let store: Store?
  private(set) lazy var updates = Updates(self)
  private(set) lazy var dictation = Dictation(app: self)
  let root: URL
  private var unread = [URL]()  // transcripts that are there but cannot be read
  private var lag = 0.0  // the last .behind of this recording, exactly
  private var before: Session?  // what was open, to go back to when a recording or file yields nothing
  /// The transcript on disk while its sound is read again. It is replaced only by a complete new text.
  private var old: Session?
  private var recordTask: Task<Void, Never>?, stopTask: Task<Void, Never>?
  /// Resume was pressed and the devices are opening: until they are, the window says Paused, and Pause calls it off.
  @Published private(set) var resuming = false { didSet { bar.resuming = resuming } }
  /// A pause is being finished: no Resume until it is whole.
  @Published private(set) var pausing = false
  private var era = 0, opening = 0  // which recording, and which Resume, a late answer belongs to
  private var offered: RecordingFiles?, declined = Set<String>()
  private var recording: (any Recording)?, fileTask: Task<Void, Never>?, saveTask: Task<Void, Never>?, toastTask: Task<Void, Never>?
  private var toastGone: (() -> Void)?
  private var leaving = Set<UUID>() { didSet { tell() } }  // deleted, but their files wait until the undo is gone
  private var statusFile: Int32 = -1
  private var discarding = 0  // cancelled starts whose devices are still closing

  init(core: any SpeechCore, root: URL, prefs: UserDefaults, isFake: Bool) {
    self.core = core; self.root = root; self.prefs = prefs; self.isFake = isFake
    store = try? Store(root: root)
    lang = prefs.string(forKey: "lang") ?? "auto"
    startMuted = prefs.bool(forKey: "startMuted")
    shared = prefs.bool(forKey: MCP.switchKey)
    offers = prefs.bool(forKey: "offerCalls"); never = prefs.dictionary(forKey: "neverOffer") as? [String: String] ?? [:]
    look = prefs.string(forKey: "look").flatMap(Look.init) ?? .system
    let source = prefs.string(forKey: "source") ?? "-"
    callApp = source == "-" ? nil : source
    if let store { sessions = store.load { unread.append($0) } } else { unread = [root] }
    page.setMark = { [weak self] t, on in if let self, let id = self.page.session?.id { self.setMark(id, t, on) } }
    bar.checkSilence = { [weak self] in self?.checkSilence() }
  }

  var installed: [Pack] { packs.filter(\.installed) }
  var ready: Bool { packs.contains(where: \.installed) }
  /// The language offered while none is installed; one being downloaded takes the suggestion's place.
  var offer: Pack? {
    guard loaded, !ready, mode == .idle else { return nil }
    let file = installs.first { $0.value.task != nil }?.key ?? suggested
    return packs.first { $0.file == file } ?? packs.first
  }
  @Published private(set) var justMarked = false
  private var marking: Task<Void, Never>?
  var recordingNow: Bool { recorded || mode == .starting || mode == .stopping }
  var appName: String { callApp == "" ? "All sound" : callApp.flatMap { id in apps.first { $0.bundleID == id }?.name ?? AppIcon.name(id) } ?? "Microphone" }

  func start() async {
    if look != .system { look.apply() }
    suggested = core.suggestedPack()
    await refreshPacks()
    loaded = true
    dictation.start()
    apps = await core.audioApps()
    await offerUnfinished()
    if let first = unread.first, notice == nil {
      say("Some transcripts could not be read, so they are missing from the list. Nothing was deleted.", bad: true, [("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([first]) })])
    }
    updates.schedule()
    for (name, step) in [(NSMenu.didBeginTrackingNotification, 1), (NSMenu.didEndTrackingNotification, -1)] {
      tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { if let self { self.menus = max(0, self.menus + step) } } })
    }
    if offers { watchCalls() }
  }

  // ---- calls in other apps ----
  private func watchCalls() {
    watch = nil; calls = []; ringing = nil; withdraw { $0.call != nil }
    if offers { watch = core.watchCalls { [weak self] in self?.heard($0) } }
  }
  private func heard(_ e: CallWatch.Event) {
    guard offers else { return }
    switch e {
    case .began(let a):
      guard never[a.bundleID] == nil, !recordingNow else { return }
      calls.removeAll { $0.bundleID == a.bundleID }; calls.append(a); ringing = a
      offering?.cancel()
      offering = Task { await offerCall() }
    case .ended(let a): gone(a.bundleID)
    }
  }
  private func gone(_ id: String) {
    calls.removeAll { $0.bundleID == id }
    if ringing?.bundleID == id { ringing = nil }
    withdraw { $0.call?.bundleID == id }
  }
  /// Asks as soon as nothing else is going on, and takes silence for "not now". Any warning goes first.
  private func offerCall() async {
    var left = offerTime
    while !Task.isCancelled, let a = ringing {
      if notice?.call?.bundleID == a.bundleID {
        if dictation.busy { withdraw { $0.call != nil }; continue }  // back after it, if the call goes on
        if menus == 0, !(cardUp && card?.frame.contains(pointer()) == true) { left -= 0.25 }
        if left <= 0 { return closeNotice() }
      } else if mode == .idle, ready, !dictation.busy, notice.map({ $0.call != nil || $0.priority == .quiet && !$0.bad }) != false {
        left = offerTime
        let maybe = CallWatch.browsers.contains(a.bundleID) ? "may be" : "is"
        var n = Notice(text: "\(a.name) \(maybe) in a call. Record it?" + (a.bundleID == CallWatch.faceTime ? "\nAll sound on your Mac will be recorded." : ""), priority: .offer)
        n.call = a
        n.actions = [("Record", { [weak self] in self?.recordCall(a) }), ("Not Now", { [weak self] in if self?.notice?.call == a { self?.closeNotice() } }), ("Never for This App", { [weak self] in self?.never[a.bundleID] = a.name; self?.gone(a.bundleID) })]
        if let current = notice, current.call == nil { waiting.append(current) }
        present(n)
      }
      try? await Task.sleep(for: .milliseconds(250))
    }
  }
  /// From the card or the menu bar: the normal Record with this app as the source, if its call still runs.
  func recordCall(_ a: AudioApp) {
    guard mode == .idle, ready else { return }
    let on = calls.contains { $0.bundleID == a.bundleID } && core.inCall(a.bundleID)
    if ringing?.bundleID == a.bundleID { ringing = nil }
    withdraw { $0.call?.bundleID == a.bundleID }
    guard on else { gone(a.bundleID); return say(Self.over(a)) }
    callApp = a.bundleID == CallWatch.faceTime ? "" : a.bundleID  // FaceTime's sound comes from a part of macOS that belongs to no app
    if !prefs.bool(forKey: "primedCall"), !startMuted { showWindow() }  // the explanation is shown there
    Task { await record(); if case .primer = panel { accepted = a } }
  }
  private static func over(_ a: AudioApp) -> String { "The call in \(a.name) is over, so nothing is recorded." }
  func askAgain(_ id: String) { never[id] = nil }
  /// Once, after a call was recorded: until then nobody knows what it would be good for.
  private func hint() {
    guard !offers, notice == nil, !prefs.bool(forKey: "offerHint") else { return }
    prefs.set(true, forKey: "offerHint")
    say("Earshot can ask when a call starts.", update: true, [("Turn On", { [weak self] in self?.offers = true })])
  }

  // ---- marks ----
  /// This moment is important: one press, from the window, the menu bar or the shortcut. In a pause it is the point of the pause.
  func mark() {
    guard recorded, let id = page.session?.id else { return }
    let t = pausedAt ?? startedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0
    if page.session?.marks?.contains(where: { abs($0 - t) < 1 }) != true { setMark(id, t, true) }  // a second press right away is the same moment
    // Seen, never heard: a sound could end up in the recording.
    justMarked = true; bar.flag()
    let shown = !NSApp.isActive && !bar.alert
    if shown { if card == nil { card = AttentionWindow() }; card?.show(Notice(text: "Marked at \(clock(t))."), self) { [weak self] in self?.card?.orderOut(nil) } }
    marking?.cancel()
    marking = Task { try? await Task.sleep(for: .seconds(1.6)); if !Task.isCancelled { justMarked = false; if !bar.alert { card?.orderOut(nil) } } }
    announce("Marked.")
  }
  func setMark(_ id: UUID, _ t: Double, _ on: Bool) {
    change(id) { s in
      let all = ((s.marks ?? []).filter { $0 != t } + (on ? [t] : [])).sorted()
      s.marks = all.isEmpty ? nil : all
    }
  }

  // ---- messages ----
  static func explain(_ e: Error) -> String {
    switch e as? CoreError {
    case .offline: "No connection. Connect to the internet for this one download, then try again."
    case .http: "The download server did not answer properly. Try again in a few minutes."
    case .integrity: "The download arrived damaged, so it was discarded. Try again."
    case .diskFull: "Not enough space on this Mac. Free some space, then try again."
    case .aborted: "Download cancelled."
    case .noPack: "No downloaded language fits. Open Settings, then Languages, and download one."
    case .micDenied: "Microphone access is off. In System Settings, open Privacy & Security, then Microphone, and turn on Earshot."
    case .systemAudioDenied: "Earshot may not hear other apps yet. In System Settings, open Privacy & Security, then Screen & System Audio Recording, and turn on Earshot under System Audio Recording Only."
    case .micMissing: "No microphone found. Connect one, then press Record."
    case .decode: "This file could not be read as audio. Try another format, such as MP3, M4A or WAV."
    case .engine(let m): "Something went wrong: \(m)"
    case nil: "Something went wrong: \(e.localizedDescription)"
    }
  }
  func say(_ text: String, bad: Bool = false, priority: Notice.Priority = .quiet, side: Speaker? = nil, file: String? = nil, update: Bool = false,
           _ actions: [(String, @MainActor () -> Void)] = []) {
    var n = Notice(text: text, bad: bad, priority: priority, side: side, file: file, update: update)
    let id = n.id
    n.actions = actions.map { title, act in (title, { [weak self] in
      guard let self, self.notice?.id == id else { return }
      self.dismissNotice(); act()
    }) }
    if let current = notice, current.call != nil {  // it comes back once the warning is gone
      if priority == .quiet, !bad { if !waiting.contains(where: { $0.text == text }) { waiting.append(n) }; return }
    } else if let current = notice {
      guard current.text != text, !waiting.contains(where: { $0.text == text }) else { return }
      if priority.rawValue <= current.priority.rawValue, current.priority != .quiet {
        if priority != .quiet { waiting.append(n) }
        return
      }
      if current.priority != .quiet { waiting.insert(current, at: 0) }
    }
    present(n)
  }
  private func present(_ n: Notice?) {
    withAnimation(Theme.row) { notice = n }
    let up = n != nil && n?.priority != .quiet && !(NSApp.isActive && string.visible), attention = up && n?.call == nil
    cardUp = up
    if up {
      if attention, !bar.alert, !NSApp.isActive, !isFake { NSApp.requestUserAttention(.informationalRequest) }
      if card == nil { card = AttentionWindow() }
      card?.show(n!, self) { [weak self] in self?.closeNotice() }
    } else { card?.orderOut(nil) }
    bar.alert = attention
    bar.unread = !up && n != nil && !string.visible && n?.update != true
    if let n, !n.update, n.call == nil || !spoken { announce(n.text); if n.call != nil { spoken = true } }
  }
  func looked() {
    guard NSApp.isActive, string.visible else { return }
    bar.alert = false; bar.unread = false; cardUp = false; card?.orderOut(nil)
  }
  func dismissNotice() {
    let next = waiting.indices.max { waiting[$0].priority.rawValue < waiting[$1].priority.rawValue }
    present(next.map { waiting.remove(at: $0) })
    if notice == nil { updates.offer() }
  }
  private func withdraw(_ match: (Notice) -> Bool) {
    waiting.removeAll(where: match)
    if let n = notice, match(n) { dismissNotice() }
  }
  func closeNotice() {
    if notice?.call == nil, let f = offered { declined.insert(f.me.path); offered = nil }
    if notice?.call != nil { ringing = nil }
    if notice?.priority == .silence { asked.insert("silence") }
    if let n = notice, n.priority == .urgent { asked.insert(n.text) }
    if let side = notice?.side { pending[side] = nil }
    dismissNotice()
  }
  private var stopAction: (String, @MainActor () -> Void) {
    ("Stop Recording", { [weak self] in if self?.recorded == true { self?.stopPressed() } })
  }
  private func spoken(_ word: Word) -> Bool { word.text.contains { !$0.isWhitespace } }
  private func speech(_ side: Speaker) {
    guard mode == .live, !muted || side == .others else { return }
    lastSpeech = now(); remindAt = lastSpeech + 300
    withdraw { $0.priority == .silence }
  }
  func checkSilence() {
    guard mode == .live, now() >= remindAt, !asked.contains("silence") else { return }
    remindAt = .infinity
    let minutes = Int((now() - lastSpeech) / 60)
    say("Still recording. Nobody has spoken for \(minutes) minutes.", priority: .silence, [
      stopAction, ("Keep Recording", { [weak self] in guard let self else { return }; self.remindAt = self.now() + 900 })])
  }
  private func suggest(_ side: Speaker, _ language: String, _ file: String) {
    guard recorded, let s = page.session, let current = s.lang(side), current != language,
          let pack = packs.first(where: { $0.file == file }), asked.insert("\(side)-\(language)").inserted else { return }
    let english = Locale(identifier: "en")
    let name = english.localizedString(forIdentifier: language) ?? langName(language)
    let was = english.localizedString(forIdentifier: current) ?? langName(current)
    let who = s.kind != .call ? "This sounds like" : side == .others ? "The others seem to speak" : "You seem to speak"
    let action = pack.installed ? "Switch to \(name)" : "Download \(megabytes(pack.bytes))"
    say("\(who) \(name), but \(was) is being written.", priority: .language, side: side, file: file, [
      (action, { [weak self] in
        guard let self, self.recorded else { return }
        self.pending[side] = (file, language)
        if self.installed.contains(where: { $0.file == file }) { self.switchLanguage(file) } else { self.install(file) }
      }),
      ("Keep \(was)", { [weak self] in self?.pending[side] = nil })])
  }
  private func switchLanguage(_ file: String) {
    withdraw { $0.priority == .missing && $0.file == file }
    for (side, choice) in pending where choice.file == file && recorded {
      pending[side] = nil
      recording?.write(side, in: choice.language)
    }
  }
  /// For VoiceOver: these messages appear without the focus moving to them.
  func announce(_ text: String) { if isFake { return }; AccessibilityNotification.Announcement(text).post() }
  private func fail(_ e: Error, recording: Bool = false, paused: Bool = false) {
    let page: String? = switch e as? CoreError { case .micDenied: "Privacy_Microphone"; case .systemAudioDenied: "Privacy_ScreenCapture"; default: nil }
    var text = Self.explain(e)
    if paused {
      withdraw { $0.text.hasPrefix(Self.stillPaused) }  // the reason may be another one now
      if case .engine(let m) = e as? CoreError { text = m }
      text = Self.stillPaused + text.replacingOccurrences(of: "then press Record", with: "then resume")
      if self.page.session?.kind == .call, [.micMissing, .micDenied].contains(e as? CoreError) { text += " To record only the call, mute your microphone, then resume." }
    }
    say(text, bad: true, priority: recording ? .failure : .quiet, page.map { p in [("Open System Settings", { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p)")!) })] } ?? [])
  }
  private static let stillPaused = "Still paused. "
  /// An undo stays until used or dismissed; plain messages leave by themselves.
  func toast(_ text: String, undo: (@MainActor () -> Void)? = nil, gone: (() -> Void)? = nil) {
    // a plain message must not end an undo; a second deletion joins the first
    if let now = toast, let first = now.undo {
      guard let undo else { return say(text) }
      let end = toastGone
      toastGone = { end?(); gone?() }
      withAnimation(Theme.row) { toast = Toast(text: "Transcripts deleted.", undo: { first(); undo() }) }
      return announce(text)
    }
    toastTask?.cancel(); toastGone?(); toastGone = gone
    announce(text)
    withAnimation(Theme.row) { toast = Toast(text: text, undo: undo.map { f in { [weak self] in self?.toastGone = nil; self?.dismissToast(); f() } }) }
    if undo == nil { toastTask = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { dismissToast() } } }
  }
  func dismissToast() { toastGone?(); toastGone = nil; withAnimation(Theme.row) { toast = nil } }
  func open(_ p: Panel?) { guard deleting == nil else { return }; panel = p; accepted = nil; if let p, Panel.settings.contains(p) { settingsPage = p } }
  /// Settings, at the page seen last.
  func openSettings() { open(settingsPage) }

  // ---- languages ----
  private func refreshPacks() async {
    packs = await core.packs()
    if lang != "auto", !installed.contains(where: { $0.langs.contains(lang) }) { lang = "auto" }
  }
  func install(_ file: String) {
    guard installs[file]?.task == nil, let pack = packs.first(where: { $0.file == file }) else { return }
    let first = !ready
    var entry = Install(total: max(1, pack.bytes))
    entry.task = Task {
      do {
        try await core.install(file) { done, total in Task { @MainActor in
          guard self.installs[file]?.task != nil else { return }
          self.installs[file]?.done = done; self.installs[file]?.total = max(1, total); self.animateString()
        } }
        let list = await core.packs()
        withAnimation(Theme.key) { installs[file] = nil; packs = list }
        if first { lang = pack.langs.count == 1 ? pack.langs[0] : "auto"; string.pluck() }
        switchLanguage(file)
        toast("\(pack.name) is ready.")
      } catch {
        if pending.values.contains(where: { $0.file == file }) {
          pending = pending.filter { $0.value.file != file }
          fail(error)
        }
        let soft = error as? CoreError == .aborted || error is CancellationError
        withAnimation(Theme.key) { installs[file] = Install(error: soft ? Self.explain(CoreError.aborted) : Self.explain(error), soft: soft) }
      }
      animateString()
    }
    withAnimation(Theme.key) { installs[file] = entry }
    animateString()
  }
  func cancelInstall(_ file: String) { installs[file]?.task?.cancel() }
  /// A recording or dictation is using this language now.
  func inUse(_ p: Pack) -> Bool {
    let s = page.session
    return (mode != .idle && (lang == "auto" || [lang, s?.lang, s?.langOthers].contains { $0.map(p.langs.contains) == true })) || (dictation.busy && p.langs.contains(dictation.lang))
  }
  func remove(_ file: String) {
    Task {
      do { try await core.remove(file) } catch { installs[file] = Install(error: Self.explain(error)) }
      let list = await core.packs()
      withAnimation(Theme.row) { packs = list }
      await refreshPacks()
    }
  }

  /// For the MCP server: what the files do not say. A private recording is not mentioned.
  private func tell() {
    var s = Status(deleted: Array(leaving))
    if recorded || mode == .stopping, let p = page.session, p.isPrivate != true {
      s.recording = .init(id: p.id, state: mode == .live ? "running" : mode == .paused ? "paused" : "being finished",
                          at: pausedAt ?? startedAt.map { Date().timeIntervalSince($0) } ?? 0, since: mode == .live ? startedAt : nil, behind: behind)
    }
    s.write(root, &statusFile)
  }

  // ---- the string shows what the app is doing ----
  private func animateString() {
    string.mode = switch mode {
    case .live: .live(call: page.session?.kind == .call)
    case .paused: .idle
    case .starting, .stopping: .busy
    case .file: .progress(progress)
    case .idle: if let o = offer, let i = installs[o.file], i.task != nil { .progress(Double(i.done) / Double(i.total)) } else { .idle }
    }
  }

  // ---- recording ----
  func refreshApps() { Task { let list = await core.audioApps(); if list != apps { apps = list } } }
  func press() {
    switch mode {
    case .idle: Task { await record() }
    case .live, .starting: stopPressed()
    case .paused: resume()
    case .file: fileTask?.cancel()
    default: break
    }
  }
  /// Stop, Cancel or Finish from a button or a menu: for the recording there is now, not for a later one.
  func stopPressed() { recording?.hold(); let mine = run; Task { if run == mine { await stop() } } }
  func record() async {
    guard mode == .idle, ready else { return }
    let call = callApp != nil
    // say what macOS is about to ask, and why, before it asks
    if !(call && startMuted), !prefs.bool(forKey: call ? "primedCall" : "primedMic") {
      if call || isFake || AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { return open(.primer(call: call)) }
    }
    player.pause()
    let s = Session(kind: call ? .call : .dictation, app: callApp == "" ? "all apps" : call ? appName : nil, lang: lang == "auto" ? nil : lang)
    muted = call && startMuted
    begin(s, .starting)
    let task = Task { await open(s, call: call) }
    recordTask = task
    await task.value
  }
  private func open(_ s: Session, call: Bool) async {
    guard !Task.isCancelled, page.session?.id == s.id else { return }
    prefs.removeObject(forKey: "dictationStarting")  // two new folders could not be told apart
    do {
      _ = try await core.record(callApp.map { .call(apps: $0.isEmpty ? [] : [$0], muted: muted) } ?? .microphone, lang: lang) { e in
        DispatchQueue.main.async { MainActor.assumeIsolated { self.on(e, s.id) } }
      }
    } catch {
      // also after .started: nothing is being recorded then
      guard page.session?.id == s.id, mode == .starting || recorded else { return }
      recording = nil; drop(); fail(error, recording: true)
    }
  }
  /// Comes before anything is captured, so that Mute and Stop reach the recording however long its start takes.
  private func opened(_ r: any Recording, _ id: UUID) {
    // cancelled while macOS was asking: end it as soon as it can be ended
    guard mode == .starting, page.session?.id == id else { Task { await discard(r) }; return }
    recording = r; page.session?.recording = r.id
    if canMute { r.mute(muted) }
  }
  private func discard(_ r: any Recording) async {
    discarding += 1; defer { discarding -= 1 }
    _ = try? await r.stop()
    try? FileManager.default.removeItem(at: root.appending(path: "Recordings/\(r.id.uuidString)"))
  }
  func primed(call: Bool) {
    let a = accepted  // offered, and the explanation came first
    prefs.set(true, forKey: "primedMic"); if call { prefs.set(true, forKey: "primedCall") }
    open(nil)
    if let a, !core.inCall(a.bundleID) { gone(a.bundleID); return say(Self.over(a)) }
    Task { await record() }
  }
  /// Closes the microphone and the call's sound until Resume. The cut is made here, before anything says "Paused"; then
  /// the pause always runs whole: the last words, the line in the transcript, the save. Resume waits for that.
  /// Pressed while Resume is still opening the devices, it calls that opening off.
  func pause() {
    guard let r = recording, mode == .live || resuming else { return }
    r.hold()
    opening += 1; resuming = false; pausing = true
    if mode == .live {
      pausedAt = startedAt.map { Date().timeIntervalSince($0) } ?? 0
      withAnimation(Theme.key) { mode = .paused }
      withdraw { $0.priority == .silence }
      for sp in Speaker.allCases { string.level(sp, 0); bar.level(sp, 0) }
      announce("Recording paused.")
    }
    let mine = era
    Task {
      let files = try? await r.pause()
      await events()
      guard era == mine else { return }
      pausing = false
      guard mode == .paused, var s = page.session, let files else { return }
      page.guess.partial = [:]
      s.marks = s.marks?.map { $0 == pausedAt ? files.duration : $0 }.sorted()  // marked before the pause knew its exact time
      pausedAt = files.duration
      s.files = files; s.missing = lag > 0 ? lag : nil
      if s.pauses?.last != files.duration { s.pauses = (s.pauses ?? []) + [files.duration] }
      page.session = s
      keep(s)
    }
  }
  /// Goes on in the same transcript. If the devices cannot be opened, it stays paused and says why.
  func resume() {
    guard mode == .paused, !pausing, !resuming, let r = recording else { return }
    resuming = true; opening += 1
    // The opening belongs to the cut there is at this press: after a later one it opens nothing.
    let mine = era, this = opening, cut = r.cut
    Task {
      do { try await r.resume(cut) } catch {
        guard era == mine, opening == this else { return }  // a later Pause called it off, and is in charge
        resuming = false
        if mode == .paused, !(error is CancellationError) { fail(error, recording: true, paused: true) }
        return
      }
      guard era == mine, opening == this, mode == .paused else { return }
      // It records from now: say so before anything that takes time.
      startedAt = Date(timeIntervalSinceNow: -(pausedAt ?? 0)); pausedAt = nil
      lastSpeech = now(); remindAt = lastSpeech + 300
      withAnimation(Theme.key) { mode = .live }
      resuming = false
      withdraw { $0.text.hasPrefix(Self.stillPaused) }
      // its sound is unfinished again: after a crash it is offered
      if var s = page.session { s.files = nil; s.missing = nil; page.session = s; keep(s) }
      announce("Recording again.")
    }
  }
  /// Before the question whether to quit: a Resume that is still opening the devices is called off, so that "paused" is true.
  func askedToQuit() { if resuming { pause() } }
  /// No step of an earlier recording, or of this one once it ends, may do anything more.
  private func endTurns() { era += 1; opening += 1; pausing = false; resuming = false }
  /// The end is cut at the press, here: what is said while the rest gets its turn is not recorded.
  func stop() async {
    recording?.hold()
    // Still starting: nothing was shown as recorded, so this cancels. It must work even if the call's sound never comes.
    // The next recording may begin while this one is still closing.
    if mode == .starting {
      let r = recording
      recordTask?.cancel(); recording = nil; drop()
      if let r { await discard(r) }
      return
    }
    let task = stopTask ?? Task { await end() }
    stopTask = task
    await task.value
  }
  private func end() async {
    defer { stopTask = nil }  // together with the mode: a later recording must never find this one's stop
    guard recorded, let recording else { return }
    endTurns()
    withAnimation(Theme.key) { mode = .stopping }
    pending = [:]; withdraw { $0.priority != .failure && $0.priority != .quiet }
    // Give the core its device and recognition deadlines first. Never wait indefinitely
    // for a driver or decoder that did not respond to cancellation.
    var result: Result<RecordingFiles, Error>?
    await atMost(stopLimit) {
      do { result = .success(try await recording.stop()) } catch { result = .failure(error) }
    }
    var incomplete = false
    if case .success(let files) = result { page.session?.files = files }
    else {
      let dir = root.appending(path: "Recordings/\(recording.id.uuidString)")
      let me = dir.appending(path: "me.caf"), other = dir.appending(path: "others.caf")
      if FileManager.default.fileExists(atPath: me.path) {
        let duration = max(1, pausedAt ?? Date().timeIntervalSince(startedAt ?? Date()))
        let both = FileManager.default.fileExists(atPath: other.path)
        page.session?.files = RecordingFiles(me: me, others: both ? other : nil, duration: duration)
        incomplete = true
      }
      if case .failure(let error) = result { fail(error, recording: true) }
      else { say("Finishing took too long. The text may be incomplete.", bad: true, priority: .failure) }
    }
    await events()
    if incomplete { lag = max(1, lag) }
    page.session?.missing = lag > 0 && page.session?.files != nil ? lag : nil
    self.recording = nil
    finish()
    if page.session?.kind == .call, page.session?.files != nil { hint() }
  }

  /// Lets the events sent so far arrive.
  private func events() async { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
  private func begin(_ s: Session, _ m: Mode) {
    if m == .starting { ringing = nil }
    deleting = nil; updates.interrupt(); endTurns()
    waiting = []; asked = []; pending = [:]; offered = nil; present(nil)
    before = page.session; page.guess.partial = [:]
    withAnimation(Theme.sink) { page.session = s; page.live = true; pausedAt = nil; mode = m; done = false; run += 1; behind = 0; lag = 0; progress = 0 }
    player.open(nil)
  }
  private func finish() {
    page.guess.partial = [:]; page.live = false
    withAnimation(Theme.key) { mode = .idle; muted = false; done = true; startedAt = nil; pausedAt = nil; behind = 0 }
    if let s = page.session { keep(s); player.open(s); done = unsaved.isEmpty && s.missing == nil }
    for sp in Speaker.allCases { string.level(sp, 0) }
    string.pluck()
    updates.schedule(); updates.offer()
    Task { try? await Task.sleep(for: .seconds(1.5)); withAnimation(Theme.key) { done = false }; await offerUnfinished() }
  }
  private func drop() {
    endTurns()
    page.live = false; page.guess.partial = [:]
    withAnimation(Theme.sink) { page.session = before; mode = .idle; muted = false; startedAt = nil; pausedAt = nil }
    updates.schedule(); updates.offer()
    player.open(before)
    Task { await offerUnfinished() }
  }

  private func on(_ e: CoreEvent, _ id: UUID, as side: Speaker? = nil, share: (Double, Double) = (0, 1)) {
    switch e {
    case .opened(let r): return opened(r, id)
    case .leftOpen(let side): return leftOpen(side)  // true of this Mac, whichever recording is shown
    default: break
    }
    guard page.live, page.session?.id == id, (side != nil) == (mode == .file) else { return }
    switch e {
    case .started: if mode == .starting { lastSpeech = now(); remindAt = lastSpeech + 300; startedAt = Date(); withAnimation(Theme.key) { mode = .live }; if let s = page.session, s.isPrivate == true { keep(s) } }
    case .level(let sp, let v): if mode == .live, !muted || sp == .others { string.level(sp, v); bar.level(sp, v) }
    case .partial(let sp, let open, let tail):
      if open.contains(where: spoken) || tail.contains(where: spoken) { speech(sp) }
      page.guess.partial[side ?? sp] = (open, tail)
    case .commit(let sp, let words):
      if words.contains(where: spoken) { speech(sp) }
      edit(side ?? sp) { $0 += words }
    case .replace(let sp, let words): edit(side ?? sp) { $0 = words }
    case .reset(let sp): edit(side ?? sp) { $0 = [] }
    case .language(let sp, let l, _):
      if recorded, let current = page.session?.lang(sp), current != l {
        pending[sp] = nil; withdraw { $0.side == sp }
      }
      if (side ?? sp) == .me { page.session?.lang = l } else { page.session?.langOthers = l }
    case .missingPack(let l, let file):
      guard let p = packs.first(where: { $0.file == file }), !p.installed else { return }
      if recorded, !asked.insert("missing-\(file)").inserted { return }
      say("This sounds like \(langName(l)), which is not downloaded yet.", priority: recorded ? .missing : .quiet, file: file, [("Download \(megabytes(p.bytes))", { [weak self] in if self?.recorded != true { self?.open(.languages) }; self?.install(file) })])
    case .opened, .leftOpen: break
    case .progress(let p): progress = share.0 + p * (share.1 - share.0)
    case .behind(let s):
      lag = s; if abs(s - behind) >= 1 || s == 0 { behind = s }
      // the text of a pause was saved as incomplete, and now the rest has come
      if mode == .paused, !pausing, var p = page.session, p.files != nil, (p.missing != nil) != (s > 0) { p.missing = s > 0 ? s : nil; page.session = p; keep(p) }
    case .otherLanguage(let sp, let l, let file): suggest(sp, l, file)
    case .warning(let text, let urgent):
      if canMute, text.hasPrefix("Microphone access denied.") {
        muted = true; string.level(.me, 0); bar.level(.me, 0)
      }
      if urgent, asked.contains(text) { return }
      let quit = mode == .live && text.hasSuffix(" quit. Recording goes on.")
      say(text, priority: urgent || quit ? .urgent : .quiet, quit ? [stopAction] : [])
    }
  }
  func leftOpen(_ side: Speaker) {
    say(side == .me ? "The microphone did not close. Nothing it hears is kept, but only quitting Earshot is sure to turn it off." : "macOS did not close the sound of the other apps. Nothing of it is kept, but only quitting Earshot is sure to end it.", bad: true, priority: .urgent)
  }
  private func edit(_ sp: Speaker, _ change: (inout [Word]) -> Void) {
    guard var s = page.session else { return }
    if sp == .me { change(&s.me) } else { change(&s.others) }
    page.guess.partial[sp] = nil; page.session = s
    if old != nil { return }  // see `old`
    if saveTask == nil { saveTask = Task { try? await Task.sleep(for: .seconds(1)); saveTask = nil; if page.live, old == nil, let s = page.session, !s.isEmpty { keep(s) } } }
  }

  // ---- files ----
  static let fileTypes: [UTType] = [.audio, .movie, UTType(filenameExtension: "ogg"), UTType(filenameExtension: "opus"), UTType(filenameExtension: "mkv")].compactMap { $0 }
  func transcribe(_ url: URL) {
    guard mode == .idle else { return say("Finish the current transcription first, then open the file.") }
    guard ready else { return say("Download a language first, then open the file.") }
    deleting = nil; open(nil)
    begin(Session(kind: .file, title: url.lastPathComponent, lang: lang == "auto" ? nil : lang, files: RecordingFiles(me: url, others: nil, duration: 0)), .file)
    transcribeTracks([(url, .me, lang)], ended: "Transcription finished.")
  }
  private func transcribeTracks(_ tracks: [(URL, Speaker, String)], ended: String) {
    let id = page.session!.id
    fileTask = Task {
      do {
        for (i, t) in tracks.enumerated() {
          let share = (Double(i) / Double(tracks.count), Double(i + 1) / Double(tracks.count))
          _ = try await core.transcribe(t.0, lang: t.2) { e in DispatchQueue.main.async { MainActor.assumeIsolated { self.on(e, id, as: t.1, share: share) } } }
          try Task.checkCancellation()
        }
        await events()
        if let was = old, page.session?.isEmpty == true, !was.isEmpty { page.session = was; say("Nothing was recognized this time. The earlier text is kept.") } else if old != nil { toast(ended) } else { announce(ended) }  // a file shows its text and the tick
        old = nil; finish()
      } catch {
        let again = old != nil
        if let old { page.session = old }  // the text there was is better than half of the new one
        old = nil
        let cancelled = Task.isCancelled || error as? CoreError == .aborted || error is CancellationError
        let kept = page.session.map { !$0.isEmpty || $0.kind != .file } ?? false
        if cancelled { toast(again ? "Stopped. The earlier text is kept." : kept ? "Stopped. The text so far is kept." : "Transcription cancelled.") } else { fail(error) }
        if kept { finish() } else { drop() }
      }
      fileTask = nil
    }
  }

  // ---- a recording cut short by a crash ----
  func offerUnfinished() async {
    let found = await core.unfinished()
    // looked at only now: some may have been saved or erased meanwhile
    // A transcript saved in a pause names its sound up to there. If the recording went on and the app died before that
    // was saved again, the sound is longer than the transcript knows: then it is unfinished, whatever was saved.
    func whole(_ s: Session, _ f: RecordingFiles) -> Bool { s.files.map { $0.me.standardizedFileURL.path == f.me.standardizedFileURL.path && $0.duration >= f.duration - 0.5 } ?? false }
    let known = Set(found.filter { f in sessions.contains { whole($0, f) } }.map(\.me.standardizedFileURL.path))
    // a crash in a pause: its transcript was saved with all the sound there is, so nothing is unfinished
    for f in found where sessions.contains(where: { whole($0, f) && !unsaved.contains($0.id) }) { core.saved(f) }
    let left = found.filter { !known.contains($0.me.standardizedFileURL.path) && !declined.contains($0.me.path) && !dictation.owns($0.me) && FileManager.default.fileExists(atPath: $0.me.path) }
    guard let f = left.first, mode == .idle, notice == nil else { return }
    let folder = f.me.deletingLastPathComponent()
    let day = (try? f.me.resourceValues(forKeys: [.creationDateKey]))?.creationDate?.formatted(date: .abbreviated, time: .shortened)
    say("Earshot closed before a recording\(day.map { " on \($0)" } ?? "") was saved. Its \(clock(f.duration)) of audio is safe.", [
      ("Transcribe", { [weak self] in self?.recover(f) }),
      ("Discard", { [weak self] in throwAway(folder); self?.dismissNotice(); Task { await self?.offerUnfinished() } })])
    offered = f
  }
  func recover(_ f: RecordingFiles) {
    offered = nil
    guard mode == .idle else { return }
    guard ready else { return open(.languages) }
    let id = UUID(uuidString: f.me.deletingLastPathComponent().lastPathComponent)
    var s = sessions.first { id != nil && $0.recording == id } ?? Session(kind: f.others == nil ? .dictation : .call, recording: id)
    if let made = (try? f.me.resourceValues(forKeys: [.creationDateKey]))?.creationDate, !sessions.contains(where: { $0.id == s.id }) { s.at = made }
    s.files = f
    // If this fails: what was saved before the crash, marked, so that "Finish the text" can try again.
    var was = s
    was.missing = max(1, f.duration - max(s.me.last?.end ?? 0, s.others.last?.end ?? 0))
    again(s, f, ended: "Recording recovered.", else: was)
  }
  private func again(_ s: Session, _ f: RecordingFiles, ended: String, else was: Session) {
    var s = s
    s.me = []; s.others = []; s.missing = nil
    begin(s, .file)
    old = was
    transcribeTracks([(f.me, Speaker.me, s.lang ?? lang)] + (f.others.map { [($0, Speaker.others, s.lang(.others) ?? lang)] } ?? []), ended: ended)
  }
  /// Reads the saved sound of an incomplete transcript from the start and replaces the words of each side.
  func finishText() {
    guard mode == .idle, ready, let s = page.session, let f = s.files else { return }
    again(s, f, ended: "The text is complete.", else: s)
  }

  // ---- history ----
  private func keep(_ s: Session) {
    if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.insert(s, at: 0); sessions.sort { $0.at > $1.at } }
    save([s.id])
  }
  private func save(_ ids: Set<UUID>) {
    var failed = unsaved
    for id in ids.union(unsaved) {
      guard let s = sessions.first(where: { $0.id == id }) else { failed.remove(id); continue }
      do { guard let store else { throw CocoaError(.fileWriteUnknown) }; try store.save(s); failed.remove(id); if let f = s.files { core.saved(f) } } catch { failed.insert(id) }
    }
    if failed != unsaved { withAnimation(Theme.row) { unsaved = failed } }
  }
  func adopt(_ s: Session) { keep(s); show(s) }  // for the checks
  func retrySaving() { save([]) }
  func show(_ s: Session?) {
    guard mode == .idle else { return }
    withAnimation(Theme.sink) { page.session = s; page.live = false; page.guess.partial = [:] }
    player.open(s)
    if panel == .history { open(nil) }
  }
  func newRecording() {
    guard mode == .idle, !dictation.busy else { return }
    open(nil); show(nil)
  }
  func rename(_ id: UUID, _ name: String) {
    let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
    change(id) { $0.title = t.isEmpty ? nil : t }
  }
  func setPrivate(_ id: UUID, _ on: Bool) { change(id) { $0.isPrivate = on ? true : nil } }
  /// Of the open transcript, the text waiting behind a new reading, and the one in the list, whichever there are.
  private func change(_ id: UUID, _ edit: (inout Session) -> Void) {
    if page.session?.id == id { edit(&page.session!) }
    if old?.id == id { edit(&old!) }
    tell()
    if let i = sessions.firstIndex(where: { $0.id == id }) { var s = sessions[i]; edit(&s); if s != sessions[i] { sessions[i] = s; save([id]) } }
    else if let s = page.session, s.id == id, page.live, mode != .starting { keep(s) }
  }
  func confirmDeletion(_ id: UUID) {
    guard deleting?.id == id else { return }
    deleting = nil
    if let current = sessions.first(where: { $0.id == id }) { delete(current) }
  }
  func delete(_ s: Session) {
    if deleting?.id == s.id { deleting = nil }
    guard sessions.contains(where: { $0.id == s.id }), !(page.live && page.session?.id == s.id) else { return }
    let open = page.session?.id == s.id
    if let f = s.files { declined.insert(f.me.path) }  // its sound goes to the Trash with it: never offer that as a recording cut short
    if open { player.open(nil); withAnimation(Theme.sink) { page.session = nil; page.guess.partial = [:] } }
    withAnimation(Theme.row) { sessions.removeAll { $0.id == s.id } }
    leaving.insert(s.id)
    toast("“\(s.name)” deleted.", undo: { [weak self] in
      withAnimation(Theme.row) { self?.keep(s) }
      self?.leaving.remove(s.id)
      if open { self?.show(s) }
    }, gone: { [weak self, store] in store?.trash(s); self?.leaving.remove(s.id) })  // to the Trash only once the undo is gone
  }

  // ---- what to do with the text ----
  func copy(_ s: Session) { copy(s.text) }
  func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
  func export(_ s: Session) {
    guard !exporting else { return }
    let p = NSSavePanel()
    p.allowedContentTypes = [.plainText]; p.nameFieldStringValue = "\(s.name.replacingOccurrences(of: "/", with: "-")) \(s.at.formatted(.iso8601.year().month().day())).txt"
    exporting = true
    p.begin { self.exporting = false; if $0 == .OK, let url = p.url { do { try s.export.write(to: url, atomically: true, encoding: .utf8) } catch { self.fail(error) } } }
  }
  func exportUnsaved() { if let s = sessions.first(where: { unsaved.contains($0.id) }) { export(s) } }
  func reveal(_ s: Session) { NSWorkspace.shared.activateFileViewerSelecting([s.files?.me, s.files?.others].compactMap { $0 }) }

  enum Unsaved { case again, stay, leave }
  /// Before quitting. False: the user stays, because a transcript could not be saved. A pending deletion happens only when
  /// they leave: until then its Undo must bring back everything.
  func mayQuit(_ ask: (String) -> Unsaved) async -> Bool {
    await wrapUp()
    if !unsaved.isEmpty { retrySaving() }
    asking: while let s = sessions.first(where: { unsaved.contains($0.id) }) {
      switch ask(s.name) { case .again: retrySaving(); case .stay: return false; case .leave: break asking }
    }
    dismissToast()
    return true
  }
  /// Before quitting: finish the recording.
  func wrapUp() async {
    async let spoken: Void = dictation.wrapUp()
    if recordingNow { await stop() }
    if mode == .file { fileTask?.cancel(); await fileTask?.value }
    // a start that was cancelled removes its folder; macOS may still be asking, so not for long
    await atMost(3) { [recordTask] in await recordTask?.value }
    await atMost(6) { while self.discarding > 0 { try? await Task.sleep(for: .milliseconds(20)) } }
    await spoken
  }
}

/// Waits for work, but not longer than this.
@MainActor func atMost(_ seconds: Double, _ work: @escaping @MainActor () async -> Void) async {
  var over = false
  Task { await work(); over = true }
  let end = Date(timeIntervalSinceNow: seconds)
  while !over, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
}

@MainActor enum AppIcon {
  private static var icons = [String: NSImage]()
  static func url(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }
  static func name(_ id: String) -> String? { url(id).map { $0.deletingPathExtension().lastPathComponent } }
  /// A transcript keeps the app's name only.
  static func named(_ name: String, _ running: [AudioApp]) -> NSImage? {
    let url = running.first { $0.name == name }.flatMap { Self.url($0.bundleID) } ?? URL(fileURLWithPath: "/Applications/\(name).app")
    if let i = icons[url.path] { return i }
    guard !name.contains("/"), FileManager.default.fileExists(atPath: url.path) else { return nil }
    let i = NSWorkspace.shared.icon(forFile: url.path); icons[url.path] = i
    return i
  }
  static func image(_ id: String) -> NSImage? {
    if let i = icons[id] { return i }
    guard let u = url(id) else { return nil }
    let i = NSWorkspace.shared.icon(forFile: u.path).copy() as! NSImage
    i.size = NSSize(width: 16, height: 16); icons[id] = i
    return i
  }
}
