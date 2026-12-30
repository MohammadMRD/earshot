import AVFoundation
import Foundation

private final class Meters: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = Set<Speaker>(), faulty = Set<Speaker>(), started = false, lag = [Speaker: Double](), lastLag = 0.0
    let expected: Int, emit: Emit
    init(_ count: Int, _ emit: @escaping Emit) { expected = count; self.emit = emit }
    func buffer(_ side: Speaker, _ level: Float) {
        let start = lock.withLock { ready.insert(side).inserted && ready.count == expected && !started }
        if start { begin() }
        emit(.level(side, level))
    }
    private func begin() { if lock.withLock({ defer { started = true }; return !started }) { emit(.started) } }
    /// Waits for sound from every side, and after `seconds` begins with those that work. False: nothing came at all.
    func wait(_ sides: [Speaker], _ seconds: Double) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while true {
            let here = lock.withLock { ready }
            if here.count == expected || Task.isCancelled { return true }
            if Date() > end {
                guard !here.isEmpty else { return false }
                begin()
                for side in sides where !here.contains(side) {
                    emit(.warning(side == .me ? "Nothing arrives from the microphone. Only the call is being recorded." : "Nothing arrives from the call. Only your microphone is being recorded.", urgent: true))
                }
                return true
            }
            usleep(10000)
        }
    }
    func fault(_ side: Speaker, _ error: Error?) {
        let change: Bool = lock.withLock {
            let before = faulty.isEmpty
            if error == nil { faulty.remove(side) } else { faulty.insert(side) }
            return before != faulty.isEmpty
        }
        guard change else { return }
        guard let error else { return emit(.warning("Recording again.")) }
        emit(.warning(error as? CoreError == .diskFull ? "The disk is full. Nothing more is recorded until there is space." : "The recording cannot be saved. \(error)", urgent: true))
    }
    func backlog(_ side: Speaker, _ seconds: Double) {
        let update: Double? = lock.withLock {
            lag[side] = seconds
            let maxLag = lag.values.max() ?? 0, value = maxLag > 1 ? maxLag : 0
            guard abs(value - lastLag) >= 1 || (value == 0 && lastLag != 0) else { return nil }
            lastLag = value
            return value
        }
        if let update { emit(.behind(update)) }
    }
}

/// Keep the engine and hardware callbacks separate from the final stop result.
/// A stuck reader may outlive the recording, including the view that started it.
private final class RecordingEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var target: Emit?
    init(_ emit: @escaping Emit) { target = emit }
    func send(_ event: CoreEvent) { lock.withLock { target }?(event) }
    func end() { lock.withLock { target = nil } }
}

private final class Readers: @unchecked Sendable {
    let group = DispatchGroup()
    private let lock = NSLock()
    private var reached = [Speaker: Int]()
    func update(_ side: Speaker, _ frame: Int) { lock.withLock { reached[side] = frame } }
    var minimum: Int { lock.withLock { reached.values.min() ?? 0 } }
}

