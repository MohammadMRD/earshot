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
  /// The exported file: who said it, and when.
  var export: String {
    let head = "\(name)\n\(at.formatted(date: .long, time: .shortened))\n\n"
    return head + (kind == .call ? turns.map { "[\(clock($0.words[0].start))] \($0.speaker.label): \(plain($0.words))" }.joined(separator: "\n\n") : plain(me)) + "\n"
  }
}
extension Speaker { var label: String { self == .me ? "Me" : "Others" } }

/// Transcripts as one JSON file each in Application Support, so a write can never damage another transcript.
struct Store: Sendable {
  let folder: URL
  init(root: URL) throws {
    folder = root.appending(path: "Transcripts")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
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
/// To the Trash; test data under /tmp or the temporary folder is simply removed.
func throwAway(_ url: URL) {
  let p = url.path
  if p.contains("/tmp/") || p.contains("/earshot-fake-") { try? FileManager.default.removeItem(at: url) } else { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
}
