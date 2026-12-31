import AVFoundation
import CoreAudio
import Synchronization

// Kept free of the rest of the core: the tap test compiles only this file, so its ad-hoc signature,
// and with it the user's permission, changes only when the capture code does.

/// Seconds that every device agrees on. It stands still while the Mac sleeps, so a nap leaves no hole.
func captureTime(_ host: UInt64 = mach_absolute_time()) -> Double { AVAudioTime.seconds(forHostTime: host) }

let systemObject = AudioObjectID(kAudioObjectSystemObject)
private func addr(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}
func property<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T {
    var a = addr(selector), size = UInt32(MemoryLayout<T>.size), result = initial
    let status = withUnsafeMutableBytes(of: &result) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0.baseAddress!) }
    return status == noErr ? result : initial
}
func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var a = addr(selector), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(systemObject, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    guard AudioObjectGetPropertyData(systemObject, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return Array(ids.prefix(Int(size) / 4))
}
func audioObject(pid: pid_t) -> AudioObjectID {
    var a = addr(kAudioHardwarePropertyTranslatePIDToProcessObject), p = pid, size: UInt32 = 4, id: AudioObjectID = 0
    _ = AudioObjectGetPropertyData(systemObject, &a, 4, &p, &size, &id)
    return id
}

/// Core Audio has no public way to ask whether system audio recording is allowed; refusal only looks like silence.
/// nil: not decided yet, or macOS no longer answers.
func systemAudioAllowed() -> Bool? {
    typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY),
          let f = dlsym(tcc, "TCCAccessPreflight") else { return nil }
    switch unsafeBitCast(f, to: Preflight.self)("kTCCServiceAudioCapture" as CFString, nil) {
    case 0: return true
    case 1: return false
    default: return nil
    }
}

struct DeviceError: Error, CustomStringConvertible {
    let status: OSStatus, step: String
    var description: String { "Core Audio could not \(step) (error \(status))." }
    static func check(_ s: OSStatus, _ step: String) throws { if s != noErr { throw DeviceError(status: s, step: step) } }
}

/// Mono blocks, their sample rate and the time of their first sample.
typealias Receive = @Sendable ([Float], Double, Double) -> Void

/// Carries blocks from the audio thread to another one. The writing side only copies: it never allocates, locks or
/// waits. When the reading side is too far behind, blocks are dropped and counted.
final class Ring: @unchecked Sendable {
    private struct Block { var count = 0, host: UInt64 = 0 }
    private let samples: UnsafeMutablePointer<Float>, blocks: UnsafeMutablePointer<Block>, size: Int, slots = 1 << 13
    // Counts since the start; the place in the ring is the remainder. Only the writer changes `written`, only the reader `read`.
    private let written = Atomic<Int>(0), read = Atomic<Int>(0), freed = Atomic<Int>(0)
    private let last = Atomic<UInt64>(mach_absolute_time()), lost = Atomic<Int>(0)
    private var end = 0, start = 0
    /// Room for 21 s at 48 kHz.
    init(size: Int = 1 << 20) {
        self.size = size
        samples = .allocate(capacity: size); samples.initialize(repeating: 0, count: size)
        blocks = .allocate(capacity: slots); blocks.initialize(repeating: Block(), count: slots)
    }
    deinit { samples.deallocate(); blocks.deallocate() }
    /// When the device last delivered, whether or not there was room.
    var heard: UInt64 { last.load(ordering: .relaxed) }
    /// Blocks dropped since the last call.
    func takeLost() -> Int { lost.exchange(0, ordering: .relaxed) }
    /// On the audio thread.
    func push(_ list: UnsafePointer<AudioBufferList>, at host: UInt64) {
        let count = Int(list.pointee.mNumberBuffers)
        let first = UnsafeRawPointer(list).advanced(by: MemoryLayout<AudioBufferList>.offset(of: \.mBuffers)!).assumingMemoryBound(to: AudioBuffer.self)
        var n = 0, channels = 0
        for b in 0..<count where first[b].mData != nil && first[b].mNumberChannels > 0 && first[b].mDataByteSize > 0 {
            let c = Int(first[b].mNumberChannels), frames = Int(first[b].mDataByteSize) / 4 / c
            n = channels == 0 ? frames : min(n, frames)
            channels += c
        }
        guard n > 0 else { return }
        last.store(mach_absolute_time(), ordering: .relaxed)
        let w = written.load(ordering: .relaxed)
        guard end + n - freed.load(ordering: .acquiring) <= size, w - read.load(ordering: .acquiring) < slots else {
            lost.wrappingAdd(1, ordering: .relaxed); return
        }
        for i in 0..<n { samples[(end + i) & (size - 1)] = 0 }
        let gain = 1 / Float(channels)
        for b in 0..<count {
            guard let data = first[b].mData, first[b].mNumberChannels > 0, first[b].mDataByteSize > 0 else { continue }
            let c = Int(first[b].mNumberChannels), x = data.assumingMemoryBound(to: Float.self)
            for i in 0..<n { for j in 0..<c { samples[(end + i) & (size - 1)] += x[i * c + j] * gain } }
        }
        blocks[w & (slots - 1)] = Block(count: n, host: host)
        end += n
        written.store(w + 1, ordering: .releasing)
    }
    func pop() -> (audio: [Float], host: UInt64)? {
        let r = read.load(ordering: .relaxed)
        guard r < written.load(ordering: .acquiring) else { return nil }
        let block = blocks[r & (slots - 1)], from = start
        let x = [Float](unsafeUninitializedCapacity: block.count) { out, n in
            for i in 0..<block.count { out[i] = samples[(from + i) & (size - 1)] }
            n = block.count
        }
        start += block.count
        freed.store(start, ordering: .releasing); read.store(r + 1, ordering: .releasing)
        return (x, block.host)
    }
}

