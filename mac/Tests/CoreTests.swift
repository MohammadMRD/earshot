import AppKit
import AVFoundation
import CoreAudio
import Foundation
@testable import EarshotCore

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}
func require(_ value: Bool, _ why: String) throws { if !value { throw Failure(why) } }
let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
func local(_ path: String) -> URL { cwd.appendingPathComponent(path).standardizedFileURL }
let env = ProcessInfo.processInfo.environment
let clip = URL(fileURLWithPath: env["EARSHOT_CLIP"] ?? local("Tests/fixtures/persian-english.wav").path)
let english = URL(fileURLWithPath: env["EARSHOT_EN_CLIP"] ?? local("../web/.cache/voice.wav").path)
let fm = FileManager.default
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func update<R>(_ body: (inout T) -> R) -> R { lock.withLock { body(&value) } }
    var get: T { update { $0 } }
}
final class Log: @unchecked Sendable {
    let urgent = Box([String]()), leftOpen = Box([Speaker]()), opened = Box<(any Recording)?>(nil)
    let words = Box([Speaker: [Word]]()), starts = Box(0), resets = Box(0), warnings = Box([String]()), behind = Box(0.0)
    func emit(_ e: CoreEvent) {
        switch e {
        case .started: starts.update { $0 += 1 }
        case .replace(let s, let w): words.update { $0[s] = w }
        case .reset(let s): words.update { $0[s] = [] }; resets.update { $0 += 1 }
        case .warning(let text, let act):
            warnings.update { $0.append(text) }
            if act { urgent.update { $0.append(text) } }
        case .behind(let s): behind.update { $0 = s }
        case .leftOpen(let s): leftOpen.update { $0.append(s) }
        case .opened(let r): opened.update { $0 = r }
        case .commit(let s, let w): words.update { $0[s, default: []].append(contentsOf: w) }
        default: break
        }
    }
    func text(_ s: Speaker) -> String { words.get[s, default: []].map(\.text).joined(separator: " ") }
}

func fileTest(_ core: LiveCore, lang: String, url: URL) async throws {
    let log = Log()
    let actual = try await core.transcribe(url, lang: lang) { log.emit($0) }
    let text = log.text(.me)
    print("FILE", lang, "=>", actual, text)
    if lang == "en" {
        try require(text.range(of: "hello.*world.*speech.*today", options: [.regularExpression, .caseInsensitive]) != nil, "English recognition")
    } else {
        try require(actual == "fa" && text.unicodeScalars.filter { (0x0600...0x06ff).contains($0.value) }.count > 20, "Persian recognition")
    }
}

func testTurns() throws {
    func w(_ t: String, _ a: Double, _ b: Double) -> Word { Word(text: t, start: a, end: b) }
    let me = [w("I", 0, 0.1), w("think", 0.2, 0.5), w("we", 0.6, 0.8), w("should", 1.1, 1.4), w("go.", 1.5, 1.8), w("Now", 4, 4.2), w("then", 4.3, 4.5)]
    let others = [w("Yeah.", 0.7, 1.0), w("Good.", 2.5, 2.9), w("Bye", 6, 6.2)]
    let all = turns(me: me, others: others)
    try require(all.map { $0.words.map(\.text).joined(separator: " ") } == ["I think we should go.", "Yeah. Good.", "Now then", "Bye"], "A yeah split the sentence: \(all)")
    // However the two lists grow, words already shown keep their order.
    var seed: UInt64 = 7
    func random(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
    func talk(_ tag: String) -> [Word] {
        var t = 0.0
        return (0..<120).map { i in t += Double(random(12)) / 10; let a = t; t += 0.1 + Double(random(5)) / 10; return w(tag + String(i) + (random(6) == 0 ? "." : ""), a, t) }
    }
    for _ in 0..<200 {
        let a = talk("a"), b = talk("b")
        var i = 0, j = 0, shown = [Word]()
        while i < a.count || j < b.count {
            i = min(a.count, i + random(9)); j = min(b.count, j + random(9))
            let now = turns(me: Array(a.prefix(i)), others: Array(b.prefix(j))).flatMap(\.words), old = Set(shown)
            try require(now.count == i + j && now.filter(old.contains) == shown, "Appended words reordered earlier ones")
            shown = now
        }
    }
    try require(turns(me: [], others: []).isEmpty, "Empty turns")
    print("PASS turns: a yeah does not split a sentence, 200 random conversations keep their order while growing")
}

func downloads(_ root: URL) async throws {
    let resources = root.appendingPathComponent("http")
    try fm.createDirectory(at: resources, withIntermediateDirectories: true)
    let server = Process(), portFile = resources.appendingPathComponent("port")
    server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    server.arguments = [local("Tests/pack-server.py").path, portFile.path]
    try server.run()
    defer { server.terminate(); server.waitUntilExit() }
    for _ in 0..<100 where !fm.fileExists(atPath: portFile.path) { try await Task.sleep(nanoseconds: 20_000_000) }
    let port = try String(contentsOf: portFile, encoding: .utf8)
    let models: [[String: Any]] = ["bad","slow","long"].map { ["name": $0, "file": $0 + ".tzf", "langs": ["en"], "bytes": $0 == "slow" ? 8388608 : 7, "sha256": String(repeating: "0", count: 64)] }
    try JSONSerialization.data(withJSONObject: ["base":"http://127.0.0.1:" + port, "models": models]).write(to: resources.appendingPathComponent("packs.json"))
    let core = LiveCore(root: resources, resources: resources)
    for file in ["bad.tzf", "long.tzf"] {
        do { try await core.install(file) { _,_ in }; throw Failure("Accepted " + file) } catch CoreError.integrity {}
    }
    do { try await core.install("gone.tzf") { _,_ in }; throw Failure("Unknown pack") } catch CoreError.noPack {}
    let received = Box(0)
    let download = Task { try await core.install("slow.tzf") { n,_ in received.update { $0 = n } } }
    for _ in 0..<100 where received.get == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
    download.cancel()
    do { try await download.value; throw Failure("Published cancelled download") } catch CoreError.aborted {}
    let returned = Box(0), many = 1500
    for i in 0..<many {
        let t = Task { _ = try? await core.install("slow.tzf") { _, _ in }; returned.update { $0 += 1 } }
        if i % 2 == 1 { usleep(UInt32(i % 300)) }
        t.cancel()
    }
    for _ in 0..<250 where returned.get < many { try await Task.sleep(nanoseconds: 20_000_000) }
    try require(returned.get == many, "\(many - returned.get) of \(many) cancelled downloads hang")
    let left = try fm.contentsOfDirectory(atPath: core.store.folder.path)
    try require(received.get > 0 && left.isEmpty, "Download left something behind: \(left)")
    server.terminate(); server.waitUntilExit()
    do { try await core.install("bad.tzf") { _,_ in }; throw Failure("Installed offline") } catch CoreError.offline {}
    print("PASS downloads: damaged, oversized, offline, cancelled after", received.get, "bytes, 1500 times cancelled at once; nothing left behind")
}

func tone(_ hz: Double, _ rate: Double, from: Int, count: Int) -> [Float] { (0..<count).map { Float(0.5 * sin(2 * .pi * hz * Double(from + $0) / rate)) } }

/// Hours of blocks on a fake clock. Real crystals are off by up to 100 ppm; 1500 ppm over 12 minutes drifts as far as
/// 100 ppm over 3 hours.
func drift(_ store: Store) throws {
    let origin = 100.0, seconds = 720.0
    let journal = try Journal(store, call: true, origin: origin), result = Box([Speaker: String]())
    defer { try? fm.removeItem(at: journal.dir) }
    var errors = [Error?](repeating: nil, count: 2)
    errors.withUnsafeMutableBufferPointer { errors in
        nonisolated(unsafe) let errors = errors
        DispatchQueue.concurrentPerform(iterations: 2) { lane in
            let side = Speaker.allCases[lane], track = journal.tracks[side]!, nominal = [48000.0, 44100.0][lane]
            let real = nominal * (lane == 0 ? 1.0015 : 0.9985), n = 512
            // A 1 kHz tone in real time, timestamps with half a millisecond of jitter.
            for k in 0..<Int(seconds * real) / n {
                let x = tone(1000, real, from: k * n, count: n)
                track.append(x, rate: nominal, at: origin + Double(k * n) / real + 0.0005 * sin(Double(k) * 1.7))
            }
            do {
                let end = track.state.count, skew = Double(end) - seconds * 16000
                try require(abs(skew) < 600, "\(side) ended \(skew) frames off")
                // Clicks and holes would break the tone: every short window must keep its energy, and its phase to the common clock.
                var worst = 0.0, quietest = 1.0
                for at in stride(from: 32000, to: end - 1600, by: 80000) {
                    let y = try track.read(from: at, count: 1600)
                    var re = 0.0, im = 0.0, e = 0.0
                    for (i, v) in y.enumerated() { let a = 2 * .pi * 1000 * Double(at + i) / 16000; re += Double(v) * sin(a); im += Double(v) * cos(a); e += Double(v * v) }
                    worst = max(worst, abs(atan2(im, re)) / (2 * .pi)); quietest = min(quietest, (re * re + im * im).squareRoot() / 800 / 0.5)
                    try require(abs((e / 1600).squareRoot() - 0.3535) < 0.01, "\(side) lost sound at \(at / 16000) s")
                }
                try require(worst < 0.35 && quietest > 0.97, "\(side) off by \(worst) ms, tone \(quietest)")
                result.update { $0[side] = String(format: "%.2f ms", worst) }
            } catch { errors[lane] = error }
        }
    }
    for e in errors { if let e { throw e } }
    print("PASS drift: 1500 ppm clocks with jitter for 12 minutes (as 100 ppm for 3 hours), largest error", result.get.map { "\($0) \($1)" }.sorted().joined(separator: ", "))
}

func gaps(_ store: Store) throws {
    let journal = try Journal(store, call: true, origin: 100)
    defer { try? fm.removeItem(at: journal.dir) }
    let me = journal.tracks[.me]!, other = journal.tracks[.others]!
    // Ten hours, a sound each minute; one side changes from 48 to 44.1 to 16 kHz (Bluetooth) and is padded while away.
    for minute in 0...600 {
        let at = Double(minute * 60), rate = [48000.0, 44100, 16000][minute / 201]
        me.append(tone(500, 48000, from: 0, count: 4800), rate: 48000, at: 100 + at)
        if minute % 7 == 0 { other.pad(to: Int((at - 1) * 16000)) }
        other.append(tone(500, rate, from: 0, count: Int(rate / 10)), rate: rate, at: 100 + at)
    }
    for minute in [0, 200, 201, 402, 600] {
        for t in [me, other] {
            let f = minute * 60 * 16000, x = try t.read(from: f, count: 1500), loud = x.map { $0 * $0 }.reduce(0, +) / 1500
            try require(abs(loud.squareRoot() - 0.3535) < 0.02, "\(t.side) sound missing at minute \(minute): \(loud.squareRoot())")
            if minute < 600 { try require(try t.read(from: f + 2000, count: 16000).allSatisfy { $0 == 0 }, "Gap is not silent") }
        }
    }
    print("PASS gaps: 10-hour timeline over 48, 44.1 and 16 kHz, silence filled in, one", try Track.length(me.url) * 2 / 1_000_000, "MB file")
}

func child(_ args: [String]) throws -> Process {
    let p = Process(); p.executableURL = Bundle.main.executableURL; p.arguments = args; try p.run(); return p
}
/// Records in another process and kills it outright.
func crash(_ core: LiveCore) async throws {
    let mark = core.store.root.appendingPathComponent("recorded"), p = try child(["crash", core.store.root.path, mark.path])
    for _ in 0..<500 where !fm.fileExists(atPath: mark.path) && p.isRunning { try await Task.sleep(nanoseconds: 20_000_000) }
    let dir = try String(contentsOf: mark, encoding: .utf8)
    func found() async -> RecordingFiles? { await core.unfinished().first { $0.me.path.contains(dir) } }
    let early = await found()
    try require(early == nil, "A running recording was offered as unfinished")
    kill(p.processIdentifier, SIGKILL); p.waitUntilExit()
    guard let files = await found(), let others = files.others else { throw Failure("The killed recording was not found") }
    let log = Log()
    _ = try await core.transcribe(others, lang: "en") { log.emit($0) }
    try require(log.text(.me).lowercased().contains("speech"), "Killed recording transcribes to: " + log.text(.me))
    try require(try AVAudioPlayer(contentsOf: files.me).duration > 5, "Killed recording does not play")
    try require(Track.length(files.me) == Track.length(others), "Crash while muted left unequal tracks")
    let silent = try pcm(files.me)
    try require(!silent.isEmpty && silent.allSatisfy { $0 == 0 }, "Recovered microphone was not silent")
    print("PASS crash: killed with SIGKILL while recording,", files.duration, "s found, playable and transcribed")
}
func crashing(_ root: URL, _ mark: URL, paused: Bool = false) async throws {
    let core = LiveCore(root: root, resources: local("build/Earshot.app/Contents/Resources")), now = Box(100.0)
    let rec = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", muted: !paused, clock: { now.get }) { _ in }
    let x = try pcm(english)
    for side in Speaker.allCases { let t = rec.journal.tracks[side]!; t.writer.sync { t.append(x, rate: 16000, at: 100) } }
    if paused {
        now.update { $0 = 100 + Double(x.count) / 16000 }
        _ = try await rec.pause()
        now.update { $0 = 900 }
        for t in rec.journal.tracks.values { t.writer.sync { t.append(x, rate: 16000, at: 800); t.pad(to: 800 * 16000) } }
    }
    try rec.id.uuidString.write(to: mark, atomically: true, encoding: .utf8)
    defer { withExtendedLifetime(rec) {} }
    try await Task.sleep(nanoseconds: 60_000_000_000)
}
/// A file size limit stands in for a full disk.
func full(_ root: URL) throws {
    signal(SIGXFSZ, SIG_IGN)
    let journal = try Journal(Store(root: root, resources: root), call: false, origin: 0), t = journal.tracks[.me]!
    defer { try? fm.removeItem(at: journal.dir) }
    let faults = Box([Bool]()); t.onFault = { _, e in faults.update { $0.append(e != nil) } }
    var limit = rlimit(rlim_cur: 100_000, rlim_max: rlim_t(Int64.max))
    setrlimit(RLIMIT_FSIZE, &limit)
    func add(_ k: Int) { t.append(tone(500, 16000, from: 0, count: 1600), rate: 16000, at: Double(k) / 10) }
    for k in 0..<60 { add(k) }
    let stuck = t.state
    try require(stuck.error != nil && stuck.count >= 40000, "A failed write went unnoticed")
    limit.rlim_cur = rlim_t(Int64.max); setrlimit(RLIMIT_FSIZE, &limit)
    for k in 60..<80 { add(k) }
    let kept = try t.read(from: 20000, count: 160), gap = try t.read(from: 80000, count: 160), after = try t.read(from: 100000, count: 160)
    try require(faults.get == [true, false], "Reported \(faults.get)")
    try require(t.state.error == nil && kept.contains { $0 != 0 } && gap.allSatisfy { $0 == 0 } && after.contains { $0 != 0 }, "Did not go on after the disk had room")
    print("PASS full disk: failure seen, recording goes on at the right time once there is room")
}

/// Sessions are renewed in long recordings: nothing lost or doubled, times go on.
func segments(_ core: LiveCore) throws {
    let x = try pcm(english) + [Float](repeating: 0, count: 16000), log = Log()
    let d = try LiveDecoder(core.pool, "en", .me, segment: 8 * 16000) { log.emit($0) }
    for _ in 0..<5 { for i in stride(from: 0, to: x.count, by: 1600) { try d.push(Array(x[i..<min(x.count, i + 1600)])) } }
    try d.finish()
    let words = log.words.get[.me]!.filter { $0.text != "\n" && $0.text != "\n\n" }, n = words.filter { $0.text.lowercased().hasPrefix("speech") }.count
    try require(n == 5 && zip(words, words.dropFirst()).allSatisfy { $0.start <= $1.start } && words.last!.end > Double(4 * x.count) / 16000, "Renewed sessions: " + log.text(.me))
    print("PASS long recording: sessions renewed in pauses,", words.count, "words in order")
}
/// Persian after 70 s of quiet, with English assumed at first.
func lateSpeech(_ core: LiveCore) throws {
    core.store.save("language", "en")
    let log = Log(), said = Box(""), d = try LiveDecoder(core.pool, "auto", .others) { e in
        log.emit(e); if case .language(_, let l, _) = e { said.update { $0 = l } }
    }
    let quiet = [Float](repeating: 0, count: 4096)
    for _ in 0..<(70 * 16000 / 4096) { try d.push(quiet) }
    let x = try pcm(clip)
    for i in stride(from: 0, to: x.count, by: 4096) { try d.push(Array(x[i..<min(x.count, i + 4096)])) }
    try d.finish()
    try require(said.get == "fa" && log.resets.get == 1 && (log.words.get[.others]!.first?.start ?? 0) > 69, "Late speech: \(said.get), resets \(log.resets.get), " + log.text(.others))
    var sparse = (0..<62 * 16000).map { _ in Float.random(in: -0.001...0.001) }
    for i in 0..<12000 { sparse[32000 + i] += x[45000 + i] }
    func cost(_ lang: String) throws -> Double {
        let d = try LiveDecoder(core.pool, lang, .me) { _ in }, before = usage().0
        for i in stride(from: 0, to: sparse.count, by: 4096) { try d.push(Array(sparse[i..<min(sparse.count, i + 4096)])) }
        return usage().0 - before
    }
    let plainCost = try cost("fa"), autoCost = try cost("auto")
    try require(autoCost < plainCost + 1.5, "Detection on sparse speech costs \(autoCost - plainCost) s of CPU")
    print(String(format: "PASS sparse speech: 62 s cost %.1f s of CPU, with detection %.1f s", plainCost, autoCost))
    print("PASS auto-detect live: Persian first heard after 70 s, replayed from", log.words.get[.others]!.first!.start, "s")
}
/// The engine holds all sound of a session until somebody speaks. A muted recording must not keep one session for ever,
/// also while the language is still to be detected.
func muted(_ core: LiveCore) throws {
    core.store.save("language", "en")
    let log = Log(), said = Box(""), segment = 10 * 16000, d = try LiveDecoder(core.pool, "auto", .me, segment: segment) { e in
        log.emit(e); if case .language(_, let l, _) = e { said.update { $0 = l } }
    }
    let quiet = [Float](repeating: 0, count: 4096)
    var heard = 0, longest = 0
    for _ in 0..<(65 * 16000 / 4096) { try d.push(quiet); heard += quiet.count; longest = max(longest, heard - d.offset) }
    try require(core.pool.loaded == 1, "Loaded language model on silence")
    try require(longest < segment + 4096, "One session heard \(longest / 16000) s of silence")
    let x = try pcm(clip)
    for i in stride(from: 0, to: x.count, by: 4096) { try d.push(Array(x[i..<min(x.count, i + 4096)])) }
    try d.finish()
    let letters = log.text(.me).unicodeScalars.filter { (0x0600...0x06ff).contains($0.value) }.count
    try require(said.get == "fa" && log.resets.get == 1 && letters > 50 && (log.words.get[.me]!.first?.start ?? 0) > 64, "After the silence: \(said.get), resets \(log.resets.get), " + log.text(.me))
    print("PASS muted: 65 s of silence in sessions of at most", longest / 16000, "s, then Persian detected with all its words")
}
/// Recognition fails once and recovers; fails for good on the other side and the audio is still delivered.
func failing(_ core: LiveCore) async throws {
    let log = Log(), failed = Box(false), now = Box(100.0), x = try pcm(english)
    let rec = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", read: { t, at, n in
        if t.side == .others, at > 30000 { throw CoreError.engine("test") }
        if t.side == .me, at > 50000, failed.update({ defer { $0 = true }; return !$0 }) { throw CoreError.engine("test") }
        return try t.read(from: at, count: n)
    }, clock: { now.get }) { log.emit($0) }
    for side in Speaker.allCases { let t = rec.journal.tracks[side]!; t.writer.sync { t.append(x, rate: 16000, at: 100) } }
    now.update { $0 = 106 }
    let files = try await rec.stop()
    try require(log.text(.me).lowercased().contains("speech") && log.resets.get == 2, "No recovery: \(log.resets.get) " + log.text(.me))
    try require(files.duration == 6 && Track.length(files.others!) == 96000, "Audio lost with the engine")
    try require(log.urgent.get.count == 2 && log.urgent.get[0].contains("stopped") && log.urgent.get[1].contains("incomplete"), "Urgent warnings: \(log.urgent.get)")
    print("PASS engine failure: restarted from disk; a lasting failure still delivers the audio")
}

