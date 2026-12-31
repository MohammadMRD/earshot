import Accelerate
import Foundation

/// Windowed-sinc conversion to 16 kHz at a rate that may be nudged block by block, to follow a drifting clock without clicks.
struct Resampler {
    static let phases = 256
    let rate: Double, half: Int
    private let table: [Float]
    private var buf = [Float](), pos = 0.0
    init(_ rate: Double) {
        self.rate = rate
        let cut = min(1, 16000 / rate) * 0.95
        let half = Int((8 / cut).rounded(.up))
        self.half = half
        var t = [Float]()
        for p in 0..<Self.phases {
            let row = (0..<2 * half).map { k -> Double in
                let x = Double(k - half + 1) - Double(p) / Double(Self.phases), a = .pi * x * cut
                return (abs(a) < 1e-9 ? 1 : sin(a) / a) * pow(cos(.pi * x / Double(2 * half)), 2)
            }
            let sum = row.reduce(0, +)
            t += row.map { Float($0 / sum) }
        }
        table = t
        reset(skip: 0)
    }
    /// The next output sample is `skip` input samples into the next block.
    mutating func reset(skip: Double) { buf = [Float](repeating: 0, count: half - 1); pos = Double(half - 1) + skip }
    /// Input samples received but not used up.
    var waiting: Double { Double(buf.count) - pos }
    mutating func run(_ x: [Float], step: Double) -> [Float] {
        buf += x
        var out = [Float](); out.reserveCapacity(Int(Double(x.count) / step) + 2)
        buf.withUnsafeBufferPointer { b in table.withUnsafeBufferPointer { t in
            while Int(pos) + half < b.count {
                let i = Int(pos), p = Int((pos - Double(i)) * Double(Self.phases))
                var y: Float = 0
                vDSP_dotpr(b.baseAddress! + i - half + 1, 1, t.baseAddress! + p * 2 * half, 1, &y, vDSP_Length(2 * half))
                out.append(y); pos += step
            }
        } }
        let used = min(buf.count, max(0, Int(pos) - half + 1))
        buf.removeFirst(used); pos -= Double(used)
        return out
    }
}

