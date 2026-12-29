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
                    emit(.warning(side == .me ? "Nothing arrives from the microphone. Only the call is being recorded." : "Nothing arrives from the call. Only your microphone is being recorded."))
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
        emit(.warning(error as? CoreError == .diskFull ? "The disk is full. Nothing more is recorded until there is space." : "The recording cannot be saved. \(error)"))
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

/// Capture writes to disk; recognition reads behind it at its own pace, and goes back in the file after an error.
final class DiskRecording: Recording, @unchecked Sendable {
    var id: UUID { journal.id }
    let journal: Journal
    private let origin: Double, clock: @Sendable () -> Double, lock = NSLock(), meters: Meters, emit: Emit, patience: Double
    /// Each returns how far it got.
    private var stopping: Task<RecordingFiles, Error>?, readers = [Task<Int, Never>](), source: (any SoundSource)?
    /// `patience`: how long stop() lets recognition catch up.
    init(pool: ModelPool, sides: [Speaker], lang: String, segment: Int = 15 * 60 * 16000, patience: Double = 30, wait: Double = 4,
         read: @escaping @Sendable (Track, Int, Int) throws -> [Float] = { try $0.read(from: $1, count: $2) },
         clock: @escaping @Sendable () -> Double = { captureTime() }, emit: @escaping Emit, sound: ((Journal) -> any SoundSource)? = nil) throws {
        try LanguageChoice.check(pool.store, lang)
        self.clock = clock; self.emit = emit; self.patience = patience; origin = clock()
        journal = try Journal(pool.store, call: sides.count == 2, origin: origin)
        meters = Meters(sides.count, emit)
        for track in journal.tracks.values { track.onLevel = { [meters] in meters.buffer($0, $1) }; track.onFault = { [meters] in meters.fault($0, $1) } }
        if let source = sound?(journal) {
            do {
                try source.start()
                guard meters.wait(sides, wait) else { throw CoreError.engine("No sound arrives from the microphone\(sides.count == 2 ? " or the call" : "").") }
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
            readers.append(Task.detached(priority: .userInitiated) { [track = journal.tracks[side]!, meters] in
                var decoder: LiveDecoder?, frame = 0, failedAt = -1, tries = 0
                while true {
                    let state = track.state
                    if Task.isCancelled { try? decoder?.close(); return frame }
                    do {
                        if decoder == nil { decoder = try LiveDecoder(pool, lang, side, segment: segment, emit) }
                        if frame < state.count {
                            let n = min(4096, state.count - frame), before = decoder!.offset
                            try decoder!.push(read(track, frame, n))
                            frame += n
                            if decoder!.offset != before { tries = 0 }
                            meters.backlog(side, Double(state.count - frame) / 16000)
                        } else if state.ended {
                            try decoder!.finish(); meters.backlog(side, 0); return frame
                        } else { try? await Task.sleep(nanoseconds: 32_000_000) }
                    } catch is CancellationError {
                    } catch {
                        // An error at the same place again would only repeat.
                        let again = frame > failedAt && tries < 3
                        failedAt = frame; tries += 1
                        guard again, decoder == nil || (try? decoder!.restart()) != nil else {
                            meters.backlog(side, 0)
                            emit(.warning("Transcription stopped. The recording goes on and its audio is safe.")); return frame
                        }
                        frame = decoder?.offset ?? 0
                        emit(.warning("Transcribing again from the saved audio."))
                    }
                }
            })
        }
    }
    func stop() async throws -> RecordingFiles {
        try await lock.withLock {
            if let stopping { return stopping }
            let task = Task.detached(priority: .userInitiated) { [self] in
                source?.stop()
                let tracks = journal.tracks.values
                for track in tracks { track.writer.sync {} }
                let end = max(Int(((clock() - origin) * 16000).rounded()), tracks.map { $0.state.count }.max() ?? 0)
                for track in tracks { track.close(at: end) }
                let limit = Task { [readers, patience] in
                    try await Task.sleep(nanoseconds: UInt64(patience * 1e9))
                    for reader in readers { reader.cancel() }
                }
                var reached = end
                for reader in readers { reached = min(reached, await reader.value) }
                limit.cancel()
                guard let files = Journal.files(journal.dir) else { throw tracks.compactMap { $0.state.error }.first ?? CoreError.decode }
                if reached < end {
                    // Stays above 0 after stop(): the sign that the files have more to say than the text.
                    emit(.behind(Double(end - reached) / 16000))
                    emit(.warning("The text is incomplete. The audio is saved and can be transcribed again."))
                }
                try? fm.removeItem(at: journal.marker)
                return files
            }
            stopping = task
            return task
        }.value
    }
    deinit {
        source?.stop()
        for track in journal.tracks.values where !track.state.ended { track.close(at: track.state.count) }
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
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw CoreError.micDenied }
        try Task.checkCancellation()
        do {
            let task = Task.detached(priority: .userInitiated) { [pool] in
                var selected = [String](), sides = [Speaker.me]
                if case .call(let apps) = source { selected = apps; sides = Speaker.allCases }
                return try DiskRecording(pool: pool, sides: sides, lang: lang, emit: onEvent) { Hardware($0, selected: selected, emit: onEvent) }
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