func pcm(_ url: URL) throws -> [Float] {
    let f = try AVAudioFile(forReading: url)
    guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)) else { throw Failure("PCM format") }
    try f.read(into: b)
    return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
}

func simulated(_ core: LiveCore) async throws {
    let now = Box(100.0), log = Log()
    let rec = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", clock: { now.get }) { log.emit($0) }
    let x = try pcm(english)
    let me = rec.journal.tracks[.me]!, other = rec.journal.tracks[.others]!
    for i in stride(from: 0, to: x.count, by: 1024) {
        let a = Array(x[i..<min(x.count, i + 1024)]), time = 100 + Double(i) / 16000
        me.writer.sync { me.append(a, rate: 16000, at: time) }
        if i == 0 { try require(log.starts.get == 0, "Started with microphone alone") }
        let factor = i < x.count / 2 ? 3 : 2
        let up = a.flatMap { [Float](repeating: $0, count: factor) }
        other.writer.sync { other.append(up, rate: Double(16000 * factor), at: time + 0.02) }
    }
    now.update { $0 = 100 + Double(x.count) / 16000 + 0.02 }
    async let a = rec.stop(), b = rec.stop()
    let files = try await (a,b)
    try require(files.0 == files.1 && log.starts.get == 1, "Non-idempotent stop or startup")
    let first = try other.read(from: 0, count: 320)
    try require(first.allSatisfy { $0 == 0 } && me.state.count == other.state.count, "Two-track alignment")
    for s in Speaker.allCases { try require(log.text(s).lowercased().contains("speech"), "Live transcript for \(s): \(log.text(s))") }
    // The text is only in memory: until it is saved, a crash or a full disk must still leave an offer.
    var offered = await core.unfinished()
    try require(offered == [files.0], "Finished but not saved, and not offered: \(offered)")
    core.saved(RecordingFiles(me: files.0.me.deletingLastPathComponent().appendingPathComponent("deeper/me.caf"), others: nil, duration: 1))
    offered = await core.unfinished()
    try require(offered == [files.0], "Another file took the marker away")
    core.saved(files.0); offered = await core.unfinished()
    try require(offered.isEmpty && !fm.fileExists(atPath: rec.journal.marker.path) && fm.fileExists(atPath: files.0.me.path), "Saved recording still offered")
    print("PASS simultaneous speakers, injected 48→32 kHz device change, disk backlog drained,", files.0.duration, "seconds")
}

/// A few seconds of dictation in Persian while an English call is being recorded, both at real speed.
func dictation(_ core: LiveCore) async throws {
    let clock: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    let voice = try pcm(english), voiceLoop = voice + voice, persian = Array(try pcm(clip)[38000..<110000])
    /// Blocks of 10 ms at the moment they would arrive.
    @Sendable func play(_ x: [Float], _ tracks: [Track]) async throws {
        let start = clock()
        for i in stride(from: 0, to: x.count, by: 160) {
            let left = start + Double(i) / 16000 - clock()
            if left > 0 { try await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
            for t in tracks { let block = Array(x[i..<min(x.count, i + 160)]); t.writer.async { t.append(block, rate: 16000, at: start + Double(i) / 16000) } }
        }
    }
    let callLog = Log(), call = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", clock: clock) { callLog.emit($0) }
    let playing = Task { try await play(voiceLoop, Array(call.journal.tracks.values)) }
    var report = [String]()
    for (name, lang) in [("first use", "fa"), ("again", "fa"), ("auto", "auto")] {
        let log = Log(), began = Box(0.0), t0 = clock()
        let rec = try DiskRecording(pool: core.pool, sides: [.me], lang: lang, clock: clock) { e in
            if case .started = e { began.update { $0 = clock() - t0 } }
            log.emit(e)
        }
        try await play(name == "again" ? persian : Array(persian.prefix(48000)), [rec.journal.tracks[.me]!])
        let t1 = clock(), files = try await rec.stop(), took = clock() - t1
        report.append(String(format: "%@: started %.0f ms, stop %.0f ms", name, began.get * 1000, took * 1000))
        let letters = log.text(.me).unicodeScalars.filter { (0x0600...0x06ff).contains($0.value) }.count
        try require(letters > (name == "again" ? 25 : 8), "Dictation \(name): " + log.text(.me))
        try require(began.get < 0.3 && took < 1.5, "Too slow. " + report.last!)
        try fm.removeItem(at: files.me.deletingLastPathComponent())
        let left = await core.unfinished()
        try require(left.isEmpty, "A deleted dictation is offered as unfinished")
    }
    try await playing.value
    let files = try await call.stop()
    // The call's own files must hold exactly what was played, without a gap.
    for t in call.journal.tracks.values {
        let y = try t.read(from: 0, count: try Track.length(t.url))
        var best = Double.infinity, shift = 0
        for s in 0..<4000 where s + voiceLoop.count - 400 <= y.count {
            var e = 0.0
            for i in stride(from: 8000, to: 40000, by: 37) { let d = Double(y[i + s] - voiceLoop[i]); e += d * d }
            if e < best { best = e; shift = s }
        }
        var e = 0.0, p = 0.0
        for i in 400..<(voiceLoop.count - 400) { let d = Double(y[i + shift] - voiceLoop[i]); e += d * d; p += Double(voiceLoop[i] * voiceLoop[i]) }
        try require(e / p < 0.05, "The call's \(t.side) changed during the dictation: \(e / p)")
    }
    for s in Speaker.allCases { try require(callLog.text(s).lowercased().components(separatedBy: "speech").count == 3, "Call words lost: " + callLog.text(s)) }
    print("PASS dictation in Persian during an English call of \(String(format: "%.1f", files.duration)) s, call unchanged;", report.joined(separator: "; "))
}
/// Models outlive a recording, and go when idle.
func idleModels(_ core: LiveCore) async throws {
    let pool = ModelPool(core.store, idle: 1), pack = try core.store.entry("fa.tzf"), before = ProcessInfo.processInfo.systemUptime
    var d: LiveDecoder? = try LiveDecoder(pool, "fa", .me) { _ in }
    let cold = ProcessInfo.processInfo.systemUptime - before
    try await Task.sleep(nanoseconds: 1_500_000_000)
    try require(pool.loaded == 1 && d != nil, "A model in use was dropped")
    d = nil
    let again = ProcessInfo.processInfo.systemUptime
    _ = try pool.model(pack)
    let warm = ProcessInfo.processInfo.systemUptime - again
    try await Task.sleep(nanoseconds: 1_500_000_000)
    try require(pool.loaded == 0, "An idle model was kept")
    print(String(format: "PASS models: loaded in %.0f ms, kept while used (then %.2f ms), dropped when idle", cold * 1000, warm * 1000))
}

/// 45 s of speech with known words and hardly a pause, made by macOS into a file.
let story = "Yesterday morning our little team packed seven boxes of old books and carried them down the narrow stairs. Nobody expected rain but dark clouds gathered over the harbour before noon. Maria called a taxi while Peter searched every room for his missing keys. The driver laughed because the keys were hanging from the front door. After lunch we visited a museum with paintings of ships and mountains and one enormous wooden horse. Children were running between the statues until a tired guard asked them to sit. Later the train to the northern coast was cancelled so everyone walked back along the river. We bought bread cheese and two green apples from a friendly farmer. In the evening my brother cooked soup and told stories about his first job at the airport."
func nonstop(_ root: URL) throws -> [Float] {
    let file = root.appendingPathComponent("story.wav"), p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    p.arguments = ["-v", "Samantha", "-o", file.path, "--data-format=LEI16@16000", story]
    try p.run(); p.waitUntilExit()
    // Without the pauses: at most 80 ms of quiet in a row.
    var out = [Float](), quiet = 0
    let x = try pcm(file)
    for i in stride(from: 0, to: x.count - 160, by: 160) {
        let e = x[i..<i + 160].reduce(Float(0)) { $0 + $1 * $1 } / 160
        quiet = e < 1e-5 ? quiet + 1 : 0
        if quiet <= 8 { out += x[i..<i + 160] }
    }
    return out
}
func plain(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init) }
/// Words of `a` not in `b` and the reverse, by longest common subsequence.
func differ(_ a: [String], _ b: [String]) -> (missing: [String], extra: [String]) {
    var t = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
    for i in a.indices.reversed() { for j in b.indices.reversed() { t[i][j] = a[i] == b[j] ? t[i + 1][j + 1] + 1 : max(t[i + 1][j], t[i][j + 1]) } }
    var i = 0, j = 0, missing = [String](), extra = [String]()
    while i < a.count || j < b.count {
        if i < a.count, j < b.count, a[i] == b[j] { i += 1; j += 1 }
        else if j == b.count || (i < a.count && t[i + 1][j] >= t[i][j + 1]) { missing.append(a[i]); i += 1 } else { extra.append(b[j]); j += 1 }
    }
    return (missing, extra)
}
/// Renews the session at many places of nonstop speech and compares with one session for all of it.
func renewals(_ core: LiveCore, _ places: Int) throws {
    let x = try nonstop(core.store.root)
    func text(_ segment: Int) throws -> [String] {
        let log = Log(), d = try LiveDecoder(core.pool, "en", .me, segment: segment) { log.emit($0) }
        for i in stride(from: 0, to: x.count, by: 1600) { try d.push(Array(x[i..<min(x.count, i + 1600)])) }
        try d.finish()
        let w = log.words.get[.me, default: []]
        try require(zip(w, w.dropFirst()).allSatisfy { $0.start <= $1.start + 0.3 }, "Times go back")
        return plain(log.text(.me))
    }
    if env["VERBOSE"] != nil {
        let url = core.store.root.appendingPathComponent("three.caf"), three = x + x + x, log = Log()
        let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]), b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: UInt32(three.count))!
        b.frameLength = b.frameCapacity; three.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: three.count) }; try f.write(from: b); f.close()
        let done = DispatchSemaphore(value: 0); Task { _ = try? await core.transcribe(url, lang: "en") { log.emit($0) }; done.signal() }; done.wait()
        print("file, three times over:", differ(plain(story + " " + story + " " + story), plain(log.text(.me))))
    }
    let whole = try text(.max / 2), base = differ(plain(story), whole)
    let results = Box([(Double, [String], [String])]())
    DispatchQueue.concurrentPerform(iterations: places) { k in
        let at = env["AT"].flatMap(Double.init) ?? 6 + 24 * Double(k) / Double(places)
        guard let words = try? text(Int(at * 16000)) else { return results.update { $0.append((at, ["failed"], [])) } }
        let d = differ(plain(story), words)
        results.update { $0.append((at, d.missing, d.extra)) }
    }
    let all = results.get.sorted { $0.0 < $1.0 }
    if env["VERBOSE"] != nil { print("whole: missing", base.missing, "extra", base.extra); for r in all { print(String(format: "%.1f", r.0), "missing", r.1, "extra", r.2) } }
    let worst = all.map { max($0.1.count - base.missing.count, $0.2.count - base.extra.count) }.max()!
    let mean = all.map { Double($0.1.count) }.reduce(0, +) / Double(all.count)
    try require(worst <= 3, "A renewal lost or doubled words: worst \(worst)")
    print(String(format: "PASS renewals: %d places in %.0f s of nonstop speech; %d of %d words wrong without a renewal, %.1f on average with, never more than %d extra", places, Double(x.count) / 16000, base.missing.count, plain(story).count, mean, worst))
}

