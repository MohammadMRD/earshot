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

    // a cancelled start is still closing its devices while the next recording runs
    FakeCore.hang = false; FakeCore.mute = true; FakeCore.closing = 1.5; FakeCore.plan = [(0.02, nil), (0.02, nil)]
    app.press(); await wait(0.15); let first = core.latest!
    app.press(); await wait(0.02); expect(app.mode == .idle, "Cancel frees the app at once")
    FakeCore.mute = false; app.press(); await until(1) { app.mode == .live }; let second = core.latest!, secondID = app.page.session!.id
    first.send(.commit(.others, [word])); first.send(.warning("Microphone access denied.", urgent: true)); second.send(.commit(.others, [word])); await wait(0.05)
    app.toggleMic(); expect(app.mode == .live && second !== first && second.muted && !first.muted && app.notice == nil, "words, warnings and Mute stay with their own recording")
    app.press(); await until(1) { app.mode == .stopping && FakeCore.running == 0 }  // "Finishing" shows a moment before the recording is told
    expect(app.mode == .stopping && FakeCore.running == 0, "Stop reaches the second recording while the first is still closing")
    await app.wrapUp()
    expect(app.mode == .idle && !files.fileExists(atPath: folder(first).path) && Store.read(app.root).contains { $0.id == secondID && $0.files != nil }, "the first leaves nothing, the second is saved")
    // the same when a stop took longer than its limit
    FakeCore.plan = [(0.02, nil), (0.02, nil)]; app.stopLimit = 0.05
    app.press(); await until(1) { app.mode == .live }; let slow = core.latest!; app.press(); await until(1) { app.mode == .idle }
    app.press(); await until(1) { app.mode == .live && core.latest !== slow }; let later = app.page.session!.id
    slow.send(.commit(.others, [word])); await wait(1.7)
    expect(app.mode == .live && app.page.session?.id == later && FakeCore.running == 1, "a stop past its limit does not touch the next recording")
    app.stopLimit = 45; await app.stop(); expect(app.mode == .idle && FakeCore.running == 0, "which stops as usual"); app.closeNotice()
    // press, mute and wait in every order, as fast as fingers and slower
    FakeCore.closing = 0.12
    var wrong = [String]()
    for n in 0..<243 {
      var rest = n, name = "press"
      FakeCore.plan = Array(repeating: (0.02, nil), count: 8)
      app.press()
      for _ in 0..<5 {
        switch rest % 3 { case 0: app.press(); name += " press"; await Task.yield(); case 1: app.toggleMic(); name += " mute"; default: name += " wait"; await wait(0.04) }
        rest /= 3
      }
      func settled() -> Bool { app.mode == .idle ? FakeCore.running == 0 : app.mode == .live && FakeCore.running == 1 && core.latest?.muted == app.muted }
      await wait(0.05)  // the last press has arrived
      await until(1) { settled() }
      var ok = settled()
      if app.mode != .idle { app.press(); await until(1) { app.mode == .idle && FakeCore.running == 0 }; ok = ok && app.mode == .idle && FakeCore.running == 0 }
      if !ok { wrong.append(name); await app.stop(); FakeCore.running = 0 }
      app.startMuted = false
    }
    await app.wrapUp()
    expect(wrong.isEmpty, "243 orders of press, mute and wait: what is shown is what runs, and Stop always ends it \(wrong.prefix(4))")
    let folders = Set((try? files.contentsOfDirectory(atPath: app.root.appending(path: "Recordings").path)) ?? []), named = Set(app.sessions.compactMap { $0.recording?.uuidString })
    expect(folders == named, "only saved recordings have left sound: \(folders.count) and \(named.count)")
    FakeCore.plan = []; FakeCore.closing = 0.5; app.dismissNotice()
    for s in app.sessions { app.delete(s) }; app.dismissToast()

    // the disk is full when the transcript is saved
    let transcripts = app.root.appending(path: "Transcripts").path
    func lock(_ on: Bool) { try? files.setAttributes([.posixPermissions: on ? 0o500 : 0o700], ofItemAtPath: transcripts) }
    await app.record(); await wait(1); await app.stop(); let old = app.page.session!
    app.delete(old)
    await app.record(); await wait(2.5); let full = core.latest!, id = app.page.session!.id
    lock(true)
    var asked = [String]()
    let stays = await app.mayQuit { asked.append($0); return .stay }
    expect(!stays && asked.count == 1 && app.mode == .idle && app.unsaved == [id], "quitting asks when the transcript cannot be saved, and can be called off")
    expect(marked(full) && app.page.session?.isEmpty == false && !app.done, "its sound stays marked as unfinished, its text on screen")
    expect(files.fileExists(atPath: old.files!.me.path), "a deletion that can be undone has not touched the sound when the user stays")
    app.toast?.undo?(); expect(app.sessions.contains { $0.id == old.id && files.fileExists(atPath: $0.files!.me.path) }, "and Undo brings back both")
    app.delete(old)
    let leaves = await app.mayQuit { _ in lock(false); return .leave }; lock(true)
    expect(!files.fileExists(atPath: old.files!.me.path) && !Store.read(app.root).contains { $0.id == old.id } && app.toast == nil, "it happens when the user leaves")
    expect(leaves && marked(full), "Quit Anyway leaves the sound for the next start")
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
