import AppKit
import CoreAudio
import CTinyASR

/// Which app owns each process that uses audio. Teams, Mattermost, Chrome and Safari play from helper processes.
struct ProcessList {
    struct Entry { let id: AudioObjectID, owner: String?, playing: Bool }
    let apps: [AudioApp], entries: [Entry]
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
    func mute(_ on: Bool)
    func stop()
}

/// Keeps the microphone and the tap running while devices, processes and sleep change under them.
/// Reacts at once to new processes and default devices; asking twice a second covers everything else.
final class Hardware: SoundSource, @unchecked Sendable {
    private let queue = DispatchQueue(label: "Earshot.devices", qos: .userInitiated)
    private let me: Track, others: Track?, selected: [String], emit: Emit
    private var mic: Reader?, tap: Tap?, timer: DispatchSourceTimer?, tokens = [NSObjectProtocol](), watches = [Watch]()
    private var input: AudioObjectID = 0, output: AudioObjectID = 0, inputRate = 0.0, outputRate = 0.0
    private var tapped = [AudioObjectID](), asleep = false, stopped = false
    private var warned = Set<String>(), present = [String: String]()
    init(_ journal: Journal, selected: [String], emit: @escaping Emit) {
        me = journal.tracks[.me]!; others = journal.tracks[.others]
        self.selected = selected; self.emit = emit
    }
    /// Says a problem once, until it is over.
    private func problem(_ key: String, _ text: String?) {
        if let text { if warned.insert(key).inserted { emit(.warning(text, urgent: true)) } } else { warned.remove(key) }
    }
    func start() throws {
        try queue.sync {
            if others != nil, systemAudioAllowed() == false { throw CoreError.systemAudioDenied }
            // The first tap makes macOS ask for permission and waits here for the answer. The microphone opens only
            // after it: nobody could stop it while this waits.
            do { try refreshTap() } catch { problem("tap", "\(error) Trying again.") }
            if others != nil, systemAudioAllowed() == false { throw CoreError.systemAudioDenied }
            try Task.checkCancellation()
            // A call goes on without a microphone; dictation cannot.
            do { try refreshMic() } catch { if others == nil { throw error }; problemMic(error) }
            let nc = NSWorkspace.shared.notificationCenter
            for (name, down) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
                tokens.append(nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.queue.async { [weak self] in
                        guard let self, !stopped else { return }
                        asleep = down
                        if down { disconnect() } else { tick() }
                    }
                })
            }
            for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
                watches.append(Watch(selector, on: queue) { [weak self] in self?.tick() })
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer; timer.resume()
        }
    }
    func mute(_ on: Bool) {
        queue.sync {
            guard others != nil, !stopped else { return }
            if on {
                mic?.stop(); mic = nil; input = 0
                problem("mic", nil); problem("mute", nil)
            } else if !asleep {
                do { try refreshMic() } catch { problemMic(error) }
            }
        }
    }
    private func problemMic(_ error: Error) {
        guard !me.muted else { return }
        problem("mic", error as? CoreError == .micMissing ? "No microphone. Your side is silent until one is connected." : "\(error) Trying again.")
    }
    private func countLost() {
        let lost = (mic?.takeLost() ?? 0) + (tap?.takeLost() ?? 0)
        if lost > 0 { emit(.warning("This Mac is too busy to save all the sound. \(lost) short pieces are missing.", urgent: true)) }
    }
    private func tick() {
        guard !asleep, !stopped else { return }
        do { try refreshMic(); problem("mic", nil) }
        catch { problemMic(error) }
        do { try refreshTap(); problem("tap", nil) } catch { problem("tap", "\(error) Trying again.") }
        // A side without a device gets silence, two seconds late to let blocks on their way arrive first.
        for track in [me, others].compactMap({ $0 }) {
            let t = captureTime() - 2
            track.writer.async { track.pad(to: Int((t - track.origin) * 16000)) }
        }
        countLost()
        let quiet = captureTime() - 10
        problem("mute", !me.muted && mic != nil && micSince < quiet && me.lastSound < quiet ? "No sound at all from the microphone. Check that it is not muted." : nil)
        guard let others else { return }
        // Quiet is normal in a call. Only macOS can say that the permission is missing. If it will not, silence while an app plays is a hint.
        let allowed = systemAudioAllowed()
        let hint = allowed == nil && !others.everSound && playing && others.lastSound < quiet
        problem("permission", allowed == false || hint
            ? "Only silence arrives from the call. If you can hear it, allow Earshot in System Settings, Privacy & Security, Screen & System Audio Recording." : nil)
    }
    private var playing = false
    private var micSince = 0.0
    private func refreshMic() throws {
        guard !me.muted else { return }
        let device = property(systemObject, kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(0))
        let rate = property(device, kAudioDevicePropertyNominalSampleRate, 0.0)
        if let mic, device == input, rate == inputRate, captureTime() - mic.heard < 3 { return }
        let before = input
        mic?.stop(); mic = nil
        guard device != 0, rate > 0 else { throw CoreError.micMissing }
        guard !me.muted else { return }
        mic = try Reader(device, rate: rate, queue: me.writer) { [me] in me.append($0, rate: $1, at: $2) }
        input = device; inputRate = rate
        if before == 0 { micSince = captureTime() }
        if !me.muted, before != 0, before != device {
            let name = property(device, kAudioObjectPropertyName, Optional<Unmanaged<CFString>>.none)?.takeRetainedValue() as String?
            emit(.warning("Now using the microphone “\(name ?? "default")”."))
        }
    }
    private func refreshTap() throws {
        guard let others else { return }
        let list = ProcessList(), global = selected.isEmpty
        let ids = (global ? [audioObject(pid: getpid())].filter { $0 != 0 } : list.entries.filter { $0.owner.map(selected.contains) ?? false }.map(\.id)).sorted()
        let visible = Dictionary(uniqueKeysWithValues: list.apps.filter { selected.contains($0.bundleID) }.map { ($0.bundleID, $0.name) })
        for (id, name) in present where visible[id] == nil { emit(.warning("\(name) quit. Recording goes on.", urgent: true)) }
        present = visible
        playing = list.entries.contains { $0.playing && ids.contains($0.id) != global }
        let device = property(systemObject, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
        let rate = property(device, kAudioDevicePropertyNominalSampleRate, 0.0)
        if let tap, device == output, rate == outputRate, captureTime() - tap.heard < 3 {
            guard ids != tapped else { return }
            // If macOS refuses to change the running tap, a new one is made below.
            if (try? tap.update(ids: ids)) != nil { tapped = ids; return }
        }
        tap?.stop(); tap = nil
        tap = try Tap(ids: ids, global: global, queue: others.writer) { others.append($0, rate: $1, at: $2) }
        output = device; outputRate = rate; tapped = ids
    }
    private func disconnect() { mic?.stop(); mic = nil; tap?.stop(); tap = nil }
    func stop() {
        queue.sync {
            stopped = true
            timer?.cancel(); timer = nil
            for t in tokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
            tokens.removeAll(); watches.removeAll(); countLost(); disconnect()
        }
    }
}