/// One side of a recording: 16 kHz mono in a CAF whose data chunk runs to the end of the file, so that whatever
/// was written is playable after a crash, at any length.
final class Track: @unchecked Sendable {
    static let header: Data = {
        var d = Data()
        func text(_ s: String) { d.append(contentsOf: s.utf8) }
        func be<T: FixedWidthInteger>(_ x: T) { withUnsafeBytes(of: x.bigEndian) { d.append(contentsOf: $0) } }
        text("caff"); be(UInt16(1)); be(UInt16(0))
        text("desc"); be(UInt64(32)); be(Double(16000).bitPattern); text("lpcm")
        for value: UInt32 in [2, 2, 1, 1, 16] { be(value) }  // little-endian integers: bytes, frames, channels, bits
        text("data"); be(UInt64.max); be(UInt32(0))
        return d
    }()
    let url: URL, side: Speaker, writer: DispatchQueue
    /// When frame 0 was. A pause moves it on, so that the time in the file is recorded time only.
    var origin: Double { lock.withLock { began } }
    private let output: FileHandle, input: FileHandle
    private let lock = NSLock()
    private var published = 0, ended = false, fault: Error?, sound: Double, any = false
    // Bound the input before filtering. The upper bound changes immediately on mute,
    // the lower bound only after the old reader has drained and permission is granted.
    private var sealed = false // writer queue only
    private var opened = -Double.infinity, cutoff = Double.infinity
    private var pauses = [Int](), lastFrame = Int.max
    private var began: Double, held: (frame: Int, time: Double)?  // where a paused recording stands, and since when
    private var still = false  // and its devices have delivered their last blocks: whatever comes now is not placed anywhere
    var muted: Bool { lock.withLock { cutoff.isFinite } }
    func silence(at time: Double) { lock.withLock { cutoff = min(cutoff, time) } }
    func stop(at time: Double) {
        lock.withLock {
            cutoff = min(cutoff, time)
            lastFrame = held?.frame ?? Int(((time - began) * 16000).rounded())
        }
    }
    func resume(at time: Double) { lock.withLock { opened = time; cutoff = .infinity } }
    /// The recording is paused: nothing later is kept, and no silence is added, until `proceed`. Muting is apart from
    /// this, so that the devices can be opened again before anything they hear counts.
    func hold(at time: Double) {
        lock.withLock { if held == nil { held = (Int(((time - began) * 16000).rounded()), time) } }
    }
    /// The recording goes on at the frame where it stood, with what is heard from now.
    func proceed(at time: Double) {
        lock.withLock {
            guard let frame = held?.frame else { return }
            began = time - Double(frame) / 16000; held = nil; still = false
            opened = max(opened, time)
            sound = max(sound, time)  // the quiet of a pause is not a silent device
        }
    }
    /// Called after the device has stopped and delivered its last queued blocks.
    func drained(at time: Double) {
        writer.sync {
            guard !sealed else { return }
            resampler = nil; energy = 0; metered = 0
            let (start, stay) = lock.withLock {
                if cursor > 0, pauses.last != cursor { pauses.append(cursor) }
                still = held != nil
                return (began, held?.frame)
            }
            pad(to: stay ?? Int((time - start) * 16000))
            if stay != nil { try? output.synchronize() }  // a pause may last, and what was said before it must survive anything
            onLevel?(side, 0)
        }
    }
    func nextPause(after frame: Int) -> Int? { lock.withLock { pauses.first { $0 > frame } } }
    private var cursor = 0, resampler: Resampler?, synced = 0, energy: Float = 0, metered = 0
    var onLevel: ((Speaker, Float) -> Void)?, onFault: ((Speaker, Error?) -> Void)?
    var state: (count: Int, ended: Bool, error: Error?) { lock.withLock { (published, ended, fault) } }
    /// When the last sample other than exact zero came. A working microphone is never exactly silent.
    var lastSound: Double { lock.withLock { sound } }
    var everSound: Bool { lock.withLock { any } }
    init(dir: URL, side: Speaker, origin: Double) throws {
        self.side = side; began = origin; sound = origin
        url = dir.appendingPathComponent(side.rawValue + ".caf")
        writer = DispatchQueue(label: "Earshot.writer." + side.rawValue, qos: .userInitiated)
        try Self.header.write(to: url)
        output = try FileHandle(forWritingTo: url)
        input = try FileHandle(forReadingFrom: url)
    }
    /// A full disk is not the end: the time stays empty, and writing goes on once there is room.
    private func write(_ count: Int, _ body: () throws -> Void) {
        var failure: Error?
        do { try body(); cursor = count } catch { failure = mapError(error) }
        let changed = lock.withLock {
            defer { fault = failure }
            if failure == nil { published = count }
            return (fault != nil) != (failure != nil)
        }
        if changed { onFault?(side, failure) }
    }
    /// Called on `writer`. Every block carries its own time. Small differences between the device's clock and the
    /// common one are spread over the following sound; larger ones are a gap or a repeat.
    func append(_ x: [Float], rate: Double, at time: Double) {
        guard !sealed, !x.isEmpty, rate.isFinite, rate > 0, time.isFinite else { return }
        let (from, until, origin, over) = lock.withLock { (opened, min(cutoff, held?.time ?? .infinity), began, still) }
        guard !over, time < until, time + Double(x.count) / rate > from else { return }
        let first = Int(min(Double(x.count), max(0, ((from - time) * rate).rounded(.up))))
        let end = Int(min(Double(x.count), (until - time) * rate))
        guard first < end else { return }
        let x = first == 0 && end == x.count ? x : Array(x[first..<end])
        let time = time + Double(first) / rate
        let fresh = resampler?.rate != rate
        var r = fresh ? Resampler(rate) : resampler!
        let start = (time - origin) * 16000, off = start - r.waiting * 16000 / rate - Double(cursor)
        var step = rate / 16000, at = cursor
        if fresh || abs(off) > 320 {
            at = max(cursor, Int(start.rounded()))
            r.reset(skip: max(0, Double(cursor) - start) * step)
        } else { step *= 1 - max(-0.005, min(0.005, off * 0.1 / (Double(x.count) / step))) }
        let y = r.run(x, step: step)
        resampler = r
        guard !y.isEmpty else { return }
        write(at + y.count) {
            try output.seek(toOffset: UInt64(Self.header.count + at * 2))
            try y.map { Int16(max(-32768, min(32767, ($0 * 32768).rounded()))).littleEndian }.withUnsafeBytes { try output.write(contentsOf: $0) }
        }
        if x.contains(where: { $0 != 0 }) { lock.withLock { sound = max(sound, time); any = true } }
        for v in y { energy += v * v }
        metered += y.count
        if metered >= 530 { onLevel?(side, min(1, (energy / Float(metered)).squareRoot())); energy = 0; metered = 0 }
        if cursor - synced > 5 * 16000 { synced = cursor; try? output.synchronize() }
    }
    /// Silence up to `count`. The file system fills it with zeros.
    func pad(to count: Int) {
        // A device timer may keep ticking while another device is stuck closing.
        extend(to: min(count, lock.withLock { min(lastFrame, held?.frame ?? .max) }))
    }
    private func extend(to count: Int) {
        guard !sealed, count > cursor else { return }
        write(count) { try output.truncate(atOffset: UInt64(Self.header.count + count * 2)) }
    }
    func close(at count: Int) {
        writer.sync {
            guard !sealed else { return }
            extend(to: count)
            sealed = true
            do {
                try output.synchronize()
                try output.close()
                guard try Self.length(url) == count else { throw CoreError.decode }
            } catch { lock.withLock { fault = fault ?? mapError(error) } }
            lock.withLock { ended = true }
        }
    }
    func read(from frame: Int, count: Int) throws -> [Float] {
        var x = [Int16](repeating: 0, count: count)
        try x.withUnsafeMutableBytes { raw in
            var got = 0
            while got < raw.count {
                let n = pread(input.fileDescriptor, raw.baseAddress! + got, raw.count - got, off_t(Self.header.count + frame * 2 + got))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw CoreError.engine("Cannot read the recorded audio.") }
                got += n
            }
        }
        return x.map { Float(Int16(littleEndian: $0)) / 32768 }
    }
    static func length(_ url: URL) throws -> Int {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try length(file)
    }
    static func length(_ file: FileHandle) throws -> Int { max(0, Int(try file.seekToEnd()) - header.count) / 2 }
}

