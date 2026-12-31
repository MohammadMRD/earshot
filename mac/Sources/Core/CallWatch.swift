import CoreAudio
import Foundation

/// Which apps are in a call, judged by who uses the microphone and plays sound. Time is passed in.
struct CallRule {
    enum Change: Equatable { case began(String), ended(String) }
    /// Both for this long is a call. Shorter: a voice search, a sound beside a voice message, an app trying its devices.
    static let settle = 5.0
    /// Neither for this long ends it. Shorter: the headphones changed, or the app opens its devices again.
    static let gap = 10.0
    /// Only the microphone closed: muted, perhaps. After this long it was the end, and the app plays something else.
    static let muted = 300.0
    private struct Call { var both: Double?, closed: Double?, quiet: Double?, on = false }
    private var calls = [String: Call]()
    /// When to ask again even if nothing changes.
    var due: Double? {
        calls.values.compactMap { c in
            c.on ? [c.quiet.map { $0 + Self.gap }, c.closed.map { $0 + Self.muted }].compactMap { $0 }.min() : c.both.map { $0 + Self.settle }
        }.min()
    }
    mutating func update(mic: Set<String>, sound: Set<String>, at t: Double) -> [Change] {
        var changes = [Change]()
        for app in mic.union(sound).union(calls.keys).sorted() {
            let speaks = mic.contains(app), plays = sound.contains(app)
            var c = calls[app] ?? Call()
            c.both = speaks && plays ? c.both ?? t : nil
            c.closed = speaks ? nil : c.closed ?? t
            c.quiet = speaks || plays ? nil : c.quiet ?? t
            if !c.on, let both = c.both, t >= both + Self.settle { c.on = true; changes.append(.began(app)) }
            if c.on, c.quiet.map({ t >= $0 + Self.gap }) == true || c.closed.map({ t >= $0 + Self.muted }) == true { c.on = false; changes.append(.ended(app)) }
            calls[app] = c.on || c.both != nil ? c : nil
        }
        return changes
    }
}

/// Says when a call begins and ends in another app, until it is released. It only reads what Core Audio says about
/// other processes: it opens no device and needs no permission. A call that is already running is reported too.
public final class CallWatch: @unchecked Sendable {
    public enum Event: Hashable, Sendable { case began(AudioApp), ended(AudioApp) }
    typealias Use = (mic: Set<String>, sound: Set<String>)
    /// Only these. Any other app with a microphone and sound is as likely a recorder, a game or a voice assistant, and
    /// a wrong question is worse than none: the Record button is always there.
    static let apps: Set<String> = [
        "com.microsoft.teams2", "com.microsoft.teams", "us.zoom.xos", "com.tinyspeck.slackmacgap", faceTime, "net.whatsapp.WhatsApp",
        "ru.keepcoder.Telegram", "com.tdesktop.Telegram", "com.hnc.Discord", "Cisco-Systems.Spark", "com.webex.meetingmanager",
        "org.whispersystems.signal-desktop", "Mattermost.Desktop"]
    /// Here it may also be something else, such as a voice assistant on a page.
    public static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser",
        "company.thebrowser.dia", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "app.zen-browser.zen", "ai.perplexity.comet", "com.openai.atlas"]
    public static let faceTime = "com.apple.FaceTime"
    /// Reads the processes of the listed apps. FaceTime's sound, and that of iPhone calls, runs in a part of macOS that belongs to no app.
    static func use(_ list: ProcessList) -> Use {
        var use: Use = ([], [])
        for e in list.entries {
            let speaks = property(e.id, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0, plays = property(e.id, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0
            guard speaks || plays else { continue }
            var owner = e.owner
            if owner == nil, property(e.id, kAudioProcessPropertyBundleID, Optional<Unmanaged<CFString>>.none)?.takeRetainedValue() as String? == "com.apple.avconferenced" { owner = faceTime }
            guard let owner, apps.contains(owner) || browsers.contains(owner) else { continue }
            if speaks { use.mic.insert(owner) }
            if plays { use.sound.insert(owner) }
        }
        return use
    }

    /// Asked anew: an end is reported only after a while.
    public static func active(_ app: String) -> Bool { let now = use(ProcessList()); return now.mic.contains(app) || now.sound.contains(app) }

    /// Anything that changes about one process.
    private final class Listener {
        private let id: AudioObjectID, queue: DispatchQueue, block: AudioObjectPropertyListenerBlock
        private var any = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertySelectorWildcard, mScope: kAudioObjectPropertyScopeWildcard, mElement: kAudioObjectPropertyElementWildcard)
        init(_ id: AudioObjectID, on queue: DispatchQueue, _ change: @escaping () -> Void) {
            self.id = id; self.queue = queue; block = { _, _ in change() }
            AudioObjectAddPropertyListenerBlock(id, &any, queue, block)
        }
        deinit { AudioObjectRemovePropertyListenerBlock(id, &any, queue, block) }
    }
    let queue = DispatchQueue(label: "Earshot.calls", qos: .utility)
    private let timer: DispatchSourceTimer
    private let use: (ProcessList) -> Use, event: @MainActor @Sendable (Event) -> Void
    private var system = [Watch]()
    // On `queue`.
    private var listeners = [AudioObjectID: Listener](), rule = CallRule(), names = [faceTime: "FaceTime"], asked = false

    public convenience init(_ event: @escaping @MainActor @Sendable (Event) -> Void) { self.init(use: Self.use, event) }
    /// The tests say themselves who uses what.
    init(use: @escaping (ProcessList) -> Use, _ event: @escaping @MainActor @Sendable (Event) -> Void) {
        self.use = use; self.event = event
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.look() }
        timer.schedule(deadline: .now())
        timer.resume()
        system = [Watch(kAudioHardwarePropertyProcessObjectList, on: queue) { [weak self] in self?.soon() },
                  // Core Audio started again: the processes have new numbers, perhaps the same ones.
                  Watch(kAudioHardwarePropertyServiceRestarted, on: queue) { [weak self] in self?.listeners = [:]; self?.soon() }]
    }
    deinit { timer.cancel() }
    /// Changes come several at a time. The first one sets the time, or changes that keep coming would put the look off for ever.
    func soon() { if !asked { asked = true; timer.schedule(deadline: .now() + 0.1) } }
    private func look() {
        asked = false
        let list = ProcessList(), ids = Set(list.entries.map(\.id))
        listeners = listeners.filter { ids.contains($0.key) }
        for id in ids where listeners[id] == nil { listeners[id] = Listener(id, on: queue) { [weak self] in self?.soon() } }
        for app in list.apps { names[app.bundleID] = app.name }
        // Read only now: what changes from here on is heard.
        let now = captureTime(), (mic, sound) = use(list)
        for change in rule.update(mic: mic, sound: sound, at: now) {
            let e: Event = switch change {
            case .began(let id): .began(AudioApp(bundleID: id, name: names[id] ?? id, playing: true))
            case .ended(let id): .ended(AudioApp(bundleID: id, name: names[id] ?? id, playing: false))
            }
            DispatchQueue.main.async { [weak self] in if let self { MainActor.assumeIsolated { self.event(e) } } }
        }
        // macOS 26 does not say when the microphone opens in a process that plays already. So while one of these
        // apps uses sound, and only then, look again every three seconds.
        var next = rule.due ?? .infinity
        if !mic.isEmpty || !sound.isEmpty { next = min(next, now + 3) }
        timer.schedule(deadline: next < .infinity ? .now() + max(0.05, next - now) : .distantFuture, leeway: .milliseconds(200))
    }
}
