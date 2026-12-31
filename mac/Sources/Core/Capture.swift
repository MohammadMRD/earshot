import AppKit
import CoreAudio
import CTinyASR

/// Which app owns each process that uses audio. Teams, Mattermost, Chrome and Safari play from helper processes.
struct ProcessList {
    struct Entry { let id: AudioObjectID, owner: String?, playing: Bool }
    let apps: [AudioApp], entries: [Entry]
    init(apps: [AudioApp], entries: [Entry]) { self.apps = apps; self.entries = entries }
    /// macOS's "responsible" process comes last: for an app started from a terminal it is the terminal. Safari's helpers,
    /// started by the system from its own folder, are found only that way.
    static func owner(_ pid: pid_t, _ apps: [pid_t: String], parent: (pid_t) -> pid_t, responsible: (pid_t) -> pid_t, named: () -> String?) -> String? {
        var p = pid
        for _ in 0..<20 where p > 1 { if let app = apps[p] { return app }; p = parent(p) }
        return named() ?? apps[responsible(pid)]
    }
    init() {
        let visible = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.processIdentifier != getpid() }
        var pidOwners = [pid_t: String]()
        for app in visible { pidOwners[app.processIdentifier] = app.bundleIdentifier }
        entries = objects(kAudioHardwarePropertyProcessObjectList).map { id in
            let pid = property(id, kAudioProcessPropertyPID, pid_t(0))
            let playing = property(id, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0
            let owner = Self.owner(pid, pidOwners, parent: earshot_parent, responsible: earshot_responsible) {
                var path = [CChar](repeating: 0, count: 4096)
                if earshot_path(pid, &path, UInt32(path.count)) > 0 {
                    let executable = String(cString: path)
                    if let app = visible.first(where: { app in app.bundleURL.map { executable.hasPrefix($0.path + "/") } ?? false }) { return app.bundleIdentifier }
                }
                let bid = property(id, kAudioProcessPropertyBundleID, Optional<Unmanaged<CFString>>.none)?.takeRetainedValue() as String?
                return visible.compactMap(\.bundleIdentifier).sorted { $0.count > $1.count }.first { bid == $0 || bid?.hasPrefix($0 + ".") == true }
            }
            return Entry(id: id, owner: owner, playing: playing)
        }
        let active = Set(entries.filter(\.playing).compactMap(\.owner))
        var seen = Set<String>()
        apps = visible.compactMap { app in
            guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return AudioApp(bundleID: id, name: app.localizedName ?? id, playing: active.contains(id))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Where a recording's sound comes from. The tests have their own.
protocol SoundSource: AnyObject, Sendable {
    func start() throws
    /// start() waits for the user to answer macOS. Nothing can be heard yet.
    var asking: Bool { get }
    /// False: the microphone was not closed.
    @discardableResult func mute(_ on: Bool) -> Bool
    /// Closes the device of one side for good, also while start() still runs. Waits for this device only. False: it was not closed.
    @discardableResult func stop(_ side: Speaker) -> Bool
    /// A pause: closes every device and opens none until `proceed`. Returns the sides that are not closed by then.
    func rest(by limit: DispatchTime) -> [Speaker]
    /// Opens the devices again after `rest`. Throws if nothing could be recorded.
    func proceed() throws
}
extension SoundSource {
    var asking: Bool { false }
    func rest(by limit: DispatchTime) -> [Speaker] { [] }
    func proceed() throws {}
}

protocol Device: AnyObject {
    var heard: Double { get }
    func takeLost() -> Int
    @discardableResult func stop() -> Bool
}
extension Reader: Device {}
extension Tap: Device {}

/// Keeps the microphone and the tap running while devices, processes and sleep change under them.
/// Reacts at once to new processes and default devices; asking twice a second covers everything else.
final class Hardware: SoundSource, @unchecked Sendable {
    /// Each device has a queue: one that hangs must not keep the other one open.
    private let mics = DispatchQueue(label: "Earshot.microphones", qos: .userInitiated), taps = DispatchQueue(label: "Earshot.taps", qos: .userInitiated)
    private let me: Track, others: Track?, selected: [String], emit: Emit
    // On `mics`.
    private var mic: (any Device)?, input: AudioObjectID = 0, inputRate = 0.0, micSince = 0.0, micTimer: DispatchSourceTimer?, micWatch: Watch?
    // On `taps`.
    private var tap: (any Device)?, output: AudioObjectID = 0, outputRate = 0.0, tapTimer: DispatchSourceTimer?, tapWatches = [Watch]()
    private var tapped = [AudioObjectID](), playing = false, present = [String: String](), names = [String: String]()
    // Under `lock`.
    private let lock = NSLock()
    private var tokens = [NSObjectProtocol](), asleep = false, stopped = false, paused = false, waiting = false, warned = Set<String>()
    private var resting: Bool { lock.withLock { asleep || stopped || paused } }
    /// The answer ends this, not the return of the call that made macOS ask: the device may hang after it.
    var asking: Bool { lock.withLock { waiting } && allowed() == nil }
    typealias OpenMic = (AudioObjectID, Double, DispatchQueue, @escaping Receive) throws -> any Device
    typealias OpenTap = ([AudioObjectID], Bool, DispatchQueue, @escaping Receive) throws -> any Device
    private let allowed: () -> Bool?, openMic: OpenMic, openTap: OpenTap, running: () -> ProcessList
    init(_ journal: Journal, selected: [String], allowed: @escaping () -> Bool? = systemAudioAllowed, running: @escaping () -> ProcessList = { ProcessList() },
         openMic: @escaping OpenMic = { try Reader($0, rate: $1, queue: $2, $3) }, openTap: @escaping OpenTap = { try Tap(ids: $0, global: $1, queue: $2, $3) },
         emit: @escaping Emit) {
        me = journal.tracks[.me]!; others = journal.tracks[.others]
        self.selected = selected; self.allowed = allowed; self.running = running; self.openMic = openMic; self.openTap = openTap; self.emit = emit
    }
    /// Says a problem once, until it is over.
    private func problem(_ key: String, _ text: String?) {
        guard let text else { lock.withLock { _ = warned.remove(key) }; return }
        if lock.withLock({ warned.insert(key).inserted }) { emit(.warning(text, urgent: true)) }
    }
    private func every(_ queue: DispatchQueue, _ tick: @escaping () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler(handler: tick)
        timer.resume()
        return timer
    }
    func start() throws {
        // The first tap makes macOS ask for permission and waits here for the answer. The microphone opens only
        // after it: nobody knows yet whether there will be a recording.
        if others != nil { try taps.sync {
            let known = allowed()
            if known == false { throw CoreError.systemAudioDenied }
            lock.withLock { waiting = known == nil }
            defer { lock.withLock { waiting = false } }
            do { try refreshTap() } catch { problem("tap", "\(error) Trying again.") }
            if allowed() == false { throw CoreError.systemAudioDenied }
        } }
        try mics.sync {
            if lock.withLock({ stopped }) { throw CancellationError() }
            // A call goes on without a microphone; dictation cannot.
            // Paused already: sound came, and the user did not wait for this.
            do { if !lock.withLock({ paused }) { try refreshMic() } } catch { if others == nil { throw error }; problemMic(error) }
            micWatch = Watch(kAudioHardwarePropertyDefaultInputDevice, on: mics) { [weak self] in self?.tickMic() }
            micTimer = every(mics) { [weak self] in self?.tickMic() }
        }
        if others != nil { try taps.sync {
            if lock.withLock({ stopped }) { throw CancellationError() }
            tapWatches = [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice].map { Watch($0, on: taps) { [weak self] in self?.tickTap() } }
            tapTimer = every(taps) { [weak self] in self?.tickTap() }
        } }
        let nc = NSWorkspace.shared.notificationCenter
        for (name, down) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            let token = nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                lock.withLock { self.asleep = down }
                mics.async { if down { self.releaseMic() } else { self.tickMic() } }
                taps.async { if down { self.releaseTap() } else { self.tickTap() } }
            }
            if lock.withLock({ if !stopped { tokens.append(token) }; return stopped }) { nc.removeObserver(token) }
        }
    }
    private func closeMic() -> Bool { defer { mic = nil }; return mic?.stop() ?? true }
    private func closeTap() -> Bool { defer { tap = nil }; return tap?.stop() ?? true }
    /// While the recording goes on nobody else would say it.
    private func releaseMic() { if !closeMic() { emit(.leftOpen(.me)) } }
    private func releaseTap() { if !closeTap() { emit(.leftOpen(.others)) } }
    func mute(_ on: Bool) -> Bool {
        guard others != nil else { return true }
        return mics.sync {
            if on {
                input = 0
                problem("mic", nil); problem("mute", nil)
                return closeMic()
            }
            if !resting { do { try refreshMic() } catch { problemMic(error) } }
            return true
        }
    }
    private func problemMic(_ error: Error) {
        guard !me.muted else { return }
        problem("mic", error as? CoreError == .micMissing ? "No microphone. Your side is silent until one is connected." : "\(error) Trying again.")
    }
    private func countLost(_ device: (any Device)?) {
        let lost = device?.takeLost() ?? 0
        if lost > 0 { emit(.warning("This Mac is too busy to save all the sound. \(lost) short pieces are missing.", urgent: true)) }
    }
    /// A side without a device gets silence, two seconds late to let blocks on their way arrive first.
    private func pad(_ track: Track) {
        let t = captureTime() - 2
        track.writer.async { track.pad(to: Int((t - track.origin) * 16000)) }
    }
    private func tickMic() {
        guard !resting else { return }
        do { try refreshMic(); problem("mic", nil) } catch { problemMic(error) }
        pad(me); countLost(mic)
        let quiet = captureTime() - 10
        problem("mute", !me.muted && mic != nil && micSince < quiet && me.lastSound < quiet ? "No sound at all from the microphone. Check that it is not muted." : nil)
    }
    private func tickTap() {
        guard !resting, let others else { return }
        do { try refreshTap(); problem("tap", nil) } catch { problem("tap", "\(error) Trying again.") }
        pad(others); countLost(tap)
        // Quiet is normal in a call. Only macOS can say that the permission is missing. If it will not, silence while an app plays is a hint.
        let known = allowed(), hint = known == nil && !others.everSound && playing && others.lastSound < captureTime() - 10
        problem("permission", known == false || hint
            ? "Only silence arrives from the call. If you can hear it, allow Earshot in System Settings, Privacy & Security, Screen & System Audio Recording." : nil)
    }
    private func refreshMic() throws {
        guard !me.muted else { return }
        let device = property(systemObject, kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(0))
        let rate = property(device, kAudioDevicePropertyNominalSampleRate, 0.0)
        if let mic, device == input, rate == inputRate, captureTime() - mic.heard < 3 { return }
        let before = input
        releaseMic()
        guard device != 0, rate > 0 else { throw CoreError.micMissing }
        guard !me.muted else { return }
        mic = try openMic(device, rate, me.writer) { [me] in me.append($0, rate: $1, at: $2) }
        input = device; inputRate = rate
        if before == 0 { micSince = captureTime() }
        if !me.muted, before != 0, before != device {
            let name = property(device, kAudioObjectPropertyName, Optional<Unmanaged<CFString>>.none)?.takeRetainedValue() as String?
            emit(.warning("Now using the microphone “\(name ?? "default")”."))
        }
    }
    private func refreshTap() throws {
        guard let others else { return }
        let list = running(), global = selected.isEmpty
        let ids = (global ? [audioObject(pid: getpid())].filter { $0 != 0 } : list.entries.filter { $0.owner.map(selected.contains) ?? false }.map(\.id)).sorted()
        let visible = Dictionary(uniqueKeysWithValues: list.apps.filter { selected.contains($0.bundleID) }.map { ($0.bundleID, $0.name) })
        for (id, name) in present where visible[id] == nil { emit(.warning("\(name) quit. Recording goes on.", urgent: true)) }
        present = visible; names.merge(visible) { $1 }
        playing = list.entries.contains { $0.playing && ids.contains($0.id) != global }
        let device = property(systemObject, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
        let rate = property(device, kAudioDevicePropertyNominalSampleRate, 0.0)
        if let tap, device == output, rate == outputRate, captureTime() - tap.heard < 3 {
            guard ids != tapped else { return }
            // If macOS refuses to change the running tap, a new one is made below.
            if let tap = tap as? Tap, (try? tap.update(ids: ids)) != nil { tapped = ids; return }
        }
        releaseTap()
        tap = try openTap(ids, global, others.writer) { others.append($0, rate: $1, at: $2) }
        output = device; outputRate = rate; tapped = ids
    }
    func rest(by limit: DispatchTime) -> [Speaker] {
        lock.withLock { paused = true }
        let all = DispatchGroup()
        nonisolated(unsafe) var left: [Speaker] = others == nil ? [.me] : [.me, .others]
        mics.async(group: all) { [self] in
            input = 0
            problem("mic", nil); problem("mute", nil)
            if closeMic() { lock.withLock { left.removeAll { $0 == .me } } }
        }
        if others != nil { taps.async(group: all) { [self] in if closeTap() { lock.withLock { left.removeAll { $0 == .others } } } } }
        _ = all.wait(timeout: limit)
        return lock.withLock { left }
    }
    func proceed() throws {
        lock.withLock { paused = false }
        if others != nil { try taps.sync {
            if lock.withLock({ stopped }) { throw CancellationError() }
            if allowed() == false { throw CoreError.systemAudioDenied }
            // Whenever it quit, before the pause or in it.
            if !selected.isEmpty {
                let open = Set(running().apps.map(\.bundleID))
                if let gone = selected.first(where: { !open.contains($0) }) { throw CoreError.engine("\(names[gone] ?? "The app of the call") is closed. Open it, then resume.") }
            }
            try refreshTap()
        } }
        try mics.sync {
            // paused again: an earlier device took too long, and nobody waits for this one
            if lock.withLock({ stopped || paused }) { throw CancellationError() }
            // Both sides were asked for: without the microphone nothing goes on. Muted, it is not opened at all.
            try refreshMic()
        }
    }
    func stop(_ side: Speaker) -> Bool {
        let old = lock.withLock { stopped = true; defer { tokens = [] }; return tokens }
        for t in old { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        return side == .me ? mics.sync {
            micTimer?.cancel(); countLost(mic); defer { micWatch = nil }
            return closeMic()
        } : taps.sync {
            tapTimer?.cancel(); countLost(tap); defer { tapWatches = [] }
            return closeTap()
        }
    }
}
