import Foundation

/// Which side of a recording a word came from. Dictation and files use only `.me`.
public enum Speaker: String, Codable, Sendable, CaseIterable { case me, others }

/// The engine's word. `join` means no space before it; text may also be "\n" or "\n\n" (with join) at paragraph breaks.
public struct Word: Codable, Hashable, Sendable {
  public var text: String, start: Double, end: Double, join: Bool
  public init(text: String, start: Double, end: Double, join: Bool = false) { self.text = text; self.start = start; self.end = end; self.join = join }
}

public struct Pack: Identifiable, Hashable, Sendable {
  public var file: String, name: String, langs: [String], bytes: Int, installed: Bool
  public var id: String { file }
  public init(file: String, name: String, langs: [String], bytes: Int, installed: Bool) { self.file = file; self.name = name; self.langs = langs; self.bytes = bytes; self.installed = installed }
}

/// An app whose sound can be captured. Its helper processes are included.
public struct AudioApp: Identifiable, Hashable, Sendable {
  public var bundleID: String, name: String, playing: Bool
  public var id: String { bundleID }
  public init(bundleID: String, name: String, playing: Bool) { self.bundleID = bundleID; self.name = name; self.playing = playing }
}

public enum Source: Hashable, Sendable {
  case microphone
  /// Microphone as `.me`, plus these apps' sound as `.others`. An empty list means all sound on the Mac except Earshot's.
  case call(apps: [String])
}

public enum CoreEvent: Sendable {
  /// Capture really started: show "Recording" only now.
  case started
  case partial(Speaker, open: [Word], tail: [Word])
  case commit(Speaker, [Word])
  /// Replaces all committed words of that speaker in this session.
  case replace(Speaker, [Word])
  case reset(Speaker)
  case language(Speaker, String, Double?)
  case missingPack(lang: String, file: String)
  /// 0...1, about 30 times a second per speaker.
  case level(Speaker, Float)
  case progress(Double)
  /// Seconds of audio recorded but not yet transcribed. Sent when it matters, and 0 when caught up.
  case behind(Double)
  /// The recording goes on, but the user should know (device changed, one side silent, an app quit).
  case warning(String)
}

public enum CoreError: Error, Equatable, Sendable {
  case offline, http(Int), integrity, diskFull, aborted, noPack, micDenied, micMissing, systemAudioDenied, decode, engine(String)
}

/// Audio files written while recording; `others` is nil for dictation.
public struct RecordingFiles: Codable, Hashable, Sendable {
  public var me: URL, others: URL?, duration: Double
  public init(me: URL, others: URL?, duration: Double) { self.me = me; self.others = others; self.duration = duration }
}

public protocol Recording: Sendable {
  var id: UUID { get }
  /// Ends capture, transcribes what is left, then returns. Safe to call twice.
  func stop() async throws -> RecordingFiles
}

/// `lang` is an exact language code from a pack, or "auto" to detect among installed packs.
public protocol SpeechCore: Sendable {
  func packs() async -> [Pack]
  func suggestedPack() -> String
  func install(_ file: String, progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void) async throws
  func remove(_ file: String) async throws
  func audioApps() async -> [AudioApp]
  func record(_ source: Source, lang: String, onEvent: @escaping @Sendable (CoreEvent) -> Void) async throws -> any Recording
  /// Cancel the surrounding task to abort.
  func transcribe(_ url: URL, lang: String, onEvent: @escaping @Sendable (CoreEvent) -> Void) async throws -> String
  /// Recordings whose app quit or crashed before stop(); their audio is intact.
  func unfinished() async -> [RecordingFiles]
}

/// Consecutive words of one speaker, for showing a call as a conversation.
public struct Turn: Hashable, Sendable {
  public var speaker: Speaker, words: [Word]
  public init(speaker: Speaker, words: [Word]) { self.speaker = speaker; self.words = words }
}