/// Capture writes to disk; recognition reads behind it at its own pace, and goes back in the file after an error.
final class DiskRecording: Recording, @unchecked Sendable {
    var id: UUID { journal.id }
    let journal: Journal
    private let origin: Double, clock: @Sendable () -> Double, lock = NSLock(), meters: Meters, emit: Emit, patience: Double
    private let events: RecordingEvents, progress = Readers(), drainTime: Double
    private let devices = DispatchQueue(label: "Earshot.microphone", qos: .userInitiated)
    private var muted: Bool, revision = 0
    typealias Permission = @Sendable (@escaping @Sendable (Bool) -> Void) -> Void
    private let permission: Permission
    private var requested = [Speaker: String]()
    private var stopping: Task<RecordingFiles, Error>?, readers = [Task<Void, Never>](), source: (any SoundSource)?
    /// `patience`: how long stop() lets recognition catch up.
    init(pool: ModelPool, sides: [Speaker], lang: String, muted: Bool = false, segment: Int = 15 * 60 * 16000, patience: Double = 30, drainTime: Double = 5, wait: Double = 4,
         permission: @escaping Permission = { AVCaptureDevice.requestAccess(for: .audio, completionHandler: $0) },
         read: @escaping @Sendable (Track, Int, Int) throws -> [Float] = { try $0.read(from: $1, count: $2) },
         clock: @escaping @Sendable () -> Double = { captureTime() }, emit: @escaping Emit, sound: ((Journal, @escaping Emit) -> any SoundSource)? = nil) throws {
        try LanguageChoice.check(pool.store, lang)
        self.clock = clock; self.emit = emit; self.patience = patience; origin = clock()
        self.drainTime = drainTime
        events = RecordingEvents(emit)
        let emit: Emit = { [events] in events.send($0) }
        journal = try Journal(pool.store, call: sides.count == 2, origin: origin)
        self.permission = permission
        self.muted = muted && sides.contains(.others)
        let required = self.muted ? [Speaker.others] : sides
        if self.muted { journal.tracks[.me]!.silence(at: origin) }
        meters = Meters(required.count, emit)
        for track in journal.tracks.values { track.onLevel = { [meters] in meters.buffer($0, $1) }; track.onFault = { [meters] in meters.fault($0, $1) } }
        if let source = sound?(journal, emit) {
            do {
                try source.start()
                guard meters.wait(required, wait) else {
                    let name = self.muted ? "the call" : sides.count == 2 ? "the microphone or the call" : "the microphone"
                    throw CoreError.engine("No sound arrives from \(name).")
                }
                try Task.checkCancellation()  // nobody wants it any more: close the devices and leave nothing
            } catch {
                source.stop()
                for track in journal.tracks.values { track.close(at: 0) }
                try? fm.removeItem(at: journal.dir)
                throw error
            }
            self.source = source
        }
        // Capture runs already: models load while the first words go to disk.
        for side in sides {
            progress.update(side, 0)
            progress.group.enter()
            readers.append(Task.detached(priority: .userInitiated) { [weak self, track = journal.tracks[side]!, meters, progress] in
                var decoder: LiveDecoder?, frame = 0, failedAt = -1, tries = 0, lastPause = 0
                defer { progress.group.leave() }
                while true {
                    let state = track.state
                    if Task.isCancelled { try? decoder?.close(); return }
                    do {
                        if decoder == nil { decoder = try LiveDecoder(pool, lang, side, segment: segment, emit) }
                        if let language = self?.take(side), decoder!.write(language) {
                            frame = decoder!.offset; lastPause = frame; failedAt = -1; tries = 0
                            progress.update(side, frame)
                        }
                        let pause = track.nextPause(after: lastPause)
                        if let pause, pause == frame {
                            try decoder!.pause()
                            lastPause = pause
                        } else if frame < state.count {
                            let n = min(4096, (pause ?? state.count) - frame, state.count - frame), before = decoder!.offset
                            try decoder!.push(read(track, frame, n))
                            frame += n
                            progress.update(side, frame)
                            if decoder!.offset != before { tries = 0 }
                            meters.backlog(side, Double(state.count - frame) / 16000)
                        } else if state.ended {
                            try decoder!.finish(); meters.backlog(side, 0); return
                        } else {
                            decoder!.report()
                            try? await Task.sleep(nanoseconds: 32_000_000)
                        }
                    } catch is CancellationError {
                    } catch {
                        // An error at the same place again would only repeat.
                        let again = frame > failedAt && tries < 3
                        failedAt = frame; tries += 1
                        guard again, decoder == nil || (try? decoder!.restart()) != nil else {
                            meters.backlog(side, 0)
                            emit(.warning("Transcription stopped. The recording goes on and its audio is safe.", urgent: true)); return
                        }
                        frame = decoder?.offset ?? 0
                        progress.update(side, frame)
                        emit(.warning("Transcribing again from the saved audio."))
                    }
                }
            })
        }
    }
    // Never wait for the device or a permission dialog on the caller's thread.
    // Every close drains in order. Only the latest request may reopen the input.
    func mute(_ on: Bool) {
        lock.withLock {
            guard stopping == nil, journal.tracks[.others] != nil, muted != on else { return }
            muted = on; revision += 1
            let me = journal.tracks[.me]!, time = clock(), request = revision
            if on {
                me.silence(at: time)
                devices.async { [self] in
                    source?.mute(true)
                    me.drained(at: time)
                }
            } else {
                devices.async { [self] in
                    guard lock.withLock({ stopping == nil && revision == request }) else { return }
                    permission { [weak self] allowed in
                        self?.devices.async { [weak self] in self?.open(request, allowed) }
                    }
                }
            }
        }
    }
    private func open(_ request: Int, _ allowed: Bool) {
        let current = lock.withLock {
            guard stopping == nil, revision == request else { return false }
            if allowed { journal.tracks[.me]!.resume(at: clock()) } else { muted = true }
            return true
        }
        guard current else { return }
        if allowed { source?.mute(false) }
        else { events.send(.warning("Microphone access denied. Allow Earshot in System Settings, Privacy & Security, Microphone. Your side stays silent.", urgent: true)) }
    }
    private func take(_ side: Speaker) -> String? { lock.withLock { requested.removeValue(forKey: side) } }
    func write(_ side: Speaker, in lang: String) {
        lock.withLock { if stopping == nil { requested[side] = lang } }
    }
    func stop() async throws -> RecordingFiles {
        try await lock.withLock {
            if let stopping { return stopping }
            let time = clock(), deadline = DispatchTime.now() + drainTime
            for track in journal.tracks.values { track.stop(at: time) }
            let task = Task.detached(priority: .userInitiated) { [self] in
                try await withCheckedThrowingContinuation { continuation in
                    // Blocking waits here must not take a cooperative executor thread from a reader.
                    DispatchQueue.global(qos: .userInitiated).async { [self] in
                        continuation.resume(with: Result { try finish(at: time, by: deadline) })
                    }
                }
            }
            stopping = task
            return task
        }.value
    }
    private func finish(at time: Double, by deadline: DispatchTime) throws -> RecordingFiles {
        let closing = DispatchGroup(), tracks = Array(journal.tracks.values)
        devices.async(group: closing) { [source] in source?.stop() }
        // Reserve the last fifth for the files, even if a driver never returns.
        let drain = deadline - drainTime / 5
        _ = closing.wait(timeout: drain)
        let writes = DispatchGroup()
        for track in tracks { track.writer.async(group: writes) {} }
        _ = writes.wait(timeout: drain)
        let end = max(Int(((time - origin) * 16000).rounded()), tracks.map { $0.state.count }.max() ?? 0)
        let saved = DispatchGroup()
        for track in tracks {
            DispatchQueue.global(qos: .userInitiated).async(group: saved) { track.close(at: end) }
        }
        guard saved.wait(timeout: deadline) == .success, end > 0,
              tracks.allSatisfy({ $0.state.count == end && $0.state.error == nil }) else {
            events.end()
            for reader in readers { reader.cancel() }
            saved.notify(queue: .global()) { [journal] in journal.release() }
            throw tracks.compactMap { $0.state.error }.first ?? CoreError.engine("Could not finish saving the recording. Check unfinished recordings.")
        }
        let files = RecordingFiles(me: journal.tracks[.me]!.url, others: journal.tracks[.others]?.url, duration: Double(end) / 16000)
        let limit = DispatchTime.now() + patience
        let late = progress.group.wait(timeout: limit) == .timedOut
        if late {
            for reader in readers { reader.cancel() }
            _ = progress.group.wait(timeout: limit + 0.5)
        }
        events.end()
        let reached = progress.minimum
        if late || reached < end {
            // A reader stuck in finish() may already have read the last frame.
            emit(.behind(max(0.001, Double(end - reached) / 16000)))
            emit(.warning("The text is incomplete. The audio is saved and can be transcribed again.", urgent: true))
        }
        let cleanup = DispatchGroup()
        DispatchQueue.global().async(group: cleanup) { [journal] in
            try? fm.removeItem(at: journal.marker)
            journal.release()
        }
        _ = cleanup.wait(timeout: .now() + 0.5)
        return files
    }
    deinit {
        guard stopping == nil else { return }
        events.end()
        devices.async { [source, journal] in
            source?.stop()
            for track in journal.tracks.values where !track.state.ended { track.close(at: track.state.count) }
        }
    }
}

