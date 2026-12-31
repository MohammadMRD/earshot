import Foundation
import EarshotCore

/// Nothing may be lost or left on between Record and the saved transcript.
extension Director {
  func checkStops(_ expect: (Bool, String) -> Void) async {
    func wait(_ s: Double = 0.1) async { try? await Task.sleep(for: .seconds(s)) }
    func until(_ s: Double, _ done: () -> Bool) async { let end = Date(timeIntervalSinceNow: s); while !done(), Date() < end { await wait(0.02) } }
    let core = app.core as! FakeCore, files = FileManager.default, word = Word(text: "Hi", start: 0, end: 1)
    func folder(_ r: FakeCore.Fake) -> URL { app.root.appending(path: "Recordings/\(r.id.uuidString)") }
    func marked(_ r: FakeCore.Fake) -> Bool { files.fileExists(atPath: folder(r).appending(path: "open").path) }
    app.prefs.set(true, forKey: "primedMic"); app.prefs.set(true, forKey: "primedCall")
    app.callApp = "com.microsoft.teams2"; app.startMuted = false; app.show(nil)

    // sound arrives, but the start does not return
    FakeCore.hang = true
    let start = Task { await app.record() }
    await until(3) { app.mode == .live }
    let r = core.latest!
    r.send(.commit(.others, [word])); await wait()
    app.toggleMic(); expect(app.muted && r.muted, "Mute reaches a recording whose start has not returned")
    app.toggleMic(); expect(!app.muted && !r.muted, "and so does Unmute")
    var from = Date(); await app.stop()
    expect(Date().timeIntervalSince(from) < 3 && app.mode == .idle && FakeCore.running == 0 && app.page.session?.files != nil, "Stop does not wait for that start")
    FakeCore.hang = false; await start.value; await wait(0.7)
    expect(files.fileExists(atPath: folder(r).path) && Store.read(app.root).contains { $0.recording == r.id && $0.files != nil }, "its late answer takes nothing away")
    expect(!marked(r), "a saved recording is not unfinished any more")
    // nothing arrives and the start does not return
    FakeCore.hang = true; FakeCore.mute = true
    let silent = Task { await app.record() }
    await wait(0.6); from = Date(); await app.stop()
    expect(Date().timeIntervalSince(from) < 2 && app.mode == .idle && FakeCore.running == 0, "Cancel ends a start that hangs")
    let gone = core.latest!; gone.send(.leftOpen(.me)); await wait()
    expect(app.notice?.text.contains("microphone did not close") == true && app.notice?.priority == .urgent, "a microphone that stays on is said, even after Cancel")
    app.closeNotice(); FakeCore.hang = false; await silent.value; await wait(0.7)
    expect(!files.fileExists(atPath: folder(gone).path), "and nothing of it is kept"); FakeCore.mute = false
    // the start fails after the first sound
    FakeCore.hang = true; FakeCore.late = .systemAudioDenied
    let failing = Task { await app.record() }
    await until(3) { app.mode == .live }; FakeCore.hang = false; await failing.value
    expect(app.mode == .idle && app.notice?.priority == .failure, "a start that fails late does not go on showing a recording")
    FakeCore.late = nil; app.closeNotice(); FakeCore.running = 0; core.latest?.task?.cancel()

    // the disk is full when the transcript is saved
    let transcripts = app.root.appending(path: "Transcripts").path
    func lock(_ on: Bool) { try? files.setAttributes([.posixPermissions: on ? 0o500 : 0o700], ofItemAtPath: transcripts) }
    await app.record(); await wait(2.5); let full = core.latest!, id = app.page.session!.id
    lock(true)
    var asked = [String]()
    let stays = await app.mayQuit { asked.append($0); return .stay }
    expect(!stays && asked.count == 1 && app.mode == .idle && app.unsaved == [id], "quitting asks when the transcript cannot be saved, and can be called off")
    expect(marked(full) && app.page.session?.isEmpty == false && !app.done, "its sound stays marked as unfinished, its text on screen")
    let leaves = await app.mayQuit { _ in .leave }; expect(leaves && marked(full), "Quit Anyway leaves the sound for the next start")
    var tries = 0
    let saved = await app.mayQuit { _ in tries += 1; if tries == 2 { lock(false) }; return .again }
    expect(saved && tries == 2 && app.unsaved.isEmpty && !marked(full) && Store.read(app.root).contains { $0.id == id }, "Try Again goes on until it is saved")
    let calm = await app.mayQuit { _ in asked.append("again"); return .stay }; expect(calm && asked.count == 1, "nobody is asked when all is saved")
    app.dismissNotice()
    let damaged = URL(fileURLWithPath: transcripts).appending(path: "\(UUID().uuidString).json"); try? Data("{".utf8).write(to: damaged)
    var unread = [URL](); let rest = (try? Store(root: app.root))?.load { unread.append($0) } ?? []
    expect(unread.map(\.lastPathComponent) == [damaged.lastPathComponent] && rest.contains { $0.id == id }, "a transcript that cannot be read is noticed, and the others are there")
    try? files.removeItem(at: damaged)
    for s in app.sessions { app.delete(s) }; app.dismissToast(); app.show(nil); app.callApp = nil
    for k in ["primedMic", "primedCall"] { app.prefs.removeObject(forKey: k) }
    try? files.removeItem(at: app.root.appending(path: "Recordings"))
  }
}
