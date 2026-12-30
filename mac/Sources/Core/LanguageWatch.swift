import CTinyASR
import Foundation

/// One side, after the initial language choice. Recognition never waits for a check.
final class LanguageWatch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Earshot.language", qos: .userInitiated)
    // Allow half a minute of two-second blocks while catching up from disk.
    private let room = DispatchSemaphore(value: 15), lock = NSLock()
    private let pool: ModelPool, written: String
    private var results = [String: Int]()
    // Only on the reader. A replay after an error must not count as new evidence.
    private var end: Int, pending = [Float]()
    // Only on the queue.
    private var cursor = 0, speech = [Float](), start = 0
    private var candidate = "", first = 0, count = 0, strong = 0
    init(_ pool: ModelPool, _ written: String, from frame: Int) {
        self.pool = pool; self.written = written; end = frame
    }
    func push(_ x: [Float], at frame: Int, heard: Bool) {
        guard frame > end else { return }
        pending += x.suffix(frame - end); end = frame
        // No model load on silence or short dictations.
        if !heard {
            if pending.count > 6 * 16000 { pending = Array(pending.suffix(4 * 16000)) }
            return
        }
        guard pending.count >= (frame < 10 * 16000 ? 10 : 2) * 16000 else { return }
        let block = pending, from = frame - block.count
        pending = []
        guard room.wait(timeout: .now()) == .success else { return }
        queue.async { [self] in
            defer { room.signal() }
            guard let listener = try? pool.listener() else { return }
            if cursor != from { speech = []; candidate = "" }
            for i in stride(from: 0, to: block.count, by: 32000) {
                let part = Array(block[i..<min(block.count, i + 32000)])
                if speech.isEmpty { start = from + i }
                speech += listener.speech(part)
                if speech.count >= 9 * 16000 { check(listener.handle); speech = [] }
            }
            cursor = frame
        }
    }
    func take(last: Bool) -> [String: Int] {
        if last { queue.sync {} }
        return lock.withLock { defer { results = [:] }; return results }
    }
    private func check(_ lid: OpaquePointer) {
        var probs = [Float](repeating: 0, count: Int(tinylid_num_languages(lid)))
        guard tinylid_predict(lid, speech, speech.count, 16000, 0, &probs) == 0,
              let i = probs.indices.max(by: { probs[$0] < probs[$1] }), probs[i] >= 0.65,
              let code = tinylid_language(lid, UInt32(i)) else { candidate = ""; return }
        let lang = String(cString: code)
        guard base(lang) != base(written), lang != "other" else { candidate = ""; return }
        // Ask tinylid itself about close relatives. It folds their probability into the written language.
        var only = [Float](repeating: 0, count: probs.count), folded = only
        only[i] = 1
        guard tinylid_restrict(lid, only, written, &folded) == 0,
              !folded.indices.contains(where: { folded[$0] > 0 && String(cString: tinylid_language(lid, UInt32($0))) != "other" })
        else { candidate = ""; return }
        if candidate != lang { candidate = lang; first = start; count = 0; strong = 0 }
        count += 1
        strong = probs[i] >= 0.8 ? strong + 1 : 0
        // Some voices (notably Russian) give lower scores even over uninterrupted speech.
        if strong == 2 || count == 3 { lock.withLock { results[lang] = first } }
    }
}
