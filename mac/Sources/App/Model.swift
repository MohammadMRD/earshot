import SwiftUI
import Accessibility
import AVFoundation
import UniformTypeIdentifiers
import EarshotCore

struct Install { var done = 0, total = 1; var task: Task<Void, Never>?; var error: String?; var soft = false }
struct Notice: Identifiable { let id = UUID(); var text: String, bad = false; var actions: [(String, @MainActor () -> Void)] = [] }
struct Toast: Identifiable { let id = UUID(); var text: String; var undo: (@MainActor () -> Void)? }
enum Panel: Equatable { case history, languages, about, dictation, primer(call: Bool) }

/// Elapsed time for the menu bar, once a second and only while recording.
@MainActor final class Bar: ObservableObject {
  @Published private(set) var elapsed: Double?
  @Published var dictating = false  // the microphone is open for a dictation
  @Published var alert = false      // something was said while the window could not be seen
  private var timer: Timer?
  func run(from: Date?) {
    timer?.invalidate(); timer = nil; elapsed = from.map { _ in 0 }
    if let from { timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.elapsed = Date().timeIntervalSince(from) } }; timer?.tolerance = 0.1 }
  }
}

@MainActor final class AppModel: ObservableObject {
  enum Mode { case idle, starting, live, stopping, file }

  @Published private(set) var loaded = false
  @Published private(set) var packs = [Pack]()
  @Published private(set) var installs = [String: Install]()
  @Published private(set) var suggested = ""
  @Published private(set) var mode = Mode.idle { didSet { animateString() } }
  @Published private(set) var done = false
  @Published private(set) var progress = 0.0 { didSet { animateString() } }
  @Published private(set) var behind = 0.0
  @Published private(set) var startedAt: Date? { didSet { if startedAt != oldValue { bar.run(from: startedAt) } } }
  @Published private(set) var sessions = [Session]()  // the history; the open one lives in `page`
  @Published private(set) var unsaved = Set<UUID>()
  @Published private(set) var apps = [AudioApp]()
  @Published var notice: Notice?
  @Published private(set) var toast: Toast?
  @Published private(set) var panel: Panel?
  @Published private(set) var run = 0  // counts recordings and files, so a press can tell which one it was meant for
  @Published var importing = false
  @Published var lang: String { didSet { prefs.set(lang, forKey: "lang") } }
  /// nil: microphone only. "": all sound on this Mac. Otherwise the bundle ID of an app in a call.
  @Published var callApp: String? { didSet { prefs.set(callApp ?? "-", forKey: "source") } }

  let page = Page(), player = Player(), string = StringMotion(), bar = Bar()
  let core: any SpeechCore, prefs: UserDefaults, isFake: Bool
  private let store: Store?
  private(set) lazy var dictation = Dictation(app: self)
  let root: URL
  private var lag = 0.0  // the last .behind of this recording, exactly
  private var before: Session?  // what was open, to go back to when a recording or file yields nothing
  /// The transcript on disk while its sound is read again. It is replaced only by a complete new text.
  private var old: Session?
  private var recordTask: Task<Void, Never>?, stopTask: Task<Void, Never>?
  private var offered: RecordingFiles?, declined = Set<String>()
  /// Set by the menu bar item, which is always there.
  var showWindow: () -> Void = {}
  private var recording: (any Recording)?, fileTask: Task<Void, Never>?, saveTask: Task<Void, Never>?, toastTask: Task<Void, Never>?
  private var toastGone: (() -> Void)?

  init(core: any SpeechCore, root: URL, prefs: UserDefaults, isFake: Bool) {
    self.core = core; self.root = root; self.prefs = prefs; self.isFake = isFake
    store = try? Store(root: root)
    lang = prefs.string(forKey: "lang") ?? "auto"
    let source = prefs.string(forKey: "source") ?? "-"
    callApp = source == "-" ? nil : source
    sessions = store?.load() ?? []
  }

