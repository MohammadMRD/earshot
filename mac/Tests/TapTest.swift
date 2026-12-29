import AVFoundation
import CoreAudio

// A real process tap on players started here and on nothing else. The tap mutes them. Compiled with Devices.swift alone.
// TapTest <clip> <report> <captured.caf> | TapTest player <clip> <gate>

final class Pid: @unchecked Sendable { var pid: pid_t = 0, joined = false }

final class Meter: @unchecked Sendable {
    private let lock = NSLock()
    private var blocks = 0, energy = 0.0, frames = 0, next: Double?, jump = 0.0
    private var file: AVAudioFile?, loud = 0
    private(set) var rate = 0.0
    let url: URL
    init(_ url: URL) { self.url = url }
    func add(_ x: [Float], _ rate: Double, _ time: Double) {
        lock.withLock {
            blocks += 1; frames += x.count; self.rate = rate
            for v in x { energy += Double(v * v) }
            // Samples from the first to the last that is not zero, so the tone's own zeros count.
            if let a = x.firstIndex(where: { abs($0) > 1e-5 }), let b = x.lastIndex(where: { abs($0) > 1e-5 }) { loud += b - a + 1 }
            if let next { jump = max(jump, abs(time - next)) }
            next = time + Double(x.count) / rate
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            if file == nil { file = try? AVAudioFile(forWriting: url, settings: format.settings) }
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(x.count))!
            b.frameLength = b.frameCapacity
            x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
            try? file?.write(from: b)
        }
    }
    /// Blocks, RMS and the largest timestamp jump since the last call.
    func take(loud _: Bool) -> (loud: Int, rate: Double) { lock.withLock { defer { loud = 0 }; return (loud, rate) } }
    func take() -> (blocks: Int, rms: Double, jump: Double) {
        lock.withLock {
            defer { blocks = 0; energy = 0; frames = 0; jump = 0 }
            return (blocks, (energy / Double(max(1, frames))).squareRoot(), jump)
        }
    }
}

func until(_ seconds: Double, _ ready: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !ready() { if Date() > end { return false }; usleep(20000) }
    return true
}

func player(_ clip: String, _ gate: String) throws {
    let p = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: clip))
    p.prepareToPlay()
    guard until(20, { FileManager.default.fileExists(atPath: gate) }) else { return }
    p.play()
    _ = until(25) { !p.isPlaying }
}