/// Stands in for the devices: sound only from some sides.
final class Partly: SoundSource, @unchecked Sendable {
    let tracks: [Track], stopped = Box(false)
    init(_ journal: Journal, _ sides: [Speaker]) { tracks = sides.compactMap { journal.tracks[$0] } }
    func start() throws {
        let begin = captureTime()
        for t in tracks { DispatchQueue.global().async { [stopped] in
            for k in 0... { if stopped.get { return }; t.writer.async { t.append(tone(300, 16000, from: 0, count: 160), rate: 16000, at: begin + Double(k) / 100) }; usleep(10000) }
        } }
    }
    func mute(_ on: Bool) -> Bool { true }
    func stop(_ side: Speaker) -> Bool { stopped.update { $0 = true }; return true }
}
/// The last device block is still in flight when the user presses mute.
final class CallInput: SoundSource, @unchecked Sendable {
    let me: Track, other: Track
    var onStop: (@Sendable () -> Void)?
    let closed = Box(Set<Speaker>()), changes = Box([Bool]()), pending = Box<(@Sendable () -> Void)?>(nil)
    init(_ journal: Journal) { me = journal.tracks[.me]!; other = journal.tracks[.others]! }
    func start() {
        changes.update { $0.append(me.muted) }
        for track in me.muted ? [other] : [me, other] {
            track.writer.sync { track.append([Float](repeating: 0.1, count: 1600), rate: 16000, at: track.origin) }
        }
    }
    func mute(_ on: Bool) -> Bool {
        if on { pending.update { let block = $0; $0 = nil; return block }?() }
        changes.update { $0.append(on) }
        return true
    }
    func stop(_ side: Speaker) -> Bool { closed.update { _ = $0.insert(side) }; if side == .me { onStop?() }; return true }
}

private func until(_ condition: () -> Bool, _ why: String) async throws {
    for _ in 0..<1000 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    throw Failure(why)
}

func callMute(_ core: LiveCore) async throws {
    let now = Box(100.0), log = Log(), levels = Box([Float]())
    let replies = Box([@Sendable (Bool) -> Void]()), granted = Box(false), writing = Box("")
    var input: CallInput!
    let rec = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", muted: true,
        permission: { answer in
            if granted.get { answer(true) } else { replies.update { $0.append(answer) } }
        }, clock: { now.get }, emit: { e in
            if case .language(.me, let lang, _) = e { writing.update { $0 = lang } }
            if case .level(.me, let level) = e { levels.update { $0.append(level) } }
            log.emit(e)
        }) { journal, _ in input = CallInput(journal); return input }
    let mic = input.me
    try require(input.changes.get == [true] && log.starts.get == 1 && log.warnings.get.isEmpty && replies.get.isEmpty, "Muted start")
    mic.writer.sync { mic.append([Float](repeating: 1, count: 16000), rate: 16000, at: 100) }
    try require(mic.state.count == 0 && levels.get.isEmpty, "Muted input reached disk or meter")
    rec.mute(false)
    try await until({ replies.get.count == 1 }, "Permission not requested")
    rec.mute(true)
    replies.get[0](true)
    rec.mute(false)
    try await until({ replies.get.count == 2 }, "Second permission not requested")
    replies.get[1](false)
    try await until({ log.urgent.get.count == 1 }, "Missing refusal warning")
    try require(mic.muted && !input.changes.get.contains(false), "Stale grant reopened microphone")
    now.update { $0 = 101 }
    rec.mute(false)
    try await until({ replies.get.count == 3 }, "Cannot retry permission")
    replies.get[2](true)
    try await until({ input.changes.get.last == false }, "Did not resume")
    let voice = try pcm(english), end = 101 + Double(voice.count) / 16000
    now.update { $0 = end }
    input.pending.update { $0 = {
        mic.writer.sync {
            mic.append(voice + [Float](repeating: 1, count: 16000), rate: 16000, at: 101)
            mic.append([Float](repeating: 1, count: 16000), rate: 16000, at: end)
        }
    } }
    rec.mute(true)
    try await until({ log.text(.me).lowercased().contains("today") }, "Last words not committed during mute")
    try require(levels.get.last == 0 && (levels.get.max() ?? 1) < 0.35, "Muted samples reached meter")
    rec.write(.me, in: "fa")
    try await until({ writing.get == "fa" }, "Language change ignored while muted")
    granted.update { $0 = true }
    DispatchQueue.concurrentPerform(iterations: 40) { rec.mute($0.isMultiple(of: 2)) }
    rec.mute(true)
    now.update { $0 = end + 2 }
    rec.mute(false)
    try await until({ !mic.muted && input.changes.get.last == false }, "Last unmute lost")
    mic.writer.sync { mic.append([Float](repeating: 0.2, count: 16000), rate: 16000, at: end + 2) }
    now.update { $0 = end + 3 }
    let files = try await rec.stop(), changes = input.changes.get
    rec.mute(true)
    rec.mute(false)
    try require(mic.muted && changes == input.changes.get, "Mute after stop")
    let count = voice.count + 64000
    try require(Track.length(files.me) == count && Track.length(files.others!) == count, "Muted call length")
    let y = try mic.read(from: 0, count: count)
    try require(y.prefix(16000).allSatisfy { $0 == 0 } && y[(16000 + voice.count)..<(48000 + voice.count)].allSatisfy { $0 == 0 }, "Muted samples on disk")
    try require(y[count - 8000] > 0.19 && log.text(.me).lowercased().contains("speech"), "Lost pre-mute or resumed audio")
    let single = try DiskRecording(pool: core.pool, sides: [.me], lang: "en", clock: { now.get }) { _ in }
    single.mute(true)
    try require(!single.journal.tracks[.me]!.muted, "Muted a microphone-only recording")
    now.update { $0 += 0.1 }
    _ = try await single.stop()
    print("PASS call mute: permission, delayed blocks, final words, meter, toggles, resume and alignment")
}

/// Stands in for the devices of a recording that pauses: says whether they are open, and can refuse or hang when asked to open again.
final class Stage: SoundSource, @unchecked Sendable {
    let tracks: [Track], open = Box(false), rests = Box(0), proceeds = Box(0), mutes = Box(0)
    let fails = Box<Error?>(nil), gate = Box<DispatchSemaphore?>(nil), closing = Box<DispatchSemaphore?>(nil), muting = Box<DispatchSemaphore?>(nil), entered = Box(false)
    init(_ journal: Journal) { tracks = Array(journal.tracks.values) }
    func start() {
        open.update { $0 = true }
        for t in tracks where !t.muted { t.writer.sync { t.append([Float](repeating: 0.1, count: 1600), rate: 16000, at: t.origin) } }
    }
    func mute(_ on: Bool) -> Bool { mutes.update { $0 += 1 }; muting.get?.wait(); return true }
    func stop(_ side: Speaker) -> Bool { open.update { $0 = false }; return true }
    func rest(by limit: DispatchTime) -> [Speaker] {
        rests.update { $0 += 1 }
        if let closing = closing.get, closing.wait(timeout: limit) == .timedOut { return [.me] }
        open.update { $0 = false }
        return []
    }
    func proceed() throws {
        proceeds.update { $0 += 1 }
        entered.update { $0 = true }
        gate.get?.wait()
        if let error = fails.get { throw error }
        open.update { $0 = true }
    }
}

