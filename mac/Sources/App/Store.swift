import Foundation
import EarshotCore

/// One transcript. Words of a dictation or a file are all `me`.
struct Session: Identifiable, Codable, Equatable {
  enum Kind: String, Codable { case dictation, call, file }
  var id = UUID()
  var at = Date()
  var kind: Kind
  var title: String? = nil
  var app: String? = nil
  var lang: String? = nil
  var langOthers: String? = nil
  var me: [Word] = []
  var others: [Word] = []
  var files: RecordingFiles? = nil
  /// Core's name for the recording folder; ties a crashed recording to the text saved before the crash.
  var recording: UUID? = nil
  /// Seconds of sound that got no text, because recognition had not caught up when the recording ended.
  var missing: Double? = nil
  /// Recorded seconds at which the recording was paused. Not words: only the transcript on screen shows them.
  var pauses: [Double]? = nil
  /// Recorded seconds the user marked as important, in order. Not words either.
  var marks: [Double]? = nil
  /// AI apps connected to Earshot do not get this one.
  var isPrivate: Bool? = nil

  var isEmpty: Bool { me.isEmpty && others.isEmpty }
  var name: String { title ?? (kind == .call ? (app.flatMap { $0 == "all apps" ? nil : "Call in \($0)" } ?? "Call") : kind == .file ? "File" : "Dictation") }
  var turns: [Turn] { kind == .call ? EarshotCore.turns(me: me, others: others) : me.isEmpty ? [] : [Turn(speaker: .me, words: me)] }
  /// The turns between two pauses. A pause is a break in time whoever speaks next, so no turn goes across it.
  /// `pause`: the one before these turns.
  var parts: [(pause: Double?, turns: [Turn])] {
    var out = [(pause: Double?, turns: [Turn])](), me = me[...], others = others[...]
    for cut in (pauses ?? []).map(Optional.some) + [nil] {
      func before(_ words: inout ArraySlice<Word>) -> [Word] {
        let n = cut.map { p in words.prefix { $0.start < p || $0.end <= p }.count } ?? words.count
        defer { words = words.dropFirst(n) }
        return Array(words.prefix(n))
      }
      let a = before(&me), b = before(&others)
      out.append((out.isEmpty ? nil : pauses![out.count - 1], kind == .call ? EarshotCore.turns(me: a, others: b) : a.isEmpty ? [] : [Turn(speaker: .me, words: a)]))
    }
    return out
  }
  func lang(_ s: Speaker) -> String? { s == .me ? lang : langOthers ?? lang }
  var duration: Double { files?.duration ?? max(me.last?.end ?? 0, others.last?.end ?? 0) }

  /// For the clipboard and sharing.
  var text: String { kind == .call ? turns.map { "\($0.speaker.label): \(plain($0.words))" }.joined(separator: "\n\n") : plain(me) }
  /// The exported file: who said it, and when. The marks are in its head: whoever saves the text to work with it wants to
  /// find them, and the words stay as they were spoken.
  var export: String {
    let marked = marks.map { "Marked: \($0.map(clock).joined(separator: ", "))\n" } ?? ""
    let head = "\(name)\n\(at.formatted(date: .long, time: .shortened))\n\(marked)\n"
    return head + (kind == .call ? turns.map { "[\(clock($0.words[0].start))] \($0.speaker.label): \(plain($0.words))" }.joined(separator: "\n\n") : plain(me)) + "\n"
  }
}
extension Speaker { var label: String { self == .me ? "Me" : "Others" } }

/// Transcripts as one JSON file each in Application Support, so a write can never damage another transcript.
struct Store: Sendable {
  let folder: URL
  init(root: URL) throws {
    folder = Self.folder(root)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  static func folder(_ root: URL) -> URL { root.appending(path: "Transcripts") }
  private func file(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).json") }
  /// `failed` gets what is there but cannot be read: that must not look like an empty history.
  func load(_ failed: (URL) -> Void = { _ in }) -> [Session] {
    guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { failed(folder); return [] }
    return files.filter { $0.pathExtension == "json" }.compactMap { f in
      do { return try JSONDecoder().decode(Session.self, from: Data(contentsOf: f)) } catch { failed(f); return nil }
    }.sorted { $0.at > $1.at }
  }
  /// For the checks: what is really on disk.
  static func read(_ root: URL) -> [Session] { (try? Store(root: root))?.load() ?? [] }
  func save(_ s: Session) throws { try JSONEncoder().encode(s).write(to: file(s.id), options: .atomic) }
  /// To the Trash, with the audio Earshot recorded. A file the user opened is theirs and stays.
  func trash(_ s: Session) {
    throwAway(file(s.id))
    if s.kind != .file, let dir = s.files?.me.deletingLastPathComponent(), dir.deletingLastPathComponent().lastPathComponent == "Recordings" { throwAway(dir) }
  }
}
/// What only the running app knows, for the MCP server, which is another process: the recording that is going on, and
/// deleted transcripts whose files wait for their Undo to go. It counts only while the app holds its lock on the file,
/// so after a crash nothing of it is believed.
struct Status: Codable {
  struct Now: Codable {
    var id: UUID, state: String, at: Double, since: Date?, behind = 0.0  // while it records, `since` is when it would have begun without pauses
    var elapsed: Double { since.map { max(0, Date().timeIntervalSince($0)) } ?? at }
  }
  var recording: Now?, deleted = [UUID]()

  private static func file(_ root: URL) -> String { root.appending(path: "status").path }
  /// In place, not replaced: the lock belongs to the file. `fd` stays open as long as the app runs.
  func write(_ root: URL, _ fd: inout Int32) {
    guard let data = try? JSONEncoder().encode(self) else { return }
    if fd < 0 {
      fd = open(Self.file(root), O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
      var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
      guard fd >= 0, fcntl(fd, F_SETLK, &lock) == 0 else { return }
    }
    if data.withUnsafeBytes({ pwrite(fd, $0.baseAddress, $0.count, 0) }) == data.count { ftruncate(fd, off_t(data.count)) }
  }
  static func read(_ root: URL) -> Status? {
    guard let h = FileHandle(forReadingAtPath: file(root)) else { return nil }
    defer { try? h.close() }
    for _ in 0..<20 {
      var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_RDLCK), l_whence: Int16(SEEK_SET))
      guard fcntl(h.fileDescriptor, F_GETLK, &lock) == 0, lock.l_type != Int16(F_UNLCK) else { return nil }  // only asks who holds it
      try? h.seek(toOffset: 0)
      if let d = try? h.readToEnd(), let s = try? JSONDecoder().decode(Status.self, from: d) { return s }
      usleep(5000)  // just being written
    }
    return nil
  }
}

/// To the Trash; test data under /tmp or the temporary folder is simply removed.
func throwAway(_ url: URL) {
  let p = url.path
  if p.contains("/tmp/") || p.contains("/earshot-fake-") { try? FileManager.default.removeItem(at: url) } else { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
}
