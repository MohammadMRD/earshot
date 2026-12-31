import AVFoundation
import CTinyASR
import Foundation

private struct NativeWord: Decodable {
    let text: String, start: Double, end: Double, join: Bool?
    func word(_ offset: Double) -> Word {
        Word(text: text, start: start + offset, end: end + offset, join: join ?? false)
    }
}
private struct NativeEvent: Decodable {
    let type: String, words: [NativeWord]?, open: [NativeWord]?, tail: [NativeWord]?
}

private func decoded<T: Decodable>(_ type: T.Type, _ json: UnsafePointer<CChar>?) throws -> T {
    guard let json else { throw CoreError.engine("Recognizer returned no data.") }
    return try JSONDecoder().decode(type, from: Data(bytes: json, count: strlen(json)))
}

/// A loaded recognizer. Read-only while in use, so both sides of a call share one.
final class Model {
    let handle: OpaquePointer
    init(_ store: Store, _ pack: Catalog.Entry) throws {
        var err = [CChar](repeating: 0, count: 512)
        guard let ptr = tinyasr_load_file(store.path(pack.file).path, store.resources.appendingPathComponent("silero_vad.onnx").path, &err, 512)
        else { throw CoreError.engine(String(cString: err)) }
        handle = ptr
        // Two threads: stop() returns in half the time, for a fifth more CPU. Four cost twice the CPU.
        tinyasr_set_threads(ptr, 2)
        // Optional: without it there are no paragraph breaks.
        let para = store.resources.appendingPathComponent("tinypar.tpar")
        if fm.fileExists(atPath: para.path) { _ = tinyasr_set_para_file(ptr, para.path, &err, 512) }
    }
    deinit { tinyasr_free(handle) }
}
/// tinylid with its voice detector. Read-only while in use.
final class Listener {
    let handle: OpaquePointer
    init(_ store: Store) throws {
        let data = try Data(contentsOf: store.resources.appendingPathComponent("tinylid.bin"))
        let vad = try Data(contentsOf: store.resources.appendingPathComponent("silero_vad.onnx"))
        guard let lid = data.withUnsafeBytes({ tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }) else { throw CoreError.engine("Language detection is unavailable. Choose a language.") }
        handle = lid
        guard vad.withUnsafeBytes({ tinylid_set_vad(lid, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }) == 0 else { throw CoreError.engine("Language detection is unavailable. Choose a language.") }
    }
    func speech(_ x: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: x.count)
        let n = tinylid_speech(handle, x, x.count, &out)
        return Array(out.prefix(Int(max(0, n))))
    }
    deinit { tinylid_free(handle) }
}
/// Shares loaded models between recordings, and keeps them ten minutes after their last use so that the next one starts at once.
final class ModelPool: @unchecked Sendable {
    let store: Store
    private let idle: TimeInterval, lock = NSLock(), queue = DispatchQueue(label: "Earshot.models", qos: .utility)
    private var kept = [String: (object: AnyObject, used: Date)](), sweeping = false
    init(_ store: Store, idle: TimeInterval = 600) { self.store = store; self.idle = idle }
    var loaded: Int { lock.withLock { kept.count } }
    func model(_ pack: Catalog.Entry) throws -> Model { try get(pack.file) { try Model(store, pack) } }
    func listener() throws -> Listener { try get("lid") { try Listener(store) } }
    func forget(_ key: String) { lock.withLock { kept[key] = nil } }
    private func get<T: AnyObject>(_ key: String, _ make: () throws -> T) throws -> T {
        try lock.withLock {
            let object = try kept[key]?.object as? T ?? make()
            kept[key] = (object, Date())
            if !sweeping { sweeping = true; sweep() }
            return object
        }
    }
    private func sweep() { queue.asyncAfter(deadline: .now() + idle / 10) { [weak self] in self?.expire() } }
    private func expire() {
        lock.withLock {
            for key in Array(kept.keys) {
                // Out of the dictionary the pool's own reference is the only one, unless a session has the model too.
                var entry = kept.removeValue(forKey: key)!
                if !isKnownUniquelyReferenced(&entry.object) { entry.used = Date() }
                if entry.used.timeIntervalSinceNow > -idle { kept[key] = entry }
            }
            if kept.isEmpty { sweeping = false } else { sweep() }
        }
    }
}