extension DiskRecording {
    /// Resume as pressed now.
    func resume() async throws { try await resume(cut) }
}
/// A recording pauses and goes on: one file, recorded time only, and nothing of the pause in it.
func paused(_ core: LiveCore) async throws {
    let voice = try pcm(english), n = voice.count, seconds = Double(n) / 16000
    func speech(_ log: Log, _ side: Speaker) -> [Double] { log.words.get[side, default: []].filter { $0.text.lowercased().hasPrefix("speech") }.map(\.start) }
    func put(_ x: [Float], _ tracks: [Track], at time: Double) { for t in tracks { t.writer.sync { t.append(x, rate: 16000, at: time) } } }
    let loud = [Float](repeating: 1, count: 16000)

    // Three stretches of speech and two long pauses. The microphone is muted for the middle one.
    let now = Box(100.0), words = Log(), asks = Box(0), granted = Box(true)
    var stage: Stage!
    let whole = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", permission: { answer in asks.update { $0 += 1 }; answer(granted.get) },
                                  clock: { now.get }, emit: { words.emit($0) }) { journal, _ in stage = Stage(journal); return stage }
    var rec = whole, log = words
    let me = rec.journal.tracks[.me]!, other = rec.journal.tracks[.others]!, both = [me, other]
    put(voice, both, at: 101)
    now.update { $0 = 101 + seconds }
    async let twice = whole.pause()
    var files = try await rec.pause(), same = try await twice
    let first = 16000 + n
    try require(files == same && files.duration == Double(first) / 16000 && me.state.count == first && other.state.count == first, "First pause at \(files.duration) s, \(me.state.count) and \(other.state.count) frames")
    try require(!stage.open.get && stage.rests.get >= 1, "The devices stayed open in a pause")
    for s in Speaker.allCases { try require(log.text(s).lowercased().contains("today"), "The last words before the pause were not written when it began: \(log.text(s))") }
    let offered = await core.unfinished()
    try require(offered.isEmpty, "A paused recording was offered as unfinished")
    // What a device still delivers, a timer that adds silence, a mute: nothing of a pause reaches the file.
    put(loud, both, at: 101 + seconds - 0.5); put(loud, both, at: 101 + seconds + 0.5)
    now.update { $0 = 480 }
    put(loud, both, at: 479); for t in both { t.writer.sync { t.pad(to: Int((480 - t.origin) * 16000)) } }
    rec.mute(true)
    try require(me.state.count == first && other.state.count == first && stage.mutes.get == 0 && (try pcm(files.me)).count == first, "Something was recorded in a pause")
    try require((try me.read(from: first - 8000, count: 8000)).allSatisfy { abs($0) < 0.9 }, "A late block changed the sound before the pause")
    now.update { $0 = 500 }
    try await rec.resume()
    try require(stage.open.get && stage.proceeds.get == 1 && me.muted && !other.muted && asks.get == 0, "Resume with the microphone muted: asked \(asks.get) times")
    put(Array(loud.prefix(1600)), both, at: 499.9)  // from before the resume, arriving after it
    put(voice, both, at: 500)
    now.update { $0 = 500 + seconds }
    files = try await rec.pause()
    let second = first + n
    try require(files.duration == Double(second) / 16000 && me.state.count == second && other.state.count == second, "Second pause at \(files.duration) s")
    rec.mute(false)
    now.update { $0 = 9000 }
    try await rec.resume()
    try require(asks.get == 1 && !me.muted && stage.mutes.get == 0, "Unmuted in a pause: asked \(asks.get) times")
    put(voice, both, at: 9000)
    now.update { $0 = 9000 + seconds }
    files = try await rec.stop()
    let end = second + n
    try require(files.duration == Double(end) / 16000 && Track.length(files.me) == end && Track.length(files.others!) == end, "Three stretches make \(files.duration) s")
    let mine = try pcm(files.me), theirs = try pcm(files.others!)
    try require(theirs[16000..<first] == theirs[first..<second] && theirs[16000..<first] == theirs[second..<end] && theirs[16000..<first].contains { abs($0) > 0.05 }, "The call is not the same sound three times")
    try require(mine[16000..<first] == mine[second..<end] && mine[16000..<first] == theirs[16000..<first] && mine[first..<second].allSatisfy { $0 == 0 }, "The muted stretch, or the time after it, is wrong")
    let said = speech(log, .others), own = speech(log, .me)
    try require(said.count == 3 && own.count == 2, "Words lost or doubled at a pause: \(log.text(.others)) | \(log.text(.me))")
    try require(abs(said[1] - said[0] - seconds) < 0.3 && abs(said[2] - said[0] - 2 * seconds) < 0.3 && abs(own[1] - own[0] - 2 * seconds) < 0.3, "Word times are not recorded time: \(said) \(own)")
    for s in Speaker.allCases { let w = log.words.get[s]!; try require(zip(w, w.dropFirst()).allSatisfy { $0.start <= $1.start } && w.last!.end <= files.duration + 0.5, "Word order on \(s)") }
    try fm.removeItem(at: files.me.deletingLastPathComponent())

    // A resume that cannot open anything leaves the pause as it was, as often as it is tried.
    now.update { $0 = 100 }; asks.update { $0 = 0 }
    let quiet = Log()
    log = quiet
    rec = try DiskRecording(pool: core.pool, sides: [.me], lang: "en", startTime: 0.4, permission: { answer in asks.update { $0 += 1 }; answer(granted.get) },
                            clock: { now.get }, emit: { quiet.emit($0) }) { journal, _ in stage = Stage(journal); return stage }
    let mic = rec.journal.tracks[.me]!
    put([Float](repeating: 0.125, count: 16000), [mic], at: 101)
    now.update { $0 = 102 }
    _ = try await rec.pause()
    stage.fails.update { $0 = CoreError.micMissing }
    now.update { $0 = 200 }
    do { try await rec.resume(); throw Failure("Resumed without a microphone") } catch CoreError.micMissing {}
    put(loud, [mic], at: 200.5)
    try require(!stage.open.get && stage.rests.get == 2 && mic.state.count == 32000, "After a failed resume: \(mic.state.count) frames")
    granted.update { $0 = false }; now.update { $0 = 300 }
    do { try await rec.resume(); throw Failure("Resumed without permission") } catch CoreError.micDenied {}
    try require(stage.proceeds.get == 1 && mic.state.count == 32000, "A refused permission opened something")
    granted.update { $0 = true }; stage.fails.update { $0 = nil }
    let hung = DispatchSemaphore(value: 0)
    stage.gate.update { $0 = hung }; now.update { $0 = 350 }
    var t0 = captureTime()
    do { try await rec.resume(); throw Failure("Resumed with a device that hangs") } catch CoreError.engine {}
    try require(captureTime() - t0 < 3 && mic.state.count == 32000, "A device that hangs while opening: \(captureTime() - t0) s")
    put(loud, [mic], at: 350.5)
    hung.signal(); stage.gate.update { $0 = nil }
    same = try await rec.pause()
    try require(same.duration == 2 && mic.state.count == 32000, "Still paused, at \(same.duration) s")
    now.update { $0 = 400 }
    try await rec.resume(); try await rec.resume()
    put([Float](repeating: 0.25, count: 16000), [mic], at: 400)
    now.update { $0 = 401 }
    files = try await rec.stop()
    var x = try pcm(files.me)
    try require(files.duration == 3 && x.count == 48000 && abs(x[24000] - 0.125) < 0.01 && abs(x[40000] - 0.25) < 0.01 && x.allSatisfy { $0 < 0.5 }, "After three failed resumes and a good one: \(files.duration) s")
    try require(log.urgent.get.isEmpty && log.behind.get == 0, "Warnings in a pause: \(log.urgent.get)")
    do { _ = try await rec.pause(); throw Failure("Paused a recording that has ended") } catch is CancellationError {}
    try fm.removeItem(at: files.me.deletingLastPathComponent())
    // A call whose microphone is refused does not go on without my side unasked: as at Record, it does not begin. Muted, it does.
    granted.update { $0 = false }; now.update { $0 = 100 }
    var call = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", startTime: 2, permission: { $0(granted.get) }, clock: { now.get }, emit: { quiet.emit($0) }) { journal, _ in stage = Stage(journal); return stage }
    var myside = call.journal.tracks[.me]!, theirs2 = call.journal.tracks[.others]!
    now.update { $0 = 101 }
    _ = try await call.pause()
    do { try await call.resume(); throw Failure("A call resumed without the microphone it was recording") } catch CoreError.micDenied {}
    try require(!stage.open.get && stage.proceeds.get == 0 && myside.state.count == 16000 && log.urgent.get.isEmpty, "A refused microphone at resume: \(stage.proceeds.get) openings")
    call.mute(true); try await call.resume()
    try require(stage.open.get && myside.muted && !theirs2.muted, "Muted, the call did not go on")
    // Muted while the devices open again: what is said after it must not be kept, as the window says.
    granted.update { $0 = true }
    call.mute(false); try await until({ !myside.muted }, "Unmute")
    now.update { $0 = 102 }
    _ = try await call.pause()
    var gateway = DispatchSemaphore(value: 0)
    stage.gate.update { $0 = gateway }; stage.entered.update { $0 = false }
    let muting = call
    async let slow: Void = muting.resume()
    try await until({ stage.entered.get }, "The devices never began to open")
    call.mute(true); now.update { $0 = 200 }
    gateway.signal(); stage.gate.update { $0 = nil }
    try await slow
    put(loud, [myside, theirs2], at: 200); now.update { $0 = 201 }
    try await until({ theirs2.state.count >= 48000 - 16 }, "The call was not recorded after the resume")
    myside.writer.sync {}
    try require(myside.muted && (try myside.read(from: 0, count: myside.state.count)).allSatisfy { $0 < 0.5 }, "Muted while the devices opened, and my side was recorded")
    // A pause asked for while the devices open is the later press: the resume gives way and nothing is recorded.
    now.update { $0 = 202 }
    var cut = try await call.pause()
    gateway = DispatchSemaphore(value: 0); stage.gate.update { $0 = gateway }; stage.entered.update { $0 = false }
    async let giving: Void = muting.resume()
    try await until({ stage.entered.get }, "The devices never began to open")
    call.hold()
    gateway.signal(); stage.gate.update { $0 = nil }
    do { try await giving; throw Failure("A resume went on after a later pause") } catch is CancellationError {}
    put(loud, [theirs2], at: 203)
    let again2 = try await call.pause()
    try require(again2 == cut && !stage.open.get && theirs2.state.count == Int(cut.duration * 16000), "After a pause during a resume: open \(stage.open.get), \(theirs2.state.count) frames")
    // The microphone hangs in a mute: Pause still closes the call's sound and returns, and Resume is not held up by it.
    call.mute(false); try await call.resume(); try await until({ !myside.muted }, "Unmute")
    let hangs = DispatchSemaphore(value: 0)
    stage.muting.update { $0 = hangs }
    call.mute(true)
    try await until({ stage.mutes.get >= 1 }, "Mute never reached the device")
    t0 = captureTime()
    now.update { $0 = 204 }
    cut = try await call.pause()
    try require(captureTime() - t0 < 3 && !stage.open.get, "A microphone that hangs in a mute held the pause: \(captureTime() - t0) s, open \(stage.open.get)")
    try await call.resume()
    try require(captureTime() - t0 < 5 && stage.open.get, "and the resume")
    hangs.signal(); hangs.signal(); stage.muting.update { $0 = nil }
    try fm.removeItem(at: try await call.stop().me.deletingLastPathComponent())
    // A side whose reading failed has not written the words before the pause: the pause says so, and never waits for it.
    let broken = Log()
    now.update { $0 = 100 }
    call = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", permission: { $0(true) }, read: { t, at, n in
        if t.side == .others { throw CoreError.engine("test") }
        return try t.read(from: at, count: n)
    }, clock: { now.get }, emit: { broken.emit($0) }) { journal, _ in stage = Stage(journal); return stage }
    myside = call.journal.tracks[.me]!; theirs2 = call.journal.tracks[.others]!
    put(voice, [myside, theirs2], at: 101)
    try await until({ broken.urgent.get.contains { $0.contains("stopped") } }, "The reader did not give up")
    now.update { $0 = 101 + seconds }
    t0 = captureTime()
    _ = try await call.pause()
    try require(captureTime() - t0 < 10 && broken.behind.get > 0 && broken.text(.me).lowercased().contains("today"), "A pause with a failed reader: behind \(broken.behind.get) after \(captureTime() - t0) s")
    try await Task.sleep(nanoseconds: 400_000_000)  // the side that works goes on saying that it is not behind
    try require(broken.behind.get > 0, "The side that reads took the mark from the side that does not")
    // Resume asked for, then Pause cuts before that resume has begun: it belongs to the earlier cut and opens nothing.
    let asked = call.cut
    call.hold()
    do { try await call.resume(asked); throw Failure("A resume lifted a cut that was made after it was asked for") } catch is CancellationError {}
    put(loud, [myside], at: now.get + 1)
    try require(!stage.open.get && myside.state.count == 16000 + n, "After a resume that came too late: open \(stage.open.get), \(myside.state.count) frames")
    // The end is a cut too, made at once: what is said until the rest has its turn is not recorded.
    try await call.resume()
    put(Array(loud.prefix(8000)), [myside, theirs2], at: now.get); now.update { $0 += 0.5 }
    call.hold()
    put(loud, [myside, theirs2], at: now.get); now.update { $0 += 30 }
    let ended2 = try await call.stop()
    try require(ended2.duration == Double(16000 + n + 8000) / 16000 && Track.length(ended2.me) == 16000 + n + 8000, "Sound after the cut of Stop was recorded: \(ended2.duration) s")
    try fm.removeItem(at: ended2.me.deletingLastPathComponent())
    // A disk that does not answer: the pause still ends, keeps its cut, says that the text may be incomplete, and
    // neither Resume nor Stop waits for it.
    let slowDisk = Log(), disk = DispatchSemaphore(value: 0)
    now.update { $0 = 100 }
    call = try DiskRecording(pool: core.pool, sides: [.me], lang: "en", drainTime: 0.6, startTime: 2, permission: { $0(true) }, clock: { now.get }, emit: { slowDisk.emit($0) }) { journal, _ in stage = Stage(journal); return stage }
    myside = call.journal.tracks[.me]!
    put([Float](repeating: 0.125, count: 16000), [myside], at: 101)
    let stuck = myside
    stuck.writer.async { disk.wait() }
    now.update { $0 = 102 }
    t0 = captureTime()
    cut = try await call.pause()
    try require(captureTime() - t0 < 4 && cut.duration == 2 && slowDisk.behind.get > 0 && slowDisk.urgent.get.count == 1 && !stage.open.get, "A pause with a stuck writer: \(captureTime() - t0) s, behind \(slowDisk.behind.get), \(slowDisk.urgent.get)")
    try await Task.sleep(nanoseconds: 400_000_000)  // its reader waits at what was written before, and says that it is not behind
    try require(slowDisk.behind.get > 0, "A reader that never reached the cut took the mark away")
    now.update { $0 = 300 }
    try await call.resume()
    try require(captureTime() - t0 < 6 && stage.open.get, "A stuck writer held up the resume")
    disk.signal()
    put([Float](repeating: 0.25, count: 16000), [myside], at: 300); now.update { $0 = 301 }
    let kept2 = try await call.stop(), y2 = try pcm(kept2.me)
    try require(kept2.duration == 3 && y2.count == 48000 && abs(y2[24000] - 0.125) < 0.01 && abs(y2[40000] - 0.25) < 0.01, "After the disk answered again: \(kept2.duration) s")
    try fm.removeItem(at: kept2.me.deletingLastPathComponent())
    // The app of the call has quit, before the pause or in it: Resume says so and stays paused.
    let there = Box(true), taps2 = Box(0), mics2 = Box(0), quit = Log(), unplugged = Box(false)
    let chosen = try await Task.detached {
        try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", drainTime: 1, startTime: 3, wait: 1, permission: { $0(true) }, emit: { quit.emit($0) }) { journal, emit in
            Hardware(journal, selected: ["test.call"], allowed: { true }, running: { ProcessList(apps: there.get ? [AudioApp(bundleID: "test.call", name: "Test Call", playing: true)] : [], entries: []) }, openMic: { _, _, _, _ in
                if unplugged.get { throw CoreError.micMissing }
                let t = journal.tracks[.me]!; t.writer.sync { t.append([Float](repeating: 0.1, count: 1600), rate: 16000, at: captureTime()) }
                return Line(mics2)
            }, openTap: { _, _, _, _ in
                let t = journal.tracks[.others]!; t.writer.sync { t.append([Float](repeating: 0.1, count: 1600), rate: 16000, at: captureTime()) }
                return Line(taps2)
            }, emit: emit)
        }
    }.value
    there.update { $0 = false }
    try await until({ quit.urgent.get.contains { $0.contains("Test Call quit") } }, "Quitting was not noticed")
    _ = try await chosen.pause()
    do { try await chosen.resume(); throw Failure("Resumed although the app of the call had quit before the pause") } catch CoreError.engine(let why) { try require(why.contains("Test Call is closed"), why) }
    try require(taps2.get == 0 && mics2.get == 0, "A refused resume left a device open")
    there.update { $0 = true }
    try await chosen.resume()
    try require(taps2.get == 1 && mics2.get == 1, "With the app open again it did not resume")
    // The microphone is unplugged in the pause of an unmuted call: both sides were asked for, so it does not go on with one.
    _ = try await chosen.pause()
    unplugged.update { $0 = true }
    do { try await chosen.resume(); throw Failure("An unmuted call resumed without its microphone") } catch CoreError.micMissing {}
    try require(taps2.get == 0 && mics2.get == 0, "A resume without the microphone left the call's sound open")
    chosen.mute(true); try await chosen.resume()
    try require(taps2.get == 1 && mics2.get == 0, "Muted, the call alone did not resume")
    try fm.removeItem(at: try await chosen.stop().me.deletingLastPathComponent())

    // Pause, resume and stop from several places at once, in every order: always one whole file of the same length.
    for round in 0..<24 {
        let fixed = Box(100.0)
        let r = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", drainTime: 1, clock: { fixed.get }, emit: { _ in }) { journal, _ in stage = Stage(journal); return stage }
        let s = stage!, tracks = Array(r.journal.tracks.values)
        put([Float](repeating: 0.125, count: 14400), tracks, at: 100.1)
        fixed.update { $0 = 101 }
        if round % 3 == 2 { let slow = DispatchSemaphore(value: 0); s.closing.update { $0 = slow }; DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { slow.signal(); slow.signal(); slow.signal(); slow.signal() } }
        let done = try await withThrowingTaskGroup(of: RecordingFiles?.self) { group in
            for step in 0..<6 {
                let act = (round / 2 + step * (round % 5 + 1)) % 3
                group.addTask {
                    if act == 0 { _ = try? await r.pause() } else if act == 1 { try? await r.resume() } else if round % 2 == 0 { return try await r.stop() }
                    return nil
                }
                if step % 2 == 1 { await Task.yield() }
            }
            var all = [RecordingFiles]()
            for try await f in group { if let f { all.append(f) } }
            return all
        }
        t0 = captureTime()
        let last = try await r.stop()
        try? await r.resume(); r.mute(true)
        x = try pcm(last.me)
        try require(done.allSatisfy { $0 == last } && last.duration == 1 && Track.length(last.others!) == 16000 && x.count == 16000 && abs(x[8000] - 0.125) < 0.01, "Round \(round): \(last.duration) s, \(x.count) frames")
        try require(!s.open.get && captureTime() - t0 < 4, "Round \(round) left the devices open")
        try fm.removeItem(at: last.me.deletingLastPathComponent())
    }

    // The real device code with devices of our own, at real speed: closed in a pause whatever happens, and its time is not counted.
    let mics = Box(0), taps = Box(0), opening = Box<DispatchSemaphore?>(nil), devices = Log()
    let real = try await Task.detached {
        try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", drainTime: 1, startTime: 2, wait: 1, permission: { $0(true) }, emit: { devices.emit($0) }) { journal, emit in
            Hardware(journal, selected: [], allowed: { true }, openMic: { _, _, _, _ in
                opening.get?.wait()
                let t = journal.tracks[.me]!; t.writer.sync { t.append([Float](repeating: 0.1, count: 1600), rate: 16000, at: captureTime()) }
                return Line(mics)
            }, openTap: { _, _, _, _ in
                let t = journal.tracks[.others]!; t.writer.sync { t.append([Float](repeating: 0.1, count: 1600), rate: 16000, at: captureTime()) }
                return Line(taps)
            }, emit: emit)
        }
    }.value
    let began = real.journal.tracks[.me]!.origin
    try await Task.sleep(nanoseconds: 2_700_000_000)
    let stoodAt = captureTime(), half = try await real.pause(), frames = real.journal.tracks.values.map { $0.state.count }
    try require(mics.get == 0 && taps.get == 0 && frames == [frames[0], frames[0]] && abs(half.duration - (stoodAt - began)) < 0.1, "Pause with real device code: \(mics.get) and \(taps.get) open, \(half.duration) s")
    for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] { NSWorkspace.shared.notificationCenter.post(name: name, object: nil) }
    try await Task.sleep(nanoseconds: 1_600_000_000)
    try require(mics.get == 0 && taps.get == 0 && real.journal.tracks.values.allSatisfy { $0.state.count == frames[0] }, "Sleep, waking or a timer opened a device or added silence in a pause")
    let late = DispatchSemaphore(value: 0)
    opening.update { $0 = late }
    do { try await real.resume(); throw Failure("Resumed with a microphone that hangs while it opens") } catch CoreError.engine {}
    try require(taps.get == 0 && devices.leftOpen.get == [.me], "After a resume that hung: \(taps.get) taps, reported \(devices.leftOpen.get)")
    late.signal(); opening.update { $0 = nil }
    try await until({ mics.get == 0 && taps.get == 0 }, "A microphone that opened late stayed on in a pause")
    try require(real.journal.tracks.values.allSatisfy { $0.state.count == frames[0] }, "A resume that hung changed the length")
    let wentOn = captureTime()
    try await real.resume()
    try require(mics.get == 1 && taps.get == 1, "Resume opened \(mics.get) microphones and \(taps.get) taps")
    try await Task.sleep(nanoseconds: 1_200_000_000)
    let ended = captureTime(), all = try await real.stop()
    try require(mics.get == 0 && taps.get == 0 && abs(all.duration - half.duration - (ended - wentOn)) < 0.3, "Recorded \(all.duration) s for \(half.duration) s before the pauses and \(ended - wentOn) s after")
    try require(devices.leftOpen.get == [.me], "Reported as left open: \(devices.leftOpen.get)")
    try fm.removeItem(at: all.me.deletingLastPathComponent())

    // Killed outright in a pause: everything up to the pause is found, whole on both sides.
    let mark = core.store.root.appendingPathComponent("paused"), p = try child(["crash", core.store.root.path, mark.path, "paused"])
    for _ in 0..<1500 where !fm.fileExists(atPath: mark.path) && p.isRunning { try await Task.sleep(nanoseconds: 20_000_000) }
    let dir = try String(contentsOf: mark, encoding: .utf8)
    kill(p.processIdentifier, SIGKILL); p.waitUntilExit()
    guard let left = await core.unfinished().first(where: { $0.me.path.contains(dir) }), let others = left.others else { throw Failure("The recording killed in a pause was not found") }
    try require(left.duration == seconds && Track.length(left.me) == n && Track.length(others) == n, "Killed in a pause: \(left.duration) s of \(seconds)")
    let again = Log()
    _ = try await core.transcribe(others, lang: "en") { again.emit($0) }
    try require(again.text(.me).lowercased().contains("today") && (try AVAudioPlayer(contentsOf: left.me).duration) > 5, "Killed in a pause, it reads: " + again.text(.me))
    print(String(format: "PASS pause: three stretches and two pauses make one file of %.2f s with every word once and on time; failed resumes, a refused microphone, devices that hang, 24 orders of pause, resume and stop, sleep, and a kill in a pause", Double(end) / 16000))
}