/// The calls that run one device. The tests have their own.
struct DeviceCalls {
    var create = AudioDeviceCreateIOProcID, start = AudioDeviceStart, stop = AudioDeviceStop, destroy = AudioDeviceDestroyIOProcID
    /// nil: macOS did not say.
    var alive: (AudioObjectID) -> Bool? = { device in
        var a = addr(kAudioDevicePropertyDeviceIsAlive), size: UInt32 = 4, yes: UInt32 = 0
        switch AudioObjectGetPropertyData(device, &a, 0, nil, &size, &yes) {
        case noErr: return yes != 0
        case kAudioHardwareBadObjectError, kAudioHardwareBadDeviceError: return false  // there is no such device any more
        default: return nil
        }
    }
}

/// Reads one device's input. `receive` runs on `queue`, about 20 ms behind the device.
final class Reader: @unchecked Sendable {
    private let device: AudioObjectID, queue: DispatchQueue, ring = Ring(), receive: Receive, timer: DispatchSourceTimer
    private var proc: AudioDeviceIOProcID?, rate: Double
    private let calls: DeviceCalls
    var heard: Double { captureTime(ring.heard) }
    func takeLost() -> Int { ring.takeLost() }
    init(_ device: AudioObjectID, rate: Double, queue: DispatchQueue, calls: DeviceCalls = DeviceCalls(), _ receive: @escaping Receive) throws {
        self.calls = calls; self.device = device; self.rate = rate; self.queue = queue; self.receive = receive
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.02, repeating: 0.02, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.resume()
        // Core Audio's own hold on the ring, given back only once it promises not to call any more.
        let held = Unmanaged.passRetained(ring)
        do {
            // Not the variant with a queue: Core Audio waits for that queue.
            try DeviceError.check(calls.create(device, { _, _, input, time, _, _, context in
                let t = time.pointee
                Unmanaged<Ring>.fromOpaque(context!).takeUnretainedValue().push(input, at: t.mFlags.contains(.hostTimeValid) ? t.mHostTime : mach_absolute_time())
                return noErr
            }, held.toOpaque(), &proc), "open the audio device")
            try DeviceError.check(calls.start(device, proc), "start the audio device")
        } catch { if proc == nil { held.release() }; close(); throw error }
    }
    private func drain() {
        // The rate may change while the device runs. Asked here, it is wrong for 20 ms at most.
        let now = property(device, kAudioDevicePropertyNominalSampleRate, 0.0)
        if now > 0 { rate = now }
        while let block = ring.pop() { receive(block.audio, rate, captureTime(block.host)) }
    }
    @discardableResult private func close() -> Bool {
        timer.cancel()
        guard let proc else { return true }
        let stopped = calls.stop(device, proc) == noErr, destroyed = calls.destroy(device, proc) == noErr
        self.proc = nil
        // Otherwise it may go on writing to the ring, which then has to stay for ever.
        if destroyed { Unmanaged.passUnretained(ring).release() }
        return stopped || destroyed || calls.alive(device) == false
    }
    /// The last sound arrives on `queue`. This does not wait for it: a slow disk must not keep a device open. False: macOS refused.
    @discardableResult func stop() -> Bool {
        guard proc != nil else { return true }
        defer { queue.async { self.drain() } }
        return close()
    }
    deinit { close() }
}