public final class LiveCore: SpeechCore, @unchecked Sendable {
    let store: Store, pool: ModelPool
    public convenience init() {
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Earshot")
        self.init(root: support, resources: Bundle.main.resourceURL ?? Bundle.main.bundleURL)
    }
    init(root: URL, resources: URL) {
        store = Store(root: root, resources: resources); pool = ModelPool(store)
    }
    public func packs() async -> [Pack] {
        let files = Set(store.installed.map(\.file))
        return store.catalog.models.map { Pack(file: $0.file, name: $0.name, langs: $0.langs, bytes: $0.bytes, installed: files.contains($0.file)) }
    }
    public func suggestedPack() -> String { store.preferred(store.catalog.models)?.pack.file ?? "en-ru-uk.tzf" }
    public func install(_ file: String, progress: @escaping @Sendable (Int, Int) -> Void) async throws {
        try await store.install(file, progress: progress)
    }
    public func remove(_ file: String) async throws {
        let url = store.path(try store.entry(file).file)
        pool.forget(file)
        do { try fm.removeItem(at: url) } catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }
    public func audioApps() async -> [AudioApp] { ProcessList().apps }
    public func record(_ source: Source, lang: String, onEvent: @escaping @Sendable (CoreEvent) -> Void) async throws -> any Recording {
        guard !store.installed.isEmpty else { throw CoreError.noPack }
        let muted: Bool
        if case .call(_, let silent) = source { muted = silent } else { muted = false }
        if !muted {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw CoreError.micDenied }
        }
        try Task.checkCancellation()
        do {
            let task = Task.detached(priority: .userInitiated) { [pool] in
                var selected = [String](), sides = [Speaker.me]
                if case .call(let apps, _) = source { selected = apps; sides = Speaker.allCases }
                return try DiskRecording(pool: pool, sides: sides, lang: lang, muted: muted, emit: onEvent) { Hardware($0, selected: selected, emit: $1) }
            }
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch { throw mapError(error) }
    }
    public func transcribe(_ url: URL, lang: String, onEvent: @escaping @Sendable (CoreEvent) -> Void) async throws -> String {
        let task = Task.detached(priority: .userInitiated) { [pool] in
            try await transcribeFile(url, pool: pool, lang: lang, emit: onEvent)
        }
        do { return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() } }
        catch { throw mapError(error) }
    }
    public func unfinished() async -> [RecordingFiles] { Journal.unfinished(store) }
}