func boundedStop(_ core: LiveCore) async throws {
    let now = Box(0.0), samples = [Float](repeating: 0.125, count: 1600)
    func another() async throws {
        let rec = try DiskRecording(pool: core.pool, sides: [.me], lang: "en", clock: { 0 }) { _ in }
        let mic = rec.journal.tracks[.me]!
        mic.writer.sync { mic.append(samples, rate: 16000, at: 0) }
        let files = try await rec.stop()
        try require(files.duration > 0.09, "Next recording failed")
    }
    // A driver delivers its last buffer, then never comes back until after the next recording.
    let release = DispatchSemaphore(value: 0), done = Box(false), log = Log(), levels = Box([Float]())
    defer { release.signal() }
    let rec = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", drainTime: 0.6,
        clock: { now.get }, emit: { e in
            if case .level(_, let level) = e { levels.update { $0.append(level) } }
            log.emit(e)
        }) { journal, emit in
            let input = CallInput(journal), tracks = Array(journal.tracks.values)
            input.onStop = {
                for track in tracks {
                    track.writer.sync {
                        track.append(samples + [Float](repeating: 1, count: 1600), rate: 16000, at: 0.9)
                        track.append([Float](repeating: 1, count: 1600), rate: 16000, at: 1)
                        track.pad(to: 32000)
                    }
                }
                release.wait()
                for track in tracks { track.writer.sync { track.append(samples, rate: 16000, at: 0.8); track.pad(to: 32000) } }
                emit(.warning("late driver", urgent: true))
                done.update { $0 = true }
            }
            return input
        }
    now.update { $0 = 1 }
    let start = captureTime()
    async let a = rec.stop(), b = rec.stop()
    let (files, same) = try await (a, b)
    try require(files == same && files.duration == 1 && captureTime() - start < 5, "Hung driver blocked stop or changed length")
    try require((levels.get.max() ?? 1) < 0.14, "Post-stop sound")
    try require(log.leftOpen.get == [.me] && (rec.source as? CallInput)?.closed.get == [.me, .others], "A microphone that hangs: reported \(log.leftOpen.get)")
    try await another()
    release.signal()
    try await until({ done.get }, "Driver never closed")
    try require(log.warnings.get.isEmpty, "Late driver event: \(log.warnings.get)")
    for track in rec.journal.tracks.values {
        let x = try pcm(track.url)
        try require(x.count == 16000 && x[15000] > 0.12 && x.max()! < 0.16, "Cutoff missed on \(track.side)")
    }
    // A slow writer still drains. If it misses the deadline leave its marker until recovery.
    for blocked in [false, true] {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        now.update { $0 = 0 }
        let call = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", drainTime: 0.6, clock: { now.get }) { _ in }
        let track = call.journal.tracks[.me]!
        track.writer.async { gate.wait(); track.append(samples, rate: 16000, at: 0) }
        now.update { $0 = 0.2 }
        if !blocked { DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { gate.signal() } }
        let before = captureTime()
        do {
            let saved = try await call.stop()
            try require(!blocked && Track.length(saved.me) == 3200 && Track.length(saved.others!) == 3200 && (try pcm(saved.me))[800] > 0.12, "Slow writer lost audio")
        } catch CoreError.engine where blocked {
            core.saved(RecordingFiles(me: track.url, others: nil, duration: 0.2))
            try require(fm.fileExists(atPath: call.journal.marker.path), "Failed save dropped marker")
        }
        try require(captureTime() - before < 4, "Writer blocked stop")
        try await another()
        gate.signal()
        if blocked {
            var found = false
            for _ in 0..<200 {
                found = await core.unfinished().contains { $0.me == track.url }
                if found { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try require(found, "Failed save not offered after writer recovered")
        }
    }
    let reader = DispatchSemaphore(value: 0), entered = Box(false), late = Log(), events = Box(0)
    defer { reader.signal() }
    let slow = try DiskRecording(pool: core.pool, sides: [.me], lang: "en", patience: 0.05, read: { _, _, _ in
        entered.update { $0 = true }; reader.wait(); throw CoreError.engine("late error")
    }, clock: { 0 }) { e in events.update { $0 += 1 }; late.emit(e) }
    let track = slow.journal.tracks[.me]!
    track.writer.sync { track.append(samples, rate: 16000, at: 0) }
    try await until({ entered.get }, "Reader never entered")
    let before = captureTime(), saved = try await slow.stop(), count = events.get
    try require(captureTime() - before < 3 && saved.duration > 0 && late.behind.get > 0 && late.urgent.get.count == 1, "Stuck reader did not leave incomplete text")
    try await another()
    reader.signal()
    try await Task.sleep(nanoseconds: 300_000_000)
    try require(count == events.get && late.behind.get > 0, "Late reader events")
    print("PASS bounded stop: driver, slow and stuck writers, recovery, stuck reader, concurrent stop and next recordings")
}

/// Stands in for one device. Counts how many are open.
final class Line: Device, @unchecked Sendable {
    let open: Box<Int>, gate: DispatchSemaphore?, refuses: Bool, silent: Bool
    /// `silent`: it delivers nothing, so it is replaced.
    init(_ open: Box<Int>, hangs gate: DispatchSemaphore? = nil, refuses: Bool = false, silent: Bool = false) {
        self.open = open; self.gate = gate; self.refuses = refuses; self.silent = silent; open.update { $0 += 1 }
    }
    var heard: Double { silent ? 0 : captureTime() }
    func takeLost() -> Int { 0 }
    func stop() -> Bool { gate?.wait(); open.update { $0 -= 1 }; return !refuses }
}
/// Devices that hang while they open or close. Real ones are never touched.
func hanging(_ core: LiveCore) async throws {
    func folders() throws -> Int { try fm.contentsOfDirectory(atPath: core.store.recordings.path).count }
    let voice = [Float](repeating: 0.1, count: 1600)
    func sound(_ tracks: [Track]) { for t in tracks { t.writer.sync { t.append(voice, rate: 16000, at: t.origin) } } }
    /// Runs start() of the real device code with these devices. `hang`: the microphone hangs while it opens.
    func record(_ log: Log, mics: Box<Int>, taps: Box<Int>, hang: DispatchSemaphore? = nil, closing: DispatchSemaphore? = nil, heard: Bool = false, asks: Box<Bool>? = nil, tapHangs: DispatchSemaphore? = nil, refuses: Bool = false, silent: Bool = false, startTime: Double = 10) -> Task<DiskRecording, Error> {
        Task.detached {
            try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", drainTime: 1, startTime: startTime, wait: 1, emit: { log.emit($0) }) { journal, emit in
                Hardware(journal, selected: [], allowed: { asks?.get == true ? nil : true }, openMic: { _, _, _, _ in
                    if heard { sound([journal.tracks[.me]!]) }
                    hang?.wait()
                    if !heard { sound([journal.tracks[.me]!]) }
                    return Line(mics, hangs: closing, refuses: refuses, silent: silent)
                }, openTap: { _, _, _, _ in
                    let line = Line(taps, refuses: refuses, silent: silent)
                    while asks?.get == true { usleep(10000) }
                    tapHangs?.wait()
                    sound([journal.tracks[.others]!]); return line
                }, emit: emit)
            }
        }
    }
    // The microphone hangs while it opens, before any sound: the start ends by itself, closes the tap and says what is left.
    var log = Log(), mics = Box(0), taps = Box(0), gate = DispatchSemaphore(value: 0), t0 = captureTime()
    do { _ = try await record(log, mics: mics, taps: taps, hang: gate, startTime: 0.5).value; throw Failure("A start that hangs returned") } catch CoreError.engine {}
    try require(captureTime() - t0 < 3 && taps.get == 0 && log.leftOpen.get == [.me] && log.starts.get == 0, "Hanging start: \(captureTime() - t0) s, taps \(taps.get), \(log.leftOpen.get)")
    try require(try folders() == 0, "A start that hung left its folder")
    gate.signal(); try await until({ mics.get == 0 }, "The late microphone stayed open")
    // It hangs, but sound arrives. The handle is there from the first moment: mute and stop work while start() has not returned.
    log = Log(); gate = DispatchSemaphore(value: 0)
    let heard = record(log, mics: mics, taps: taps, hang: gate, heard: true)
    try await until({ log.starts.get == 1 }, "No sound")
    guard let early = log.opened.get as? DiskRecording else { throw Failure(".started came without a recording to stop") }
    early.mute(true)
    try require(early.journal.tracks[.me]!.muted, "Mute did nothing")
    try await until({ log.leftOpen.get == [.me] }, "A microphone that is still open after mute was not reported")
    t0 = captureTime()
    let files = try await early.stop()
    try require(captureTime() - t0 < 8 && files.duration > 1 && taps.get == 0 && log.leftOpen.get == [.me, .me], "Stop during a start that hangs: \(captureTime() - t0) s, taps \(taps.get), \(log.leftOpen.get)")
    let same = try await heard.value
    try require(same === early, "Another recording came back")
    gate.signal(); try await until({ mics.get == 0 }, "The late microphone stayed open after stop")
    try fm.removeItem(at: files.me.deletingLastPathComponent())
    // Muted before the microphone has opened: it does not open, and nobody waits for it or warns.
    log = Log(); let asks = Box(true)
    let muting = record(log, mics: mics, taps: taps, asks: asks)
    try await until({ log.opened.get != nil }, "No handle while macOS asks")
    log.opened.get!.mute(true); asks.update { $0 = false }
    let quiet = try await muting.value
    try require(mics.get == 0 && taps.get == 1 && log.starts.get == 1 && log.warnings.get.isEmpty && log.leftOpen.get.isEmpty, "Mute before the microphone: \(mics.get) open, \(log.warnings.get), \(log.leftOpen.get)")
    try fm.removeItem(at: try await quiet.stop().me.deletingLastPathComponent())
    // macOS asks the user: that may take longer than the limit, and stopping meanwhile ends the start and reports nothing.
    log = Log(); asks.update { $0 = true }
    let asked = record(log, mics: mics, taps: taps, asks: asks, startTime: 0.3)
    try await Task.sleep(nanoseconds: 1_000_000_000)
    try require(log.opened.get != nil && (try folders()) == 1, "The question to the user counted as hanging")
    _ = try? await log.opened.get!.stop()
    do { _ = try await asked.value; throw Failure("A stopped start returned a recording") } catch is CancellationError {}
    asks.update { $0 = false }
    try await until({ taps.get == 0 }, "The tap opened after the answer stayed open")
    try require(mics.get == 0 && log.leftOpen.get.isEmpty && (try folders()) == 0, "After the answer: \(mics.get) open, \(log.leftOpen.get), \(try folders()) folders")
    // The user has answered, and then the driver hangs: that is no question any more.
    log = Log(); asks.update { $0 = true }; gate = DispatchSemaphore(value: 0)
    let answered = record(log, mics: mics, taps: taps, asks: asks, tapHangs: gate, startTime: 0.5), result = Box<Error?>(nil)
    Task { do { _ = try await answered.value } catch { result.update { $0 = error } } }
    try await Task.sleep(nanoseconds: 800_000_000)
    try require(result.get == nil, "The question itself had a limit")
    asks.update { $0 = false }; t0 = captureTime()
    try await until({ result.get != nil }, "A driver that hangs after the answer has no limit")
    try require(captureTime() - t0 < 4 && log.leftOpen.get == [.others] && mics.get == 0, "Hanging after the answer: \(captureTime() - t0) s, \(log.leftOpen.get)")
    gate.signal(); try await until({ taps.get == 0 }, "The late tap stayed open")
    // Stopped during the question; the answer then opens a device that hangs. Nobody waits for it any more, but it is said.
    log = Log(); asks.update { $0 = true }; gate = DispatchSemaphore(value: 0)
    let left = record(log, mics: mics, taps: taps, asks: asks, tapHangs: gate)
    try await until({ log.opened.get != nil }, "No handle")
    _ = try? await log.opened.get!.stop(); _ = try? await left.value
    try require(log.leftOpen.get.isEmpty, "Said too early: \(log.leftOpen.get)")
    asks.update { $0 = false }
    try await until({ log.leftOpen.get == [.others] }, "A tap that hangs after a late answer was not reported: \(log.leftOpen.get)")
    gate.signal(); try await until({ taps.get == 0 }, "The late tap stayed open")
    // macOS refuses to close a device that is replaced, and at sleep. The recording goes on, so it has to be said then.
    log = Log()
    let replaced = try await record(log, mics: mics, taps: taps, refuses: true, silent: true).value
    try await until({ Set(log.leftOpen.get) == [.me, .others] }, "Refused when replaced: \(log.leftOpen.get)")
    try fm.removeItem(at: try await replaced.stop().me.deletingLastPathComponent())
    log = Log()
    let asleep = try await record(log, mics: mics, taps: taps, refuses: true).value
    try require(log.leftOpen.get.isEmpty, "Reported without a reason")
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
    try await until({ Set(log.leftOpen.get) == [.me, .others] }, "Refused at sleep: \(log.leftOpen.get)")
    try fm.removeItem(at: try await asleep.stop().me.deletingLastPathComponent())
    // The microphone hangs while it closes: the tap closes at once, and stop() says so but keeps the sound.
    log = Log(); gate = DispatchSemaphore(value: 0)
    let rec = try await record(log, mics: mics, taps: taps, closing: gate).value
    async let stopped = rec.stop()
    try await Task.sleep(nanoseconds: 300_000_000)
    try require(taps.get == 0, "The tap waited for the microphone")
    let kept = try await stopped
    try require(kept.duration > 0.05 && log.leftOpen.get == [.me], "Reported \(log.leftOpen.get), kept \(kept.duration) s")
    gate.signal(); gate.signal()
    try fm.removeItem(at: kept.me.deletingLastPathComponent())
    print("PASS hanging devices: a start ends by itself, mute and stop work before it returns, one device never keeps the other open, and what stays open is said")
}
/// macOS refuses to end the callback: it may go on writing for as long as the app lives.
func refused() throws {
    final class Mac { var proc: AudioDeviceIOProc?, context: UnsafeMutableRawPointer? }
    /// Opens and drops a reader. Returns what stop() said, and the ring if it still exists.
    func run(_ stop: OSStatus, _ destroy: OSStatus, _ alive: Bool?, start: OSStatus = noErr) throws -> (closed: Bool, ring: Ring?) {
        let mac = Mac(), got = Box(0), queue = DispatchQueue(label: "refused")
        var calls = DeviceCalls()
        calls.create = { _, proc, context, id in mac.proc = proc; mac.context = context; id.pointee = proc; return noErr }
        calls.start = { _, _ in start }; calls.stop = { _, _ in stop }; calls.destroy = { _, _ in destroy }; calls.alive = { _ in alive }
        weak var ring: Ring?
        var reader = try? Reader(0, rate: 16000, queue: queue, calls: calls) { x, _, _ in got.update { $0 += x.count } }
        if reader == nil { return (true, nil) }
        ring = Unmanaged<Ring>.fromOpaque(mac.context!).takeUnretainedValue()
        let closed = reader!.stop(); reader = nil
        queue.sync {}; queue.sync {}
        if ring != nil {  // the callback goes on
            var x = [Float](repeating: 1, count: 160), time = AudioTimeStamp()
            x.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 640, mData: raw.baseAddress)), out = AudioBufferList()
                for _ in 0..<100 { _ = mac.proc!(0, &time, &list, &time, &out, &time, mac.context) }
            }
        }
        return (closed, ring)
    }
    let bad = kAudioHardwareUnspecifiedError
    var r = try run(bad, bad, true); try require(!r.closed && r.ring != nil, "Refused: said closed \(r.closed), memory kept \(r.ring != nil)")
    r = try run(bad, bad, nil); try require(!r.closed && r.ring != nil, "No answer whether the device is alive counted as gone")
    r = try run(bad, bad, false); try require(r.closed, "A device that was unplugged counted as open")
    r = try run(noErr, bad, true); try require(r.closed && r.ring != nil, "Stopped but not destroyed: the callback lost its memory")
    r = try run(noErr, noErr, true); try require(r.closed && r.ring == nil, "A normal end leaks")
    try require(DeviceCalls().alive(0x7ffffff0) == false, "A device that does not exist is alive")
    print("PASS refused: the callback keeps its memory when macOS will not end it, and only a device that is gone counts as closed")
}
/// The last frame is read but the last words never come: that is not the whole text.
func unfinishedText(_ core: LiveCore) async throws {
    let log = Log(), x = try pcm(english), tries = Box(0)
    let rec = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", end: { d in
        if tries.update({ $0 += 1; return $0 }) > 0, d.side == .others { throw CoreError.engine("test") }
        try d.finish()
    }, clock: { 0 }) { log.emit($0) }
    for t in rec.journal.tracks.values { t.writer.sync { t.append(x, rate: 16000, at: 0) } }
    _ = try await rec.stop()
    try require(log.behind.get > 0 && log.urgent.get.last?.contains("incomplete") == true, "Finishing failed, behind \(log.behind.get): \(log.urgent.get)")
    try require(log.text(.me).lowercased().contains("today"), "The other side: " + log.text(.me))
    print("PASS unfinished text: a side whose recognition cannot finish leaves the text marked incomplete")
}
/// Recovery meets a file whose length the folder does not tell: a link.
/// Dictations and recordings, finished, cancelled and failed: when each has ended, nothing of it is left in memory or among the open files.
func leaks(_ core: LiveCore) async throws {
    /// What an app keeps for a recording. The recording sends its events there, so each holds the other.
    final class Holder: @unchecked Sendable { var recording: (any Recording)? }
    func files() -> Int { (try? fm.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1 }
    let alive = Box([@Sendable () -> Bool]())
    func one(_ sides: [Speaker], _ how: Int) async throws {
        let holder = Holder()
        let start = Task.detached {
            try DiskRecording(pool: core.pool, sides: sides, lang: "en", patience: 10, drainTime: 1, wait: how == 2 ? 0.2 : 2, emit: { if case .opened(let r) = $0 { holder.recording = r } }) { journal, _ in
                Partly(journal, how == 2 ? [] : sides)
            }
        }
        if how == 1 { start.cancel() }
        guard let r = try? await start.value else { return }
        alive.update { $0.append { [weak r] in r != nil } }
        for t in r.journal.tracks.values { alive.update { $0.append { [weak t] in t != nil } } }
        if how == 0 { usleep(150_000) }
        _ = try await r.stop()
    }
    try await one([.me], 0)  // the model is loaded and stays
    usleep(1_500_000)
    let before = files(), seen = alive.get.count
    for i in 0..<50 { try await one([.me], i % 3) }
    for i in 0..<10 { try await one(Speaker.allCases, i % 3) }
    var left = 0, open = 0
    for _ in 0..<100 {
        left = alive.get.filter { $0() }.count; open = files()
        if left == 0, open <= before { break }
        usleep(100_000)
    }
    try require(alive.get.count - seen >= 40, "Too few recordings ran: \(alive.get.count - seen) objects")
    try require(left == 0, "\(left) of \(alive.get.count) recordings and tracks are still in memory")
    try require(open <= before, "\(open) files are open, \(before) before")
    print("PASS leaks: 50 dictations and 10 calls, finished, cancelled and failed, leave no recording, no track and no open file (\(open) open, \(before) before)")
}

func unequal(_ core: LiveCore) async throws {
    func make(_ me: Int, _ others: Int) throws -> URL {
        let dir = core.store.recordings.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, n) in [("me", me), ("others", others)] { try (Track.header + Data(count: n * 2)).write(to: dir.appendingPathComponent(name + ".caf")) }
        try Data().write(to: dir.appendingPathComponent("open"))
        return dir
    }
    let link = try make(32000, 16000), long = core.store.root.appendingPathComponent("long.caf"), me = link.appendingPathComponent("me.caf")
    try fm.moveItem(at: me, to: long); try fm.createSymbolicLink(at: me, withDestinationURL: long)
    var found = await core.unfinished()
    try require(try Track.length(long) == 32000 && Track.length(link.appendingPathComponent("others.caf")) == 32000 && found.first?.duration == 2, "Recovery cut the longer track to \(try Track.length(long)) frames")
    // Not readable at all: left alone, and the other side is still offered.
    try fm.removeItem(at: link)
    let closed = try make(32000, 16000), shut = closed.appendingPathComponent("me.caf")
    try fm.setAttributes([.posixPermissions: 0o200], ofItemAtPath: shut.path)
    found = await core.unfinished()
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: shut.path)
    try require(try Track.length(shut) == 32000 && found.count == 1, "A track that cannot be read was cut to \(try Track.length(shut)) frames")
    print("PASS unequal tracks: recovery only ever makes a track longer, and leaves one alone that it cannot read")
}
func missingSide(_ core: LiveCore) async throws {
    for works in Speaker.allCases {
        let log = Log(), t0 = captureTime()
        let rec = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", wait: 0.5, emit: { log.emit($0) }) { journal, _ in Partly(journal, [works]) }
        try require(log.starts.get == 1 && log.urgent.get.count == 1 && captureTime() - t0 < 1.5, "\(works) alone: started \(log.starts.get), \(log.warnings.get)")
        try await Task.sleep(nanoseconds: 300_000_000)
        let files = try await rec.stop()
        try require(files.duration > 0.7 && Track.length(files.me) == Track.length(files.others!) && log.starts.get == 1, "Recording with \(works) alone")
        try fm.removeItem(at: files.me.deletingLastPathComponent())
    }
    let log = Log()
    do { _ = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", wait: 0.3, emit: { log.emit($0) }) { journal, _ in Partly(journal, []) }; throw Failure("Began without any sound") } catch CoreError.engine {}
    try require(log.starts.get == 0 && (try fm.contentsOfDirectory(atPath: core.store.recordings.path)).isEmpty, "A recording without sound left something behind")
    // Cancelled while it waits for sound: the devices are closed at once and nothing is left.
    let silent = Box<Partly?>(nil), t1 = captureTime()
    let task = Task.detached { try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "en", wait: 20, emit: { log.emit($0) }) { j, _ in let p = Partly(j, [.me]); silent.update { $0 = p }; return p } }
    try await Task.sleep(nanoseconds: 300_000_000); task.cancel()
    do { _ = try await task.value; throw Failure("A cancelled start still returned a recording") } catch is CancellationError {}
    try require(captureTime() - t1 < 1 && silent.get?.stopped.get == true && (try fm.contentsOfDirectory(atPath: core.store.recordings.path)).isEmpty, "A cancelled start kept its device or its folder")
    print("PASS missing side: one side alone starts with a warning and stops normally; none at all is an error and leaves nothing")
}
func ring() throws {
    let ring = Ring(size: 1 << 12), n = 100
    /// Two buffers, one with two channels: 3 channels that average to the frame's number.
    let a = UnsafeMutablePointer<Float>.allocate(capacity: 2 * n), b = UnsafeMutablePointer<Float>.allocate(capacity: n), list = AudioBufferList.allocate(maximumBuffers: 2)
    list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(8 * n), mData: a); list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(4 * n), mData: b)
    func push(_ k: Int) { for i in 0..<n { let v = Float((k * n + i) % 1000); a[2 * i] = v - 3; a[2 * i + 1] = v + 1; b[i] = v + 2 }; ring.push(list.unsafePointer, at: UInt64(k)) }
    let total = 200_000, seen = Box((blocks: 0, bad: 0, order: -1)), finished = Box(false)
    let reading = DispatchQueue.global(), done = DispatchSemaphore(value: 0)
    func take() -> Bool {
        guard let (x, host) = ring.pop() else { return false }
        seen.update { s in
            s.blocks += 1
            if Int(host) <= s.order || x.count != n || x.indices.contains(where: { abs(x[$0] - Float((Int(host) * n + $0) % 1000)) > 0.01 }) { s.bad += 1 }
            s.order = Int(host)
        }
        return true
    }
    reading.async { while !finished.get { while take() {}; }; while take() {}; done.signal() }
    for k in 0..<total { push(k) }
    finished.update { $0 = true }; done.wait()
    let lost = ring.takeLost()
    try require(seen.get.bad == 0 && seen.get.blocks + lost == total, "Ring: \(seen.get), lost \(lost)")
    // Nobody reads: never waits, keeps the oldest, counts the rest.
    for k in 0..<60 { push(total + k) }
    try require(ring.takeLost() == 20, "Full ring dropped the wrong number"); var left = 0; while take() { left += 1 }
    try require(left == 40 && seen.get.bad == 0 && ring.takeLost() == 0, "Full ring kept \(left)")
    print("PASS ring: \(seen.get.blocks) blocks across threads intact and in order, \(lost) dropped at full speed and all counted")
}
func owners() throws {
    // 1 launchd, 10 a terminal, 20 a browser started from it, 21 its helper, 30 a system helper of 40, 50 found by its path
    let parents: [pid_t: pid_t] = [10: 1, 20: 10, 21: 20, 30: 1, 40: 1, 50: 1], apps: [pid_t: String] = [10: "terminal", 20: "browser", 40: "safari"]
    func who(_ p: pid_t) -> String? { ProcessList.owner(p, apps, parent: { parents[$0] ?? 0 }, responsible: { [20: 10, 21: 10, 30: 40, 50: 10][$0] ?? $0 }, named: { p == 50 ? "teams" : nil }) }
    try require([10, 20, 21, 30, 50, 60].map(who) == ["terminal", "browser", "browser", "safari", "teams", nil], "Owners: \([10, 20, 21, 30, 50, 60].map(who))")
    print("PASS owners: helpers of an app started from a terminal belong to the app")
}
/// Calls as events in and events out. No device, no waiting.
func calls() throws {
    /// Each step holds until the next one. In between the rule is asked when it wants to be, as by the timer.
    func play(_ steps: [(Double, mic: Set<String>, sound: Set<String>)], until end: Double) throws -> [String] {
        var rule = CallRule(), out = [String]()
        for (i, s) in steps.enumerated() {
            let next = i + 1 < steps.count ? steps[i + 1].0 : end
            var t = s.0
            while true {
                for change in rule.update(mic: s.mic, sound: s.sound, at: t) {
                    switch change { case .began(let a): out.append("\(a) began \(Int(t))"); case .ended(let a): out.append("\(a) ended \(Int(t))") }
                }
                guard let due = rule.due, due < next else { break }
                try require(due > t, "The rule asks again without end at \(t)")
                t = due
            }
        }
        return out
    }
    func check(_ name: String, _ steps: [(Double, mic: Set<String>, sound: Set<String>)], until end: Double = 10_000, _ expected: [String]) throws {
        let got = try play(steps, until: end)
        try require(got == expected, "\(name): \(got), expected \(expected)")
    }
    let a: Set = ["a"], b: Set = ["b"], none = Set<String>()
    try check("a call, also one already running at the start", [(0, a, a), (600, none, none)], ["a began 5", "a ended 610"])
    try check("music", [(0, none, a)], [])
    try check("a voice message", [(0, a, none)], [])
    try check("music in one app, dictation in another", [(0, b, a)], [])
    try check("a short sound while the microphone is on", [(0, a, none), (10, a, a), (13, a, none)], [])
    try check("the microphone opens and closes while joining", [(0, a, a), (2, none, a), (3, a, a), (4, a, none), (6, a, a), (60, none, none)], ["a began 11", "a ended 70"])
    try check("other headphones", [(0, a, a), (60, none, none), (69, a, a), (100, none, none)], ["a began 5", "a ended 110"])
    try check("muted with the microphone closed, then on again", [(0, a, a), (60, none, a), (350, a, a), (400, none, none)], ["a began 5", "a ended 410"])
    try check("joined muted, microphone closed", [(0, none, a), (100, a, a)], until: 200, ["a began 105"])
    try check("the same browser plays music after the call", [(0, a, a), (60, none, a)], ["a began 5", "a ended 360"])
    try check("two calls one after the other", [(0, a, a), (60, none, none), (80, a, a)], until: 90, ["a began 5", "a ended 70", "a began 85"])
    try check("two apps at once", [(0, a, a), (3, ["a", "b"], ["a", "b"]), (60, b, b), (90, none, none)], ["a began 5", "b began 8", "a ended 70", "b ended 100"])
    // The Mac was busy or asleep: late, but once.
    var late = CallRule()
    _ = late.update(mic: a, sound: a, at: 0)
    try require(late.update(mic: a, sound: a, at: 500) == [.began("a")] && late.due == nil, "A late look")
    try require(late.update(mic: none, sound: none, at: 501) == [] && late.update(mic: none, sound: none, at: 900) == [.ended("a")] && late.due == nil, "A late end")
    print("PASS calls: 12 situations and two late looks, each call reported once")
}
/// The Core Audio part, with a player at volume 0 that counts as a microphone too. Nothing is captured.
@MainActor func callsHeard() async throws {
    let pid = Box(pid_t(0)), looks = Box(0), events = Box([(CallWatch.Event, Double)]())
    var watch: CallWatch? = CallWatch(use: { list in
        looks.update { $0 += 1 }
        let on = list.entries.contains { $0.playing && property($0.id, kAudioProcessPropertyPID, pid_t(0)) == pid.get }
        return on ? (["test"], ["test"]) : ([], [])
    }) { e in events.update { $0.append((e, captureTime())) } }
    try await Task.sleep(nanoseconds: 1_000_000_000)
    // Changes that keep coming must not put the look off.
    let first = looks.get
    for _ in 0..<100 { watch!.queue.sync { watch!.soon() }; try await Task.sleep(nanoseconds: 20_000_000) }
    let busy = looks.get - first
    try require(5...25 ~= busy, "\(busy) looks during two seconds of constant changes")
    let before = looks.get, p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = ["-v", "0", "-t", "7", "-r", "0.5", english.path]
    try p.run(); pid.update { $0 = p.processIdentifier }
    defer { p.terminate() }
    let start = captureTime()
    while p.isRunning { try await Task.sleep(nanoseconds: 20_000_000) }
    let end = captureTime()
    for _ in 0..<600 where events.get.count < 2 { try await Task.sleep(nanoseconds: 20_000_000) }
    let app = { AudioApp(bundleID: "test", name: "test", playing: $0) }, got = events.get
    try require(got.map(\.0) == [.began(app(true)), .ended(app(false))], "Events: \(got), the sound lasted \(end - start) s")
    let began = got[0].1 - start, ended = got[1].1 - end
    try require(5...6.5 ~= began && 9.5...11 ~= ended, "Began after \(began) s, ended after \(ended) s")
    weak let gone = watch
    watch = nil
    try await Task.sleep(nanoseconds: 200_000_000)
    try require(gone == nil, "The watch stays after its release")
    print(String(format: "PASS calls heard: began %.1f s after the sound, ended %.1f s after it stopped, %d looks before it and %d in all", began, ended, before, looks.get))
}
/// How soon a new audio process is noticed. Its volume is 0; nothing is captured.
func noticed() async throws {
    let queue = DispatchQueue(label: "watch"), at = Box(0.0), pid = Box(pid_t(0)), id = Box(AudioObjectID(0))
    let watch = Watch(kAudioHardwarePropertyProcessObjectList, on: queue) {
        guard at.get == 0, pid.get != 0 else { return }
        let object = audioObject(pid: pid.get)
        if object != 0 { _ = ProcessList(); at.update { $0 = captureTime() }; id.update { $0 = object } }
    }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = ["-v", "0", english.path]
    try p.run(); pid.update { $0 = p.processIdentifier }
    defer { p.terminate() }
    var playing = 0.0
    for _ in 0..<4000 where playing == 0 || at.get == 0 {
        let object = audioObject(pid: p.processIdentifier)
        if playing == 0, object != 0, property(object, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0 { playing = captureTime() }
        try await Task.sleep(nanoseconds: 500_000)
    }
    withExtendedLifetime(watch) {}
    try require(at.get > 0 && playing > 0 && at.get - playing < 0.1, "New process noticed \(at.get - playing) s after it played")
    print(String(format: "PASS new process: known, with its app, %.0f ms %@ it began to play", abs(at.get - playing) * 1000, at.get < playing ? "before" : "after"))
}
func patience(_ core: LiveCore) async throws {
    // An error late in a recording goes back to the last renewal, not to the beginning.
    let v = try pcm(english), x = (0..<10).flatMap { _ in v }, log = Log(), now = Box(100.0), reads = Box([Int]()), failed = Box(false)
    let rec = try DiskRecording(pool: core.pool, sides: [.me], lang: "en", segment: 12 * 16000, read: { t, at, n in
        if at > 700_000, failed.update({ defer { $0 = true }; return !$0 }) { throw CoreError.engine("test") }
        reads.update { $0.append(at) }
        return try t.read(from: at, count: n)
    }, clock: { now.get }) { log.emit($0) }
    let t = rec.journal.tracks[.me]!; t.writer.sync { t.append(x, rate: 16000, at: 100) }
    now.update { $0 = 100 + Double(x.count) / 16000 }
    _ = try await rec.stop()
    let back = zip(reads.get, reads.get.dropFirst()).first { $1 < $0 }!.1, n = plain(log.text(.me)).filter { $0 == "speech" }.count
    try require(back > 400_000 && n == 10 && log.behind.get == 0, "Went back to \(back / 16000) s, \(n) of 10 sentences, behind \(log.behind.get)")
    // stop() gives up on the text in time, says so, and sends nothing afterwards.
    now.update { $0 = 100 }
    let late = Log(), long = try DiskRecording(pool: core.pool, sides: [.me], lang: "en", patience: 1.5, clock: { now.get }) { late.emit($0) }
    let y = long.journal.tracks[.me]!
    y.writer.sync { for k in 0..<5 { y.append(x, rate: 16000, at: 100 + Double(k * x.count) / 16000) } }
    let t0 = captureTime(), files = try await long.stop(), took = captureTime() - t0, words = late.words.get[.me]!.count
    try await Task.sleep(nanoseconds: 500_000_000)
    try require(took < 4 && late.behind.get > 60 && late.urgent.get.count == 1 && words > 5 && words == late.words.get[.me]!.count, "Gave up after \(took) s, behind \(late.behind.get), \(words) words, \(late.warnings.get)")
    let again = Log(); _ = try await core.transcribe(files.me, lang: "en") { again.emit($0) }
    // The engine skips a few of fifty identical sentences.
    try require(plain(again.text(.me)).filter { $0 == "speech" }.count > 40 && again.words.get[.me]!.last!.end > 260, "The text could not be completed from the file: \(plain(again.text(.me)).filter { $0 == "speech" }.count) of 50 sentences, to \(again.words.get[.me]!.last!.end) s")
    print(String(format: "PASS patience: an error at 44 s went back to %d s; stop() with %.0f s to go returned after %.1f s, and transcribe() completed the text", back / 16000, files.duration, took))
}
func removedPack(_ core: LiveCore) async throws {
    // A copy, because the other tests use the pack too.
    let root = core.store.root.appendingPathComponent("removed"), own = LiveCore(root: root, resources: core.store.resources), v = try pcm(english), log = Log()
    try fm.createDirectory(at: own.store.folder, withIntermediateDirectories: true)
    try fm.copyItem(at: core.store.path("en-ru-uk.tzf").resolvingSymlinksInPath(), to: own.store.path("en-ru-uk.tzf"))
    let d = try LiveDecoder(own.pool, "en", .me, segment: 6 * 16000) { log.emit($0) }
    try await own.remove("en-ru-uk.tzf")
    for _ in 0..<4 { for i in stride(from: 0, to: v.count, by: 4096) { try d.push(Array(v[i..<min(v.count, i + 4096)])) } }
    try d.restart(); try d.finish()
    try require(plain(log.text(.me)).filter { $0 == "speech" }.count >= 3 && own.store.installed.isEmpty, "Removed pack: " + log.text(.me))
    print("PASS removed pack: the recording that uses it goes on through renewals and a restart")
}
func racing(_ store: Store) async throws {
    let stop = Box(false), looking = Thread { while !stop.get { _ = Journal.unfinished(store) } }
    looking.start()
    for _ in 0..<2000 { let j = try Journal(store, call: false, origin: 0); try fm.removeItem(at: j.dir) }
    stop.update { $0 = true }
    print("PASS race: 2000 recordings begun while unfinished() was looking")
}

func languages(_ core: LiveCore, auto: Bool) async throws {
    let en = try pcm(english), fa = try pcm(clip), quiet = [Float](repeating: 0, count: 16000)
    let notices = Box([String]()), changes = Box([String]()), replaced = Box([[Word]]()), log = Log()
    let prefix = (0..<(auto ? 6 : 2)).flatMap { _ in en } + (auto ? [Float](repeating: 0, count: 30 * 16000) : quiet)
    var x = prefix + fa + fa + fa
    if auto { x += fa }
    let failed = Box(false), resumed = Box(-1)
    core.store.save("language", "en")
    let rec = try DiskRecording(pool: core.pool, sides: [.me], lang: auto ? "auto" : "en", segment: 14 * 16000, patience: 120,
        read: { t, at, n in
            if failed.get { resumed.update { if $0 == -1 { $0 = at } } }
            if changes.get.last == "fa", at > prefix.count + 30 * 16000, failed.update({ defer { $0 = true }; return !$0 }) {
                throw CoreError.engine("test")
            }
            return try t.read(from: at, count: n)
        }, clock: { 0 }) { e in
            log.emit(e)
            switch e {
            case .language(.me, let lang, _): changes.update { $0.append(lang) }
            case .otherLanguage(.me, let lang, let file): notices.update { $0.append(lang + "/" + file) }
            case .replace(.me, let words) where changes.get.last == "fa": replaced.update { $0.append(words) }
            default: break
            }
        }
    let track = rec.journal.tracks[.me]!
    track.writer.sync { track.append(x, rate: 16000, at: 0) }
    if auto { _ = try await rec.stop() }
    else { for _ in 0..<6000 where notices.get.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) } }
    try require(notices.get == ["fa/fa.tzf"] && changes.get.last == "en", "Expected Persian once: \(notices.get), \(changes.get)")
    if auto {
        try require(log.warnings.get.isEmpty, "Auto: \(log.warnings.get)")
        print("PASS language after auto chose English and the first minute ended")
        return
    }
    let before = log.words.get[.me, default: []]
    rec.write(.me, in: "fa"); rec.write(.me, in: "fa")
    _ = try await rec.stop()
    rec.write(.me, in: "en")
    let kept = replaced.get.first ?? [], after = log.words.get[.me, default: []]
    let text = log.text(.me)
    try require(changes.get == ["en","fa"] && resumed.get > prefix.count && replaced.get.count >= 2, "Switch, renewal and restart at \(resumed.get): \(changes.get), \(log.warnings.get)")
    try require(!kept.isEmpty && kept.count < before.count && before.starts(with: kept) && after.starts(with: kept), "Wrong prefix: " + text)
    try require(plain(text).filter { $0 == "today" }.count == 2 && log.behind.get == 0, "Lost English: " + text)
    for k in 0..<3 {
        let start = Double(prefix.count + k * fa.count) / 16000
        let words = after.filter { $0.start >= start && $0.start < start + Double(fa.count) / 16000 }
        try require(words.map(\.text).joined().unicodeScalars.filter { (0x0600...0x06ff).contains($0.value) }.count > 50, "Lost Persian: " + text)
    }
    print("PASS write twice then stop, earlier English kept, Persian replayed across renewals and a read failure")
}