/// Which language and pack to recognize with. For "auto", tinylid hears the first speech, as in web/public/engine.js.
final class LanguageChoice {
    private static let steps = [(1, 0.85), (2, 0.75), (5, 0.6), (10, 0.6), (20, 0.6)]
    static let limit = 60 * 16000
    private let store: Store, installed: [Catalog.Entry], side: Speaker, emit: Emit
    private(set) var lang: String, pack: Catalog.Entry
    private let pool: ModelPool?
    private var listener: Listener?, step = 0, searched = 0, found = [Float](), confirmed = false, known = true
    private(set) var missing = Set<String>()
    private var lid: OpaquePointer? { listener?.handle }
    static func check(_ store: Store, _ lang: String) throws {
        guard store.installed.contains(where: { lang == "auto" || $0.langs.contains(lang) }) else { throw CoreError.noPack }
    }
    init(_ pool: ModelPool, _ requested: String, _ side: Speaker, _ emit: @escaping Emit) throws {
        let store = pool.store
        self.store = store; self.side = side; self.emit = emit
        self.pool = requested == "auto" ? pool : nil
        installed = store.installed
        guard requested == "auto" else {
            guard let found = installed.first(where: { $0.langs.contains(requested) }) else { throw CoreError.noPack }
            pack = found; lang = requested
            if lang.contains("-") { store.save("variant-" + base(lang), lang) }
            emit(.language(side, lang, nil))
            return
        }
        if let last = store.saved("language"), let found = installed.first(where: { $0.langs.contains(last) }) { pack = found; lang = last }
        else if let first = store.preferred(installed) { (pack, lang) = first; known = false }
        else { throw CoreError.noPack }
        emit(.language(side, lang, 0))
    }
    var listening: Bool { pool != nil && step < Self.steps.count }
    func speech(_ x: [Float]) throws -> [Float] {
        if listener == nil { listener = try pool?.listener() }
        return listener?.speech(x) ?? []
    }
    /// Live: called with everything heard so far, of which only the new part is searched for speech. True: another language, start over with it.
    func hear(_ x: [Float], last: Bool) throws -> Bool {
        guard listening, last || x.count - searched >= 16000 else { return false }
        found += try speech(Array(x[searched...])); searched = x.count
        let before = (pack.file, lang)
        if found.count >= Self.steps[step].0 * 16000 {
            let (seconds, threshold) = Self.steps[step]
            step += 1
            detect(found.prefix(seconds * 16000), threshold)
        }
        if last || x.count >= Self.limit {
            if !confirmed, found.count >= 8000 { detect(found.prefix(30 * 16000), 0.6, unsure: 0.4) }
            step = Self.steps.count
        }
        if !listening { found = [] }
        return before != (pack.file, lang)
    }
    /// The audio heard so far will come again.
    func rewind() { found = []; searched = 0 }
    /// Back to what is loaded, when the detected language's pack has been removed meanwhile.
    func keep(_ pack: Catalog.Entry, _ lang: String) { self.pack = pack; self.lang = lang; step = Self.steps.count; emit(.language(side, lang, 0)) }
    func file(_ speech: [Float]) {
        let n = min(speech.count, 30 * 16000)
        guard n >= 8000 else { return }
        for (seconds, threshold) in [(n, 0.6)] + Self.steps.reversed().map({ ($0.0 * 16000, $0.1) }) where seconds <= n {
            if detect(speech.prefix(seconds), threshold) { break }
        }
        if !confirmed { detect(speech.prefix(n), 0.6, unsure: known ? 0.4 : 0.1) }
    }
    @discardableResult private func detect(_ x: ArraySlice<Float>, _ threshold: Double, unsure: Double? = nil) -> Bool {
        var probs = [Float](repeating: 0, count: Int(tinylid_num_languages(lid)))
        guard x.withUnsafeBufferPointer({ tinylid_predict(lid, $0.baseAddress, $0.count, 16000, 0, &probs) }) == 0 else { return false }
        let ranked = probs.indices.sorted { probs[$0] > probs[$1] }
        func code(_ i: Int) -> String { tinylid_language(lid, UInt32(i)).map { String(cString: $0) } ?? "other" }
        let sure = Double(probs[ranked[0]]) >= threshold && code(ranked[0]) != "other"
        guard sure || unsure != nil else { return false }
        // How likely the installed languages are together. A few seconds rarely make tinylid sure among all it knows, but
        // often among these.
        let among = probs.indices.filter { i in installed.contains { store.variant($0, code(i)) != nil } }.reduce(0.0) { $0 + Double(probs[$1]) }
        for i in ranked.prefix(5) {
            let p = Double(probs[i]), heard = code(i), best = i == ranked[0]
            guard let home = store.catalog.models.first(where: { store.variant($0, heard) != nil }) else { continue }
            guard let found = installed.first(where: { $0.file == home.file }) ?? installed.first(where: { store.variant($0, heard) != nil }),
                  let tag = store.variant(found, heard) else {
                if sure, best, missing.insert(heard).inserted { emit(.missingPack(lang: heard, file: home.file)) }
                continue
            }
            if !(sure && best), p < unsure ?? 1, unsure == nil || p < 0.1 || p < 0.6 * among { return false }
            if confirmed, lang != tag, p < 0.8 { return false }
            pack = found; lang = tag; confirmed = sure && best
            if confirmed { store.save("language", tag) }
            emit(.language(side, tag, p))
            return true
        }
        return false
    }
}