/// Calls back on `queue` when a property of the audio system changes.
final class Watch {
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue, block: AudioObjectPropertyListenerBlock
    init(_ selector: AudioObjectPropertySelector, on queue: DispatchQueue, _ change: @escaping @Sendable () -> Void) {
        address = addr(selector); self.queue = queue; block = { _, _ in change() }
        AudioObjectAddPropertyListenerBlock(systemObject, &address, queue, block)
    }
    deinit { AudioObjectRemovePropertyListenerBlock(systemObject, &address, queue, block) }
}

/// The sound of some processes, or of all but some. They stay audible and unchanged.
final class Tap {
    private var tap: AudioObjectID = 0, reader: Reader?
    private(set) var aggregate: AudioObjectID = 0
    private let description: CATapDescription
    var heard: Double { reader?.heard ?? 0 }
    func takeLost() -> Int { reader?.takeLost() ?? 0 }
    init(ids: [AudioObjectID], global: Bool = false, mute: Bool = false, queue: DispatchQueue, _ receive: @escaping Receive) throws {
        description = global ? CATapDescription(monoGlobalTapButExcludeProcesses: ids) : CATapDescription(monoMixdownOfProcesses: ids)
        description.isPrivate = true; description.name = "Earshot"; description.muteBehavior = mute ? .mutedWhenTapped : .unmuted
        do {
            try DeviceError.check(AudioHardwareCreateProcessTap(description, &tap), "tap the call's sound")
            let f = property(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())
            guard f.mSampleRate > 0, f.mFormatID == kAudioFormatLinearPCM, f.mBitsPerChannel == 32, f.mFormatFlags & kAudioFormatFlagIsFloat != 0
            else { throw DeviceError(status: kAudioDeviceUnsupportedFormatError, step: "read the tap's format") }
            // Without the auto-start key, silence is delivered until the app plays, so a recording can begin before the call.
            let config: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Earshot Capture", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]]
            try DeviceError.check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate), "create the capture device")
            reader = try Reader(aggregate, rate: f.mSampleRate, queue: queue, receive)
        } catch {
            guard stop() else { throw DeviceError(status: kAudioHardwareUnspecifiedError, step: "close the call's sound") }
            throw error
        }
    }
    /// Follows helper processes that come and go, without interrupting the capture.
    func update(ids: [AudioObjectID]) throws {
        description.processes = ids
        var a = addr(kAudioTapPropertyDescription), d = Unmanaged.passUnretained(description)
        try DeviceError.check(AudioObjectSetPropertyData(tap, &a, 0, nil, UInt32(MemoryLayout.size(ofValue: d)), &d), "follow the app's processes")
    }
    @discardableResult func stop() -> Bool {
        reader?.stop(); reader = nil
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        guard tap != 0 else { return true }
        defer { tap = 0 }
        return [noErr, kAudioHardwareBadObjectError].contains(AudioHardwareDestroyProcessTap(tap))
    }
    deinit { stop() }
}