func otherLanguages(_ core: LiveCore) async throws {
    let ru = core.store.root.appendingPathComponent("russian.wav"), p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    p.arguments = ["-v", "Milena", "-o", ru.path, "--data-format=LEI16@16000", "Вчера утром мы пошли гулять в парк. После обеда мы посетили музей, где увидели картины с кораблями и горами. Дети бегали между статуями и громко смеялись."]
    try p.run(); p.waitUntilExit()
    let en = try pcm(english), fa = try pcm(clip), notices = Box([String]()), log = Log()
    let rec = try DiskRecording(pool: core.pool, sides: Speaker.allCases, lang: "fa", patience: 150, clock: { 0 }) { e in
        log.emit(e)
        if case .otherLanguage(let side, let lang, let pack) = e { notices.update { $0.append(side.rawValue + "/" + lang + "/" + pack) } }
    }
    rec.write(.me, in: "fr")
    let me = rec.journal.tracks[.me]!, other = rec.journal.tracks[.others]!
    let mixed = (0..<4).flatMap { _ in fa + en.prefix(16000) }
    me.writer.sync { me.append(mixed, rate: 16000, at: 0) }
    var spoken = (0..<6).flatMap { _ in en }, expected = ["others/en/en-ru-uk.tzf"]
    if p.terminationStatus == 0 {
        let russian = try pcm(ru)
        for _ in 0..<4 { spoken += russian }
        expected.append("others/ru/en-ru-uk.tzf")
    }
    other.writer.sync { other.append(spoken, rate: 16000, at: 0) }
    _ = try await rec.stop()
    try require(log.warnings.get.count == 1 && log.warnings.get[0].contains("fr") && !log.text(.me).isEmpty, "Missing pack: \(log.warnings.get)")
    try require(notices.get == expected, "Language notices: \(notices.get), expected \(expected)")
    print("PASS mixed Persian, unavailable pack, one notice per language:", notices.get)
}