/// One live side: 16 kHz audio in, events out, for as long as the recording lasts.
final class LiveDecoder {
    let side: Speaker
    private let choice: LanguageChoice, pool: ModelPool, emit: Emit, segment: Int
    private var watch: LanguageWatch?, reported = [String: Int]()
    private var model: Model, loaded: (pack: Catalog.Entry, lang: String), session: OpaquePointer?
    /// Frames heard in all, and where the session began.
    private var frames = 0
    private(set) var offset = 0
    /// Audio kept for language detection: a little before the first speech, and what followed.
    private var kept = [Float](), heard = false
    /// Audio since the last committed word, or the last seconds when nobody speaks: a new session starts from here.
    private var recent = [Float]()
    /// Words of finished sessions, and the committed ones of this session.
    private var settled = [Word](), words = [Word]()
    /// When the last committed word ended and when the next, not yet committed, begins.
    private var lastEnd: Double?, nextStart: Double?
    init(_ pool: ModelPool, _ lang: String, _ side: Speaker, segment: Int = 15 * 60 * 16000, _ emit: @escaping Emit) throws {
        self.pool = pool; self.side = side; self.emit = emit; self.segment = segment
        choice = try LanguageChoice(pool, lang, side, emit)
        loaded = (choice.pack, choice.lang)
        model = try pool.model(choice.pack)
        try begin()
    }
    deinit { tinyasr_session_free(session) }
    /// A new session at `offset`.
    private func begin() throws {
        tinyasr_session_free(session); session = nil
        words = []; lastEnd = nil; nextStart = nil
        // The model at hand is used as long as it fits: its file may have been removed.
        if choice.pack.file != loaded.pack.file {
            if let other = try? pool.model(choice.pack) { model = other } else { choice.keep(loaded.pack, loaded.lang) }
        }
        loaded = (choice.pack, choice.lang)
        var err = [CChar](repeating: 0, count: 512)
        session = tinyasr_session_new(model.handle, choice.lang, nil, 1, 0, &err, 512)
        guard session != nil else { throw CoreError.engine(String(cString: err)) }
    }
    private func handle(_ json: UnsafePointer<CChar>?) throws {
        let t = Double(offset) / 16000
        for e in try decoded([NativeEvent].self, json) {
            let new = (e.words ?? []).map { $0.word(t) }
            switch e.type {
            case "partial":
                let a = (e.open ?? []).map { $0.word(t) }, b = (e.tail ?? []).map { $0.word(t) }
                nextStart = (a.first ?? b.first)?.start
                emit(.partial(side, open: a, tail: b))
            case "commit":
                words += new; nextStart = nil
                lastEnd = new.last { !$0.isBreak }?.end ?? lastEnd
                emit(.commit(side, new))
            case "replace": words = new; emit(.replace(side, settled + new))
            default: break
            }
            heard = heard || nextStart != nil || !new.isEmpty
        }
    }
    private func feed(_ x: [Float]) throws {
        for i in stride(from: 0, to: x.count, by: 4096) {
            try Task.checkCancellation()
            try x.withUnsafeBufferPointer { try handle(tinyasr_session_push(session, $0.baseAddress! + i, min(4096, x.count - i))) }
        }
    }
    private func switchLanguage() throws {
        emit(.reset(side))
        offset = frames - kept.count
        try begin()
        try feed(kept)
    }
    func push(_ x: [Float]) throws {
        let choosing = choice.listening
        frames += x.count
        recent += x
        if choice.listening {
            kept += x
            if !heard, kept.count > 5 * 16000 { kept.removeFirst(kept.count - 3 * 16000) }
        }
        if heard, choice.listening, try choice.hear(kept, last: false) { try switchLanguage() } else { try feed(x) }
        if !choice.listening {
            kept = []
            if watch == nil { watch = LanguageWatch(pool, choice.lang, from: choosing ? frames : frames - x.count) }
            watch?.push(x, at: frames, heard: heard)
            report()
        }
        let since = lastEnd.map { Int($0 * 16000) } ?? offset, needed = frames - (nextStart != nil ? since : max(since, frames - 5 * 16000))
        if recent.count > needed + 16000 { recent.removeFirst(recent.count - max(0, needed)) }
        // The engine keeps a session's words to format them, so a long recording takes several.
        guard frames - offset >= segment else { return }
        if !choice.listening { try renew() } else if !heard {
            // Nothing said yet: a new session, with the last second for speech that begins just now.
            let lead = Array(kept.suffix(16000))
            offset = frames - lead.count
            try begin()
            try feed(lead)
        }
    }
    func report(last: Bool = false) {
        for (code, frame) in watch?.take(last: last) ?? [:] {
            let store = pool.store
            guard let pack = store.installed.first(where: { store.variant($0, code) != nil })
                    ?? store.catalog.models.first(where: { store.variant($0, code) != nil }),
                  let lang = store.variant(pack, code), base(lang) != base(choice.lang),
                  !choice.missing.contains(code), reported[base(lang)] == nil else { continue }
            reported[base(lang)] = frame
            emit(.otherLanguage(side, lang: lang, file: pack.file))
        }
    }
    /// Prepare the replacement before giving up a working session.
    func write(_ lang: String) -> Bool {
        guard lang != choice.lang else { return false }
        var err = [CChar](repeating: 0, count: 512)
        guard let pack = pool.store.installed.first(where: { $0.langs.contains(lang) }),
              let other = try? pool.model(pack),
              let fresh = tinyasr_session_new(other.handle, lang, nil, 1, 0, &err, 512) else {
            emit(.warning("Cannot write in \(lang). Check that its language pack is installed.", urgent: true))
            return false
        }
        let all = settled + words
        var at = reported[base(lang)] ?? frames
        // A two-second block can include the tail of the preceding sentence.
        if let gap = zip(all, all.dropFirst()).first(where: { a, b in
            abs(a.end - Double(at) / 16000) <= 2 && b.start - a.end >= 1
        }) {
            at = Int((gap.0.end + 0.5) * 16000)
        }
        // Keep whole words. Start in the pause before the first stretch, even across a renewal.
        settled = Array(all.prefix { $0.end <= Double(at) / 16000 })
        let end = Int((settled.last?.end ?? 0) * 16000)
        offset = max(end, at - 16000)
        tinyasr_session_free(session)
        session = fresh; model = other; loaded = (pack, lang)
        words = []; lastEnd = nil; nextStart = nil
        frames = offset; kept = []; recent = []; heard = false
        watch = LanguageWatch(pool, lang, from: offset)
        choice.keep(pack, lang)
        emit(.replace(side, settled))
        return true
    }
    /// Ends the session after its last committed word, in a pause if one comes soon enough, and gives the next one all sound since then.
    private func renew() throws {
        // Speech gets its first text within a second or so: until then "nothing follows" may be wrong.
        let end = lastEnd ?? Double(offset) / 16000, now = Double(frames) / 16000, next = nextStart ?? max(end, now - 1), gap = next - end
        guard gap >= 0.4 || (lastEnd != nil && frames - offset >= segment + segment / 3) else { return }
        // The last call formats the committed words. Those it adds are said again by the next session, which hears more of them.
        let t = Double(offset) / 16000
        for e in try decoded([NativeEvent].self, tinyasr_session_finish(session)) where e.type == "replace" {
            var left = words.filter { !$0.isBreak }.count, formatted = [Word]()
            for word in e.words ?? [] where left > 0 { let w = word.word(t); formatted.append(w); if !w.isBreak { left -= 1 } }
            if left == 0 { words = formatted; emit(.replace(side, settled + words)) }
        }
        if gap >= 0.4, let last = words.last, last.text.last.map({ ".?!؟。？！।".contains($0) }) == true {
            words.append(Word(text: "\n\n", start: last.end, end: last.end, join: true)); emit(.commit(side, [words.last!]))
        }
        let cut = pause(from: Int(end * 16000), to: Int(next * 16000))
        settled += words; offset = min(cut, frames)
        recent.removeFirst(recent.count - (frames - offset))
        try begin()
        try feed(recent)
    }
    /// A moment in the first pause: a session that starts within a word may miss the whole sentence after it. Not the
    /// deepest pause, for there may be words before it whose text is still to come.
    private func pause(from: Int, to: Int) -> Int {
        let first = frames - recent.count, a = max(0, from - first), b = min(recent.count, to - first)
        let energy = stride(from: a, to: b - 480, by: 160).map { i in recent[i..<i + 480].reduce(Float(0)) { $0 + $1 * $1 } }
        guard let least = energy.min() else { return first + a }
        let quiet = energy.map { $0 <= 4 * least + 480e-7 }, start = quiet.firstIndex(of: true)!
        let length = quiet[start...].prefix { $0 }.count
        return first + a + (start + min(length / 2, 20)) * 160 + 240
    }
    /// After an error: back to the last renewal. The audio from `offset` on has to be pushed again.
    func restart() throws {
        frames = offset; kept = []; recent = []; heard = false; choice.rewind()
        emit(settled.isEmpty ? .reset(side) : .replace(side, settled))
        try begin()
    }
    func finish() throws {
        if heard, choice.listening, try choice.hear(kept, last: true) { try switchLanguage() }
        report(last: true)
        try close()
    }
    /// Finish the last words even if the microphone reopens before a natural pause.
    func pause() throws {
        guard frames > offset else { return }
        try finish()
        settled += words; offset = frames
        kept = []; recent = []; heard = false
        try begin()
    }
    /// Commits what has been heard, quickly.
    func close() throws { try handle(tinyasr_session_finish(session)) }
}
private extension Word { var isBreak: Bool { text.allSatisfy(\.isNewline) } }