func run(_ clip: String, _ captured: String) throws -> String {
    var lines = ["permission before: \(systemAudioAllowed().map { $0 ? "allowed" : "refused" } ?? "undecided")"]
    if systemAudioAllowed() == false { return (["FAIL system audio recording is refused for this test"] + lines).joined(separator: "\n") }
    func start(_ gate: String) throws -> Process {
        try? FileManager.default.removeItem(atPath: gate)
        let p = Process(); p.executableURL = Bundle.main.executableURL; p.arguments = ["player", clip, gate]
        try p.run(); return p
    }
    var ok = true
    func note(_ good: Bool, _ s: String) { ok = ok && good; lines.append((good ? "ok   " : "FAIL ") + s) }
    let meter = Meter(URL(fileURLWithPath: captured))
    let began = Date()
    let queue = DispatchQueue(label: "tap test"), before = (objects(kAudioHardwarePropertyTapList).count, objects(kAudioHardwarePropertyDevices).count)
    let tap = try Tap(ids: [], mute: true, queue: queue) { meter.add($0, $1, $2) }
    lines.append(String(format: "tap opened in %.2f s, permission now: %@", Date().timeIntervalSince(began), systemAudioAllowed().map { $0 ? "allowed" : "refused" } ?? "undecided"))
    var players = [Process]()
    defer { for p in players where p.isRunning { p.terminate(); p.waitUntilExit() }; tap.stop() }
    _ = until(3) { meter.take().blocks > 0 }
    usleep(500000)
    var m = meter.take()
    note(m.blocks > 10 && m.rms == 0, "no process yet: \(m.blocks) blocks of silence in 0.5 s")
    let gates = [captured + ".a", captured + ".b"]
    var ids = [AudioObjectID]()
    for (i, gate) in gates.enumerated() {
        let p = try start(gate); players.append(p)
        var id: AudioObjectID = 0
        guard until(4, { id = audioObject(pid: p.processIdentifier); return id != 0 }) else { note(false, "player \(i) unknown to Core Audio"); break }
        ids.append(id); try tap.update(ids: ids); usleep(300000)
        m = meter.take()
        note(m.blocks > 5 && m.jump < 0.003, String(format: "process %d joined the running tap: %d blocks, largest gap %.2f ms", i, m.blocks, m.jump * 1000))
        FileManager.default.createFile(atPath: gate, contents: nil)
        _ = until(3) { property(id, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0 }
        if i == 0 {
            // A dictation opens the microphone a second time during a call: two readers of one device must not disturb each other.
            let rate = property(tap.aggregate, kAudioDevicePropertyNominalSampleRate, 0.0), extra = Meter(URL(fileURLWithPath: captured + ".second.caf"))
            var jumps = 0.0, heard = 0
            _ = until(4) { meter.take().rms > 0.001 }
            for _ in 0..<5 {
                let second = try Reader(tap.aggregate, rate: rate, queue: DispatchQueue(label: "second")) { extra.add($0, $1, $2) }
                usleep(300000); second.stop(); usleep(100000)
                jumps = max(jumps, meter.take().jump); heard += extra.take().blocks > 10 ? 1 : 0
            }
            note(heard == 5 && jumps < 0.003, String(format: "second reader opened and closed 5 times: got sound %d times, largest gap in the first %.2f ms", heard, jumps * 1000))
            players[0].waitUntilExit(); _ = try? tap.update(ids: []); ids = [] } else { sleep(4) }
        m = meter.take()
        note(m.rms > 0.001 && m.jump < 0.003, String(format: "player %d heard: rms %.4f, %d blocks, largest gap %.2f ms", i, m.rms, m.blocks, m.jump * 1000))
    }
    players.last?.terminate(); players.last?.waitUntilExit(); usleep(300000); _ = meter.take(); usleep(300000)
    m = meter.take()
    note(m.blocks > 5 && m.rms < 0.0001, "after the app quit: \(m.blocks) blocks of silence")
    // A helper that plays the moment it starts, as a browser's does: a quiet tone of exactly one second.
    let tone = URL(fileURLWithPath: captured + ".tone.caf"), format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    try autoreleasepool {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!; b.frameLength = 48000
        for i in 0..<48000 { b.floatChannelData![0][i] = 0.03 * Float(sin(Double(i) * 0.06)) }
        try AVAudioFile(forWriting: tone, settings: format.settings).write(from: b)
    }
    let joined = DispatchSemaphore(value: 0), wanted = Pid(), known = DispatchQueue(label: "watch")
    let watch = Watch(kAudioHardwarePropertyProcessObjectList, on: known) {
        let id = audioObject(pid: wanted.pid)
        if wanted.pid != 0, id != 0, !wanted.joined { wanted.joined = true; try? tap.update(ids: [id]); joined.signal() }
    }
    var lost = [Double]()
    for _ in 0..<3 {
        known.sync { wanted.pid = 0; wanted.joined = false }; try tap.update(ids: []); _ = meter.take(loud: true)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = [tone.path]
        try known.sync { try p.run(); wanted.pid = p.processIdentifier }
        note(joined.wait(timeout: .now() + 3) == .success, "helper that plays at once was noticed"); p.waitUntilExit(); usleep(200000)
        lost.append(1000 - Double(meter.take(loud: true).loud) / 48)
    }
    withExtendedLifetime(watch) {}
    note(lost.allSatisfy { $0 < 60 }, "of its first second were missing: " + lost.map { String(format: "%.0f ms", max(0, $0)) }.joined(separator: ", "))
    note(tap.takeLost() == 0, "no block dropped")
    note(abs(property(tap.aggregate, kAudioDevicePropertyNominalSampleRate, 0.0) - meter.rate) < 1, "device and tap agree on the rate \(meter.rate)")
    tap.stop(); usleep(200000)
    let after = (objects(kAudioHardwarePropertyTapList).count, objects(kAudioHardwarePropertyDevices).count)
    note(after == before, "tap and device are gone after stop: \(before) before, \(after) after")
    gates.forEach { try? FileManager.default.removeItem(atPath: $0) }
    return ([(ok ? "PASS" : "FAIL") + " real tap on own muted player"] + lines).joined(separator: "\n")
}

@main struct Main {
    static func main() {
        let a = CommandLine.arguments
        if a[1] == "player" { try? player(a[2], a[3]); return }
        // Another thread, so that a permission prompt nobody answers cannot keep this process alive.
        DispatchQueue.global().asyncAfter(deadline: .now() + 100) { try? "FAIL timed out, probably waiting for the permission prompt".write(toFile: a[2], atomically: true, encoding: .utf8); exit(3) }
        let report: String
        do { report = try run(a[1], a[3]) } catch { report = "FAIL \(error)" }
        try? report.write(toFile: a[2], atomically: true, encoding: .utf8)
    }
}
