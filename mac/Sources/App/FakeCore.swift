import Foundation
import EarshotCore

/// A scripted core for working on the interface: no microphone, no other apps' sound, no network. Only with `--fake`.
final class FakeCore: SpeechCore, @unchecked Sendable {
  struct Options { var persian = false, installed = true, speed = 1.0, deny: CoreError?, left = false }
  let options: Options, root: URL
  nonisolated(unsafe) static var plan = [(wait: Double, fail: CoreError?)](), missing: Double?, flood = 0, readFails: CoreError?, readSlowly = false, mute = false, lag = false, running = 0  // for the checks: never send .started; recordings not yet stopped
  nonisolated(unsafe) static var hang = false, late: CoreError?, closing = 0.5  // `closing`: seconds stop() takes; record() does not answer while this is on, then fails with `late`
  nonisolated(unsafe) static var leftover: RecordingFiles?  // what a crash left behind, for the checks
  nonisolated(unsafe) static var resumeFails: CoreError?, pausing = 0.08, opening = 0.0  // `pausing`: seconds until the last words before a pause are written; `opening`: until the devices are open again
  private let lock = NSLock()
  private(set) weak var latest: Fake?
  private var have: Set<String>

  init(_ o: Options, root: URL) { options = o; self.root = root; have = o.installed ? ["en-ru-uk.tzf", "fa.tzf"] : [] }

  static let packs: [(String, String, [String], Int)] = [
    ("en-ru-uk.tzf", "English, Russian, Ukrainian", ["en", "ru", "uk"], 33_400_000), ("en-es-it-pt.tzf", "Spanish, Italian, Portuguese", ["es", "it", "pt"], 32_200_000),
    ("uz.tzf", "Uzbek", ["uz-Latn", "uz-Cyrl"], 34_200_000), ("fa.tzf", "Persian", ["fa"], 35_800_000), ("ar.tzf", "Arabic (standard + 11 dialects)", ["ar", "ar-EG", "ar-IQ"], 31_300_000),
    ("fr-de.tzf", "French, German", ["fr", "de"], 32_300_000), ("hi-mr-ur.tzf", "Hindi, Marathi, Urdu", ["hi", "mr", "ur"], 31_800_000), ("he.tzf", "Hebrew", ["he"], 36_100_000),
    ("bg-sr-hr-bs-sl-mk.tzf", "Bulgarian, Serbian, Croatian, Bosnian, Slovenian, Macedonian", ["bg", "sr", "hr", "bs", "sl", "mk"], 35_800_000), ("ku.tzf", "Kurdish (Kurmanji, Sorani)", ["ku-Kurmanji", "ku-Sorani"], 35_100_000)]
  func packs() async -> [Pack] { lock.withLock { Self.packs.map { Pack(file: $0.0, name: $0.1, langs: $0.2, bytes: $0.3, installed: have.contains($0.0)) } } }
  func suggestedPack() -> String { "fa.tzf" }
  func install(_ file: String, progress: @escaping @Sendable (Int, Int) -> Void) async throws {
    let total = Self.packs.first { $0.0 == file }!.3
    for i in 1...100 { do { try await Task.sleep(for: .seconds(0.04 / options.speed)) } catch { throw CoreError.aborted }; progress(total * i / 100, total) }
    lock.withLock { _ = have.insert(file) }
  }
  func remove(_ file: String) async throws { lock.withLock { _ = have.remove(file) } }
  func audioApps() async -> [AudioApp] {
    [AudioApp(bundleID: "com.microsoft.teams2", name: "Microsoft Teams", playing: true), AudioApp(bundleID: "com.google.Chrome", name: "Google Chrome", playing: false), AudioApp(bundleID: "com.apple.Safari", name: "Safari", playing: false)]
  }

  /// Made-up calls, for the checks.
  final class Calls { let event: (CallWatch.Event) -> Void; init(_ e: @escaping (CallWatch.Event) -> Void) { event = e } }
  nonisolated(unsafe) static weak var calls: Calls?
  nonisolated(unsafe) static var ringing = Set<String>(), asked = (source: Source.microphone, lang: "")  // `asked`: what was to be recorded last
  func watchCalls(_ event: @escaping @MainActor @Sendable (CallWatch.Event) -> Void) -> AnyObject { let c = Calls { e in MainActor.assumeIsolated { event(e) } }; Self.calls = c; return c }
  func inCall(_ bundleID: String) -> Bool { Self.ringing.contains(bundleID) }