func usage() -> (Double, Int) {
    var r = rusage()
    getrusage(RUSAGE_SELF, &r)
    let seconds = Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
    return (seconds, Int(r.ru_maxrss))
}

func benchmark(_ core: LiveCore) async throws {
    let audio = [try pcm(english), try pcm(english), try pcm(english)].flatMap { $0 }, log = Log()
    let decoders = try Speaker.allCases.map { try LiveDecoder(core.pool, "en", $0) { log.emit($0) } }
    let before = usage(), start = ProcessInfo.processInfo.systemUptime
    try await withThrowingTaskGroup(of: Void.self) { group in
        for decoder in decoders {
            group.addTask(priority: .userInitiated) {
                for i in stride(from: 0, to: audio.count, by: 512) {
                    let end = min(i + 512, audio.count)
                    try decoder.push(Array(audio[i..<end]))
                    let left = start + Double(end)/16000 - ProcessInfo.processInfo.systemUptime
                    if left > 0 { try await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
                }
                try decoder.finish()
            }
        }
        try await group.waitForAll()
    }
    let after = usage(), wall = ProcessInfo.processInfo.systemUptime - start
    try require(Speaker.allCases.allSatisfy { log.text($0).lowercased().contains("speech") }, "Benchmark failed to recognize both sides")
    print(String(format: "BENCH two concurrent English live sessions: %.3f s wall, %.3f s CPU, %.1f%% of one core, %.1f MiB process peak RSS", wall, after.0 - before.0, 100*(after.0 - before.0)/wall, Double(after.1)/1048576))
}

@main struct CoreTests {
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let args = CommandLine.arguments, root = URL(fileURLWithPath: args[2])
        do {
            let core = LiveCore(root: root, resources: local("build/Earshot.app/Contents/Resources"))
            switch args[1] {
            case "packs":
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for (file, path) in [("en-ru-uk.tzf", env["EARSHOT_EN_PACK"] ?? local("../web/.cache/en-ru-uk.tzf.gz").path), ("fa.tzf", env["EARSHOT_FA_PACK"] ?? local("../web/.cache/fa.tzf.gz").path)] {
                        group.addTask { try core.store.unpack(URL(fileURLWithPath: path), core.store.entry(file)) }
                    }
                    try await group.waitForAll()
                }
            case "crash": try await crashing(root, URL(fileURLWithPath: args[3]), paused: args.count > 4)
            case "paused": try await paused(core)
            case "bench": try await benchmark(core)
            case "memory":  // by hand: 40 minutes of speech on both sides, as fast as it goes
                let x = try pcm(english)
                let ds = try Speaker.allCases.map { try LiveDecoder(core.pool, "en", $0) { _ in } }
                for part in 1...4 {
                    await withTaskGroup(of: Void.self) { g in
                        for d in ds { g.addTask { for _ in 0..<112 { try? d.push(x) } } }
                    }
                    print("after", part * 10, "min:", usage().1 / 1_048_576, "MiB peak")
                }
            case "apps":  // by hand: which helpers belong to which app; captures nothing
                let list = ProcessList()
                for (owner, all) in Dictionary(grouping: list.entries, by: { $0.owner ?? "none" }).sorted(by: { $0.key < $1.key }) { print(owner, all.count) }
            case "turns": try testTurns()
            case "downloads": try await downloads(root)
            case "drift": try drift(core.store)
            case "gaps": try gaps(core.store)
            case "full": try full(root)
            case "files":
                try await fileTest(core, lang: "en", url: english)
                try await fileTest(core, lang: "fa", url: clip)
                try await fileTest(core, lang: "auto", url: clip)
            case "tapped": try await fileTest(core, lang: "fa", url: URL(fileURLWithPath: args[3]))
            case "boundedStop": try await boundedStop(core)
            case "refused": try refused()
            case "hanging": try await hanging(core)
            case "unfinished": try await unfinishedText(core)
            case "unequal": try await unequal(core)
            case "leaks": try await leaks(core)
            case "callMute": try await callMute(core)
            case "call": try await simulated(core)
            case "dictation": try await dictation(core)
            case "download":  // by hand: the smallest real pack, 30 MB from the real server
                let calls = Box(0)
                try await core.install("en-km.tzf") { _, _ in calls.update { $0 += 1 } }
                print("PASS real download,", calls.get, "progress reports, installed:", core.store.installed.contains { $0.file == "en-km.tzf" })
                try await core.remove("en-km.tzf")
            case "idle": try await idleModels(core)
            case "crashed": try await crash(core)
            case "renewals": try renewals(core, Int(env["PLACES"] ?? "") ?? 6)
            case "missing": try await missingSide(core)
            case "ring": try ring()
            case "owners": try owners()
            case "noticed": try await noticed()
            case "calls": try calls()
            case "callsHeard": try await callsHeard()
            case "watch":  // by hand: what the calls are judged by, for the seconds given; captures nothing
                let last = Box("")
                let watch = CallWatch(use: { list in
                    let use = CallWatch.use(list), all = list.entries.compactMap { e -> String? in
                        let mic = property(e.id, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0
                        guard mic || e.playing else { return nil }
                        let id = property(e.id, kAudioProcessPropertyBundleID, Optional<Unmanaged<CFString>>.none)?.takeRetainedValue() as String?
                        return "\(id ?? "?") of \(e.owner ?? "none")\(mic ? " mic" : "")\(e.playing ? " sound" : "")"
                    }
                    let text = "\(all) counted: mic \(use.mic.sorted()) sound \(use.sound.sorted())"
                    if last.update({ defer { $0 = text }; return $0 != text }) { print(Date(), text) }
                    return use
                }) { print(Date(), $0) }
                try await Task.sleep(nanoseconds: UInt64(args[3])! * 1_000_000_000)
                withExtendedLifetime(watch) {}
            case "patience": try await patience(core)
            case "removed": try await removedPack(core)
            case "race": try await racing(core.store)
            case "long": try segments(core)
            case "write": try await languages(core, auto: false)
            case "chosen": try await languages(core, auto: true)
            case "languages": try await otherLanguages(core)
            case "late": try lateSpeech(core)
            case "muted": try muted(core)
            case "failing": try await failing(core)
            default: throw Failure("Unknown test " + args[1])
            }
        } catch { print("FAIL", args[1], error); exit(1) }
    }
}