/// A recording's folder. The file "open" is there until the transcript is saved, and locked while its sound is being written.
final class Journal: @unchecked Sendable {
    let id = UUID(), dir: URL, marker: URL, tracks: [Speaker: Track]
    private let lockFile: FileHandle
    init(_ store: Store, call: Bool, origin: Double) throws {
        dir = store.recordings.appendingPathComponent(id.uuidString)
        marker = dir.appendingPathComponent("open")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data().write(to: marker)
            lockFile = try FileHandle(forWritingTo: marker)
            // Waits: unfinished() may be looking at this folder just now, for a moment.
            guard flock(lockFile.fileDescriptor, LOCK_EX) == 0 else { throw CoreError.engine("Cannot lock the recording.") }
            var made = [Speaker: Track]()
            for side in call ? Speaker.allCases : [.me] { made[side] = try Track(dir: dir, side: side, origin: origin) }
            tracks = made
        } catch { try? fm.removeItem(at: dir); throw error }
    }
    /// Release only once writers are finished.
    func release() { try? lockFile.close() }
    static func files(_ dir: URL) -> RecordingFiles? {
        let me = dir.appendingPathComponent("me.caf"), other = dir.appendingPathComponent("others.caf")
        let count = max((try? Track.length(me)) ?? 0, (try? Track.length(other)) ?? 0)
        guard fm.fileExists(atPath: me.path), count > 0 else { return nil }
        return RecordingFiles(me: me, others: fm.fileExists(atPath: other.path) ? other : nil, duration: Double(count) / 16000)
    }
    static func unfinished(_ store: Store) -> [RecordingFiles] {
        let dirs = (try? fm.contentsOfDirectory(at: store.recordings, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir in
            guard let h = try? FileHandle(forReadingFrom: dir.appendingPathComponent("open")) else { return nil }
            defer { try? h.close() }
            guard flock(h.fileDescriptor, LOCK_EX | LOCK_NB) == 0, let saved = files(dir) else { return nil }
            // A crash can beat the next silence padding tick, even before the first
            // microphone sample. Complete the silent tail while holding the journal lock.
            // A file whose length cannot be read is left alone: setting it could cut its sound.
            let frames = Int((saved.duration * 16000).rounded())
            for url in [saved.me, saved.others].compactMap({ $0 }) {
                guard let file = try? FileHandle(forWritingTo: url) else { continue }
                if let count = try? Track.length(file), count < frames { try? file.truncate(atOffset: UInt64(Track.header.count + frames * 2)) }
                try? file.close()
            }
            return saved
        }
    }
    /// Leaves the marker while the sound is still being written.
    static func saved(_ dir: URL) {
        let marker = dir.appendingPathComponent("open")
        guard let h = try? FileHandle(forReadingFrom: marker) else { return }
        defer { try? h.close() }
        if flock(h.fileDescriptor, LOCK_EX | LOCK_NB) == 0 { try? fm.removeItem(at: marker) }
    }
}