  static let english: [(Speaker, String)] = [
    (.others, "Morning. Did the new build reach the testers?"), (.me, "It went out last night. Two of them have already written back."),
    (.others, "Good. What did they say about the search page?"), (.me, "Faster, but the filters reset when you go back. I can fix that today."),
    (.others, "Then let us move the release to Thursday. Can you tell Sara before lunch?"), (.me, "Yes, I will call her at eleven.")]
  static let persian: [(Speaker, String)] = [
    (.others, "سلام، نسخهٔ جدید به دست تیم تست رسید؟"), (.me, "بله، دیشب فرستادم. دو نفرشان جواب داده‌اند."),
    (.others, "عالی. دربارهٔ صفحهٔ جستجو چه گفتند؟"), (.me, "سریع‌تر شده، ولی وقتی برمی‌گردی فیلترها پاک می‌شوند. امروز درستش می‌کنم."),
    (.others, "پس انتشار نسخهٔ Android را بگذاریم برای پنجشنبه. قبل از ناهار به سارا می‌گویی؟"), (.me, "حتماً، ساعت یازده با او تماس می‌گیرم.")]
  /// The script as timed words, repeated for as long as needed.
  func lines(_ rounds: Int = 1) -> [(Speaker, [Word])] {
    var t = 0.4, out = [(Speaker, [Word])]()
    for _ in 0..<rounds { for (s, text) in options.persian ? Self.persian : Self.english {
      out.append((s, text.split(separator: " ").map { w in let d = 0.16 + 0.03 * Double(w.count); defer { t += d + 0.05 }; return Word(text: String(w), start: t, end: t + d) }))
      t += 0.5
    } }
    return out
  }
  /// Two files the player can open: a quiet tone per speaker, on time with the words.
  func files(_ dir: URL, _ lines: [(Speaker, [Word])], call: Bool, length: Double? = nil) -> RecordingFiles {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let end = length ?? (lines.last?.1.last?.end ?? 1) + 0.5
    func wav(_ s: Speaker) -> URL {
      var pcm = [Int16](repeating: 0, count: Int(end * 16000))
      for (who, words) in lines where who == s || !call { for w in words { for i in Int(w.start * 16000)..<min(pcm.count, Int(w.end * 16000)) { pcm[i] = Int16(300 * sin(Double(i) * (s == .me ? 0.05 : 0.08))) } } }
      var d = Data("RIFF".utf8)
      func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
      func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
      u32(36 + pcm.count * 2); d.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16); d.append(Data("data".utf8)); u32(pcm.count * 2)
      pcm.withUnsafeBytes { d.append(contentsOf: $0) }
      let url = dir.appending(path: "\(s.rawValue).wav"); try? d.write(to: url); return url
    }
    return RecordingFiles(me: wav(.me), others: call ? wav(.others) : nil, duration: end)
  }

  final class Fake: Recording, @unchecked Sendable {
    let id = UUID(); var task: Task<Void, Never>?, end: () -> RecordingFiles = { fatalError() }
    private let lock = NSLock()
    private var changes = [(Double, Bool)]()
    private var before = 0.0, since: Date?, speed = 1.0
    /// Recorded time: it stands still in a pause.
    var elapsed: Double { lock.withLock { before + (since.map { Date().timeIntervalSince($0) * speed } ?? 0) } }
    private(set) var paused = false
    func run(_ speed: Double) { lock.withLock { self.speed = speed; since = Date() } }
    var snap: (() -> RecordingFiles)?
    private var cuts = 0
    var cut: Int { lock.withLock { cuts } }
    @discardableResult func hold() -> Int { lock.withLock { cuts += 1; if let s = since { before += Date().timeIntervalSince(s) * speed; since = nil }; paused = true; return cuts } }
    func pause() async throws -> RecordingFiles {
      if over { throw CancellationError() }
      hold()
      try? await Task.sleep(for: .seconds(FakeCore.pausing))
      if over { throw CancellationError() }
      return (snap ?? end)()
    }
    func resume(_ seen: Int) async throws {
      try? await Task.sleep(for: .seconds(FakeCore.opening))
      if let e = FakeCore.resumeFails { throw e }
      try lock.withLock {
        guard cuts == seen, !over else { throw CancellationError() }
        if paused { paused = false; since = Date() }
      }
    }
    var muted: Bool { lock.withLock { changes.last?.1 ?? false } }
    func mute(_ on: Bool) { let t = elapsed; lock.withLock { changes.append((t, on)) } }
    func heard(_ side: Speaker, _ words: [Word], until t: Double) -> [Word] {
      let history = lock.withLock { changes }
      return words.filter { w in w.start < t && (side == .others || history.last(where: { $0.0 <= w.start })?.1 != true) }
    }
    var stopError: CoreError?
    private var over = false
    var send: @Sendable (CoreEvent) -> Void = { _ in }
    private(set) var writes = [(Speaker, String)]()
    func write(_ side: Speaker, in lang: String) { writes.append((side, lang)); send(.language(side, lang, nil)) }
    func stop() async throws -> RecordingFiles { if !over { over = true; FakeCore.running -= 1 }; task?.cancel(); await task?.value; try? await Task.sleep(for: .seconds(FakeCore.closing)); if let stopError { throw stopError }; let f = end(); try? Data().write(to: f.me.deletingLastPathComponent().appending(path: "open")); return f }
  }
  func record(_ source: Source, lang: String, onEvent: @escaping @Sendable (CoreEvent) -> Void) async throws -> any Recording {
    Self.asked = (source, lang)
    let step = Self.plan.isEmpty ? (wait: 0.4, fail: nil) : Self.plan.removeFirst()
    try await Task.sleep(for: .seconds(step.wait))
    if let e = step.fail { throw e }
    let muted: Bool = if case .call(_, let muted) = source { muted } else { false }
    if let e = options.deny, !(muted && e == .micDenied) { throw e }
    let call = source != .microphone, r = Fake(), all = lines(400), mine = call ? all : all.map { (Speaker.me, $0.1) }
    if muted { r.mute(true) }
    latest = r; r.send = onEvent
    Self.running += 1
    r.end = { [self] in files(root.appending(path: "Recordings/\(r.id.uuidString)"), [], call: call) }
    onEvent(.opened(r))
    if !Self.mute { onEvent(.started) }
    while Self.hang { try? await Task.sleep(for: .seconds(0.02)) }
    if let e = Self.late { throw e }
    if Self.mute { return r }
    if Self.flood > 0 {
      let n = Self.flood, all = (0..<n).map { Word(text: "word\($0)", start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.2) }, sent = Task.detached { () -> Int in
        var i = 0
        while i < n - 30, !Task.isCancelled { onEvent(.commit(.me, Array(all[i..<(i + 30)]))); onEvent(.level(.me, 0.05)); onEvent(.partial(.me, open: Array(all[(i + 30)..<min(n, i + 36)]), tail: [])); i += 30; try? await Task.sleep(for: .seconds(0.03)) }
        return i
      }
      r.end = { [self] in files(root.appending(path: "Recordings/\(r.id.uuidString)"), [], call: call) }
      r.task = Task { onEvent(.commit(.me, Array(all[await sent.value...]))) }  // the rest arrives while it stops
      return r
    }
    for s in call ? Speaker.allCases : [.me] { onEvent(.language(s, options.persian ? "fa" : "en", 0.95)) }
    r.run(options.speed)
    let spoken = { r.elapsed }, folder = root.appending(path: "Recordings/\(r.id.uuidString)")
    r.snap = { [self] in let t = spoken(); return files(folder, mine.map { ($0.0, r.heard($0.0, $0.1, until: t)) }.filter { !$0.1.isEmpty }, call: call, length: t) }
    r.end = { [self] in
      let t = spoken(), said = mine.map { ($0.0, r.heard($0.0, $0.1, until: t)) }.filter { !$0.1.isEmpty }
      if let m = Self.missing { onEvent(.behind(m)) }
      if Self.lag { onEvent(.behind(12)) }
      for s in Speaker.allCases where call || s == .me { onEvent(.replace(s, said.filter { $0.0 == s }.flatMap(\.1))) }
      return files(folder, said, call: call)
    }
    r.task = Task.detached {
      var line = 0, sent = 0, beat = 0
      while !Task.isCancelled, line < mine.count {
        let t = spoken(), (who, words) = mine[line], heard = r.heard(who, words, until: t)
        for s in call ? Speaker.allCases : [.me] {
          let on = !r.paused && s == who && (s == .others || !r.muted) && heard.last.map { $0.end > t } == true
          onEvent(.level(s, on ? Float(0.03 + 0.10 * abs(sin(t * 9)) * abs(sin(t * 2.3))) : 0.0002))
        }
        if r.paused {  // what was said is written, and nothing more comes
          if heard.count > sent { onEvent(.commit(who, Array(heard[sent...]))); sent = heard.count }
        } else if beat % 6 == 0 {
          if let e = words.last?.end, t > e + 0.2 {
            if heard.count > sent { onEvent(.commit(who, Array(heard[sent...]))) }
            line += 1; sent = 0
          }
          else {
            if heard.count - sent > 7 { onEvent(.commit(who, Array(heard[sent..<(sent + 4)]))); sent += 4 }
            let rest = Array(heard[sent...])
            if !rest.isEmpty { onEvent(.partial(who, open: Array(rest.dropLast(2)), tail: Array(rest.suffix(2)))) }
          }
        }
        beat += 1
        try? await Task.sleep(for: .seconds(1.0 / 30))
      }
    }
    return r
  }
  func transcribe(_ url: URL, lang: String, onEvent: @escaping @Sendable (CoreEvent) -> Void) async throws -> String {
    guard url.pathExtension != "txt" else { throw CoreError.decode }
    if let e = Self.readFails { try? await Task.sleep(for: .seconds(1.3)); throw e }
    let side: Speaker? = url.lastPathComponent == "me.wav" ? .me : url.lastPathComponent == "others.wav" ? .others : nil
    let all = lines(2).filter { side == nil || $0.0 == side }, code = options.persian ? "fa" : "en"
    onEvent(.language(.me, code, 0.95))
    for (i, l) in all.enumerated() {
      for _ in 0..<(Self.readSlowly ? 60 : 10) { do { try await Task.sleep(for: .seconds(0.04 / options.speed)) } catch { throw CoreError.aborted } }
      onEvent(.commit(.me, l.1)); onEvent(.progress(Double(i + 1) / Double(all.count)))
    }
    return code
  }
  func saved(_ files: RecordingFiles) { try? FileManager.default.removeItem(at: files.me.deletingLastPathComponent().appending(path: "open")) }
  func unfinished() async -> [RecordingFiles] { if let f = Self.leftover { return [f] }; return options.left ? [files(root.appending(path: "Recordings/\(UUID().uuidString)"), lines(), call: true)] : [] }
}