func transcribeFile(_ url: URL, pool: ModelPool, lang: String, emit: @escaping Emit) async throws -> String {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw CoreError.decode }
    let duration = try await asset.load(.duration).seconds
    let choice = try LanguageChoice(pool, lang, .me, emit)
    func read(_ body: ([Float]) throws -> Bool) throws {
        let reader = try AVAssetReader(asset: asset)
        defer { reader.cancelReading() }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CoreError.decode }
        reader.add(output)
        guard reader.startReading() else { throw CoreError.decode }
        while true {
            try Task.checkCancellation()
            let samples: [Float]? = try autoreleasepool {
                guard let block = output.copyNextSampleBuffer() else { return nil }
                guard let data = CMSampleBufferGetDataBuffer(block) else { throw CoreError.decode }
                let bytes = CMBlockBufferGetDataLength(data)
                var x = [Float](repeating: 0, count: bytes / 4)
                guard bytes % 4 == 0, CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: bytes, destination: &x) == noErr else { throw CoreError.decode }
                return x
            }
            guard let samples else { break }
            if try !body(samples) { return }
        }
        guard reader.status == .completed else { throw CoreError.decode }
    }
    if lang == "auto" {
        // Up to 30 s of speech, however late it starts.
        var speech = [Float](), window = [Float]()
        try read { x in
            window += x
            if window.count >= LanguageChoice.limit { speech += try choice.speech(window); window = [] }
            return speech.count < 30 * 16000
        }
        try choice.file(speech.count < 30 * 16000 ? speech + choice.speech(window) : speech)
    }
    let model = try pool.model(choice.pack)
    var err = [CChar](repeating: 0, count: 512)
    guard let f = tinyasr_file_new(model.handle, choice.lang, 1, &err, 512) else { throw CoreError.engine(String(cString: err)) }
    defer { tinyasr_file_free(f); withExtendedLifetime(model) {} }
    func drain() throws {
        while let json = tinyasr_file_next(f) {
            try Task.checkCancellation()
            emit(.commit(.me, try decoded([NativeWord].self, json).map { $0.word(0) }))
            if duration > 0 { emit(.progress(min(1, Double(tinyasr_file_position(f)) / duration))) }
        }
    }
    // Always in blocks of five seconds: the engine's text can depend on how the audio is cut, and the reader's blocks vary.
    var block = [Float]()
    try read { x in
        block += x
        while block.count >= 80000 { tinyasr_file_push(f, block, 80000); block.removeFirst(80000); try drain() }
        return true
    }
    tinyasr_file_push(f, block, block.count)
    tinyasr_file_finish(f)
    try drain()
    emit(.progress(1))
    return choice.lang
}