  var installed: [Pack] { packs.filter(\.installed) }
  var ready: Bool { packs.contains(where: \.installed) }
  /// The language offered while none is installed; one being downloaded takes the suggestion's place.
  var offer: Pack? {
    guard loaded, !ready, mode == .idle else { return nil }
    let file = installs.first { $0.value.task != nil }?.key ?? suggested
    return packs.first { $0.file == file } ?? packs.first
  }
  var recordingNow: Bool { mode == .live || mode == .starting || mode == .stopping }
  var appName: String { callApp == "" ? "All sound" : callApp.flatMap { id in apps.first { $0.bundleID == id }?.name ?? AppIcon.name(id) } ?? "Microphone" }

  func start() async {
    suggested = core.suggestedPack()
    await refreshPacks()
    loaded = true
    dictation.start()
    apps = await core.audioApps()
    await offerUnfinished()
  }

  // ---- messages ----
  static func explain(_ e: Error) -> String {
    switch e as? CoreError {
    case .offline: "No connection. Connect to the internet for this one download, then try again."
    case .http: "The download server did not answer properly. Try again in a few minutes."
    case .integrity: "The download arrived damaged, so it was discarded. Try again."
    case .diskFull: "Not enough space on this Mac. Free some space, then try again."
    case .aborted: "Download cancelled."
    case .noPack: "No downloaded language fits. Open Languages and download one."
    case .micDenied: "Microphone access is off. In System Settings, open Privacy & Security, then Microphone, and turn on Earshot."
    case .systemAudioDenied: "Earshot may not hear other apps yet. In System Settings, open Privacy & Security, then Screen & System Audio Recording, and turn on Earshot under System Audio Recording Only."
    case .micMissing: "No microphone found. Connect one, then press Record."
    case .decode: "This file could not be read as audio. Try another format, such as MP3, M4A or WAV."
    case .engine(let m): "Something went wrong: \(m)"
    case nil: "Something went wrong: \(e.localizedDescription)"
    }
  }
  func say(_ text: String, bad: Bool = false, _ actions: [(String, @MainActor () -> Void)] = []) { withAnimation(Theme.row) { notice = Notice(text: text, bad: bad, actions: actions) }; bar.alert = !string.visible; announce(text) }
  /// For VoiceOver: these messages appear without the focus moving to them.
  func announce(_ text: String) { AccessibilityNotification.Announcement(text).post() }
  private func fail(_ e: Error) {
    let page: String? = switch e as? CoreError { case .micDenied: "Privacy_Microphone"; case .systemAudioDenied: "Privacy_ScreenCapture"; default: nil }
    say(Self.explain(e), bad: true, page.map { p in [("Open System Settings", { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p)")!) })] } ?? [])
  }
  /// An undo stays until used or dismissed; plain messages leave by themselves.
  func toast(_ text: String, undo: (@MainActor () -> Void)? = nil, gone: (() -> Void)? = nil) {
    // a plain message must not end an undo; a second deletion joins the first
    if let now = toast, let first = now.undo {
      guard let undo else { return say(text) }
      let end = toastGone
      toastGone = { end?(); gone?() }
      withAnimation(Theme.key) { toast = Toast(text: "Transcripts deleted.", undo: { first(); undo() }) }
      return announce(text)
    }
    toastTask?.cancel(); toastGone?(); toastGone = gone
    announce(text)
    withAnimation(Theme.key) { toast = Toast(text: text, undo: undo.map { f in { [weak self] in self?.toastGone = nil; self?.dismissToast(); f() } }) }
    if undo == nil { toastTask = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { dismissToast() } } }
  }
  func dismissToast() { toastGone?(); toastGone = nil; withAnimation(Theme.key) { toast = nil } }
  func open(_ p: Panel?) { panel = p }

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
        toast("\(pack.name) is ready for offline use.")
      } catch {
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

  // ---- the string shows what the app is doing ----
  private func animateString() {
    string.mode = switch mode {
    case .live: .live(call: page.session?.kind == .call)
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
    case .live, .starting: Task { await stop() }
    case .file: fileTask?.cancel()
    default: break
    }
  }
  func record() async {
    guard mode == .idle, ready else { return }
    let call = callApp != nil
    // say what macOS is about to ask, and why, before it asks
    if !prefs.bool(forKey: call ? "primedCall" : "primedMic") {
      if call || isFake || AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { return open(.primer(call: call)) }
    }
    player.pause()
    let s = Session(kind: call ? .call : .dictation, app: callApp == "" ? "all apps" : call ? appName : nil, lang: lang == "auto" ? nil : lang)
    begin(s, .starting)
    let task = Task { await open(s, call: call) }
    recordTask = task
    await task.value
  }
  private func open(_ s: Session, call: Bool) async {
    prefs.removeObject(forKey: "dictationStarting")  // two new folders could not be told apart
    do {
      let r = try await core.record(callApp.map { .call(apps: $0.isEmpty ? [] : [$0]) } ?? .microphone, lang: lang) { e in
        DispatchQueue.main.async { MainActor.assumeIsolated { self.on(e, s.id) } }
      }
      // cancelled while macOS was asking, or while the microphone opened: end it as soon as it can be ended
      guard mode == .starting || mode == .live, page.session?.id == s.id else { return await discard(r) }
      recording = r; page.session?.recording = r.id
    } catch {
      guard page.session?.id == s.id, mode == .starting else { return }
      drop(); fail(error)
      if NSApp.windows.allSatisfy({ !$0.styleMask.contains(.titled) || !$0.isVisible }) { showWindow() }  // started from the menu bar
    }
  }
  private func discard(_ r: any Recording) async {
    _ = try? await r.stop()
    try? FileManager.default.removeItem(at: root.appending(path: "Recordings/\(r.id.uuidString)"))
  }
  func primed(call: Bool) {
    prefs.set(true, forKey: "primedMic"); if call { prefs.set(true, forKey: "primedCall") }
    open(nil)
    Task { await record() }
  }
  func stop() async {
    let task = stopTask ?? Task { await end() }
    stopTask = task
    await task.value
    if stopTask == task { stopTask = nil }
  }
  private func end() async {
    // Still starting: nothing was shown as recorded, so this cancels. It must work even if the call's sound never comes.
    if mode == .starting {
      let r = recording
      recordTask?.cancel(); recording = nil; drop()
      if let r { await discard(r) }
      return
    }
    if recording == nil { await recordTask?.value }  // .started comes a moment before record() returns
    guard mode == .live, let recording else { return }
    withAnimation(Theme.key) { mode = .stopping }
    do { let files = try await recording.stop(); page.session?.files = files } catch { fail(error) }
    await events()
    page.session?.missing = lag > 0 && page.session?.files != nil ? lag : nil
    self.recording = nil
    finish()
  }

  /// Lets the events sent so far arrive.
  private func events() async { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
  private func begin(_ s: Session, _ m: Mode) {
    dismissNotice()
    before = page.session; page.guess.partial = [:]
    withAnimation(Theme.sink) { page.session = s; page.live = true; mode = m; done = false; run += 1; behind = 0; lag = 0; progress = 0 }
    player.open(nil)
  }
  func dismissNotice() { withAnimation(Theme.row) { notice = nil }; bar.alert = false }
  /// The user closed the message: a recording it offered is not offered again until the next launch.
  func closeNotice() { if let f = offered { declined.insert(f.me.path); offered = nil }; dismissNotice() }
  private func finish() {
    page.guess.partial = [:]; page.live = false
    withAnimation(Theme.key) { mode = .idle; done = true; startedAt = nil; behind = 0 }
    if let s = page.session { keep(s); player.open(s) }
    for sp in Speaker.allCases { string.level(sp, 0) }
    string.pluck()
    Task { try? await Task.sleep(for: .seconds(1.5)); withAnimation(Theme.key) { done = false }; await offerUnfinished() }
  }
  private func drop() {
    page.live = false; page.guess.partial = [:]
    withAnimation(Theme.sink) { page.session = before; mode = .idle; startedAt = nil }
    player.open(before)
    Task { await offerUnfinished() }
  }

  private func on(_ e: CoreEvent, _ id: UUID, as side: Speaker? = nil, share: (Double, Double) = (0, 1)) {
    guard page.session?.id == id else { return }
    switch e {
    case .started: if mode == .starting { startedAt = Date(); withAnimation(Theme.key) { mode = .live } }
    case .level(let sp, let v): if mode == .live { string.level(sp, v) }
    case .partial(let sp, let open, let tail): page.guess.partial[side ?? sp] = (open, tail)
    case .commit(let sp, let words): edit(side ?? sp) { $0 += words }
    case .replace(let sp, let words): edit(side ?? sp) { $0 = words }
    case .reset(let sp): edit(side ?? sp) { $0 = [] }
    case .language(let sp, let l, _): if (side ?? sp) == .me { page.session?.lang = l } else { page.session?.langOthers = l }
    case .missingPack(let l, let file):
      guard let p = packs.first(where: { $0.file == file }), !p.installed else { return }
      say("This sounds like \(langName(l)), which is not downloaded yet.", [("Download \(megabytes(p.bytes))", { [weak self] in self?.open(.languages); self?.install(file) })])
    case .progress(let p): progress = share.0 + p * (share.1 - share.0)
    case .behind(let s): lag = s; if abs(s - behind) >= 1 || s == 0 { behind = s }
    case .warning(let text): say(text)
    }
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
    open(nil)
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
        if let was = old, page.session?.isEmpty == true, !was.isEmpty { page.session = was; say("Nothing was recognized this time. The earlier text is kept.") } else { toast(ended) }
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
  private func offerUnfinished() async {
    let known = Set(sessions.compactMap { $0.files?.me.standardizedFileURL.path })
    let left = await core.unfinished().filter { !known.contains($0.me.standardizedFileURL.path) && !declined.contains($0.me.path) && !dictation.owns($0.me) }
    guard let f = left.first, mode == .idle, notice == nil else { return }
    let folder = f.me.deletingLastPathComponent()
    let day = (try? f.me.resourceValues(forKeys: [.creationDateKey]))?.creationDate?.formatted(date: .abbreviated, time: .shortened)
    say("Earshot closed during a recording\(day.map { " on \($0)" } ?? ""). Its \(clock(f.duration)) of audio is safe.", [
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
      do { guard let store else { throw CocoaError(.fileWriteUnknown) }; try store.save(s); failed.remove(id) } catch { failed.insert(id) }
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
  func rename(_ id: UUID, _ name: String) {
    guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
    let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
    sessions[i].title = t.isEmpty ? nil : t
    if page.session?.id == id { page.session?.title = sessions[i].title }
    save([id])
  }
  func delete(_ s: Session) {
    guard !(page.live && page.session?.id == s.id) else { return }
    let open = page.session?.id == s.id
    if open { player.pause(); show(nil) }
    withAnimation(Theme.row) { sessions.removeAll { $0.id == s.id } }
    toast("“\(s.name)” deleted.", undo: { [weak self] in
      withAnimation(Theme.row) { self?.keep(s) }
      if open { self?.show(s) }
    }, gone: { [store] in store?.trash(s) })  // to the Trash only once the undo is gone
  }

  // ---- what to do with the text ----
  func copy(_ s: Session) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.text, forType: .string) }
  func export(_ s: Session) {
    let p = NSSavePanel()
    p.allowedContentTypes = [.plainText]; p.nameFieldStringValue = "\(s.name.replacingOccurrences(of: "/", with: "-")) \(s.at.formatted(.iso8601.year().month().day())).txt"
    p.begin { if $0 == .OK, let url = p.url { do { try s.export.write(to: url, atomically: true, encoding: .utf8) } catch { self.fail(error) } } }
  }
  func exportUnsaved() { if let s = sessions.first(where: { unsaved.contains($0.id) }) { export(s) } }
  func reveal(_ s: Session) { NSWorkspace.shared.activateFileViewerSelecting([s.files?.me, s.files?.others].compactMap { $0 }) }

  /// Before quitting: finish the recording, and let a pending deletion happen.
  func wrapUp() async {
    async let spoken: Void = dictation.wrapUp()
    if recordingNow { await stop() }
    if mode == .file { fileTask?.cancel(); await fileTask?.value }
    // a start that was cancelled removes its folder; macOS may still be asking, so not for long
    await atMost(3) { [recordTask] in await recordTask?.value }
    await spoken
    toastGone?(); toastGone = nil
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
  static func image(_ id: String) -> NSImage? {
    if let i = icons[id] { return i }
    guard let u = url(id) else { return nil }
    let i = NSWorkspace.shared.icon(forFile: u.path).copy() as! NSImage
    i.size = NSSize(width: 16, height: 16); icons[id] = i
    return i
  }
}
