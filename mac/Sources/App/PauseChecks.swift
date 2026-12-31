import SwiftUI
import EarshotCore

/// A recording pauses and goes on: one transcript, nothing heard in between, nothing lost however it ends.
extension Director {
  func checkPause(_ expect: (Bool, String) -> Void) async {
    func wait(_ s: Double = 0.1) async { try? await Task.sleep(for: .seconds(s)) }
    func until(_ s: Double, _ done: () -> Bool) async { let end = Date(timeIntervalSinceNow: s); while !done(), Date() < end { await wait(0.02) } }
    let core = app.core as! FakeCore, bar = app.bar, files = FileManager.default, still = bar.still
    func saved() -> Session? { Store.read(app.root).first { $0.id == app.page.session?.id } }
    func count() -> Int { (app.page.session?.me.count ?? 0) + (app.page.session?.others.count ?? 0) }
    func live() async { await app.record(); await until(3) { app.mode == .live } }
    func paused() async { app.pause(); await until(3) { app.page.session?.files != nil } }
    func resumed() async { await until(3) { !app.pausing }; app.resume(); await until(3) { app.mode == .live } }
    app.prefs.set(true, forKey: "primedMic"); app.prefs.set(true, forKey: "primedCall")
    app.callApp = "com.microsoft.teams2"; app.startMuted = false; app.show(nil); bar.still = false

    FakeCore.mute = true
    await app.record(); app.pause(); await wait()
    expect(app.mode == .starting && core.latest?.paused == false, "Pause does nothing while a recording is starting")
    await app.stop(); FakeCore.mute = false

    await live(); await wait(2.2)
    var r = core.latest!
    let id = app.page.session!.id
    app.pause()
    expect(app.mode == .paused && bar.face == .paused && bar.dockFace == .paused && !bar.ticking && !bar.image.isTemplate, "Pause shows at once, in the menu bar and the Dock, and no clock runs")
    await until(3) { app.page.session?.pauses != nil }
    let at = app.pausedAt ?? -1, n = count(), kept = saved()
    expect(r.paused && app.page.session?.pauses == [at] && at > 1 && n > 0 && app.page.guess.partial.isEmpty, "the microphone and the call are closed, and the last words are written")
    expect(kept?.files?.duration == at && kept?.pauses == [at] && (kept?.me.count ?? 0) + (kept?.others.count ?? 0) == n && kept?.missing == nil && files.fileExists(atPath: kept?.files?.me.path ?? "-"), "pausing saves a whole transcript with its sound")
    await wait(0.7)
    expect(count() == n && app.pausedAt == at && r.elapsed == at, "nothing is heard in a pause and the time stands still")
    let again = AppModel(core: core, root: app.root, prefs: app.prefs, isFake: true)
    expect(again.sessions.first { $0.id == id }.map { $0.files != nil && $0.pauses == [at] && !$0.isEmpty && $0.missing == nil } == true, "after a crash in a pause the transcript is there like any other")
    FakeCore.leftover = kept?.files; await again.offerUnfinished()
    expect(again.notice == nil, "and its sound is not offered as unfinished")
    FakeCore.leftover = kept?.files.map { RecordingFiles(me: $0.me, others: $0.others, duration: $0.duration + 20) }; await again.offerUnfinished()
    expect(again.notice?.text.contains("closed before a recording") == true, "had it gone on after the pause and died before that was saved, the longer sound is offered, not hidden")
    FakeCore.leftover = nil
    app.transcribe(URL(fileURLWithPath: "/tmp/example.wav")); app.newRecording(); app.show(nil); if let s = app.sessions.first(where: { $0.id == id }) { app.delete(s) }
    expect(app.mode == .paused && app.page.session?.id == id && app.sessions.contains { $0.id == id } && app.inUse(app.installed[0]), "a paused recording is still a recording: no file, no New, no other transcript, no deletion")
    app.dismissNotice()
    let clock = app.now
    app.now = { clock() + 10_000 }; app.checkSilence(); app.now = clock
    expect(app.notice == nil, "no reminder about silence in a pause")
    app.toggleMic(); expect(app.canMute && app.muted && r.muted, "the microphone can be muted in a pause")

    app.press(); await until(3) { app.mode == .live }
    expect(app.mode == .live && !r.paused && bar.face == .live && bar.ticking && app.pausedAt == nil, "the big key resumes")
    expect(app.startedAt.map { abs(Date().timeIntervalSince($0) - r.elapsed) < 0.2 } == true && saved()?.files == nil && saved()?.pauses == [at], "the clock goes on from where it stood, and the sound counts as unfinished again")
    expect(app.muted && r.muted, "mute keeps its state across a pause"); app.toggleMic()
    await wait(2.6)
    var s = app.page.session!
    let new = (s.me + s.others).filter { !kept!.me.contains($0) && !kept!.others.contains($0) }
    expect(!new.isEmpty && new.allSatisfy { $0.start >= at } && s.id == id && s.parts.count == 2 && s.parts[1].pause == at && s.parts.allSatisfy { !$0.turns.isEmpty }, "new words follow the pause in the same transcript")

    app.pause(); await until(3) { app.page.session?.pauses?.count == 2 }
    let m = count()
    FakeCore.resumeFails = .micMissing; app.press(); await wait(0.3)
    expect(app.mode == .paused && r.paused && app.notice?.priority == .failure && app.notice?.text == "Still paused. No microphone found. Connect one, then resume. To record only the call, mute your microphone, then resume." && count() == m && saved()?.files != nil, "a resume that fails stays paused, says why and loses nothing")
    FakeCore.resumeFails = .engine("Microsoft Teams is closed. Open it, then resume."); app.press(); await wait(0.3)
    expect(app.mode == .paused && app.notice?.text == "Still paused. Microsoft Teams is closed. Open it, then resume.", "it says the reason of the last try")
    FakeCore.resumeFails = .micDenied; app.resume(); await wait(0.3)
    expect(app.mode == .paused && app.notice?.actions.first?.0 == "Open System Settings", "and offers the settings when access is missing")
    FakeCore.resumeFails = nil; await resumed()
    expect(app.mode == .live && !r.paused && app.notice == nil && abs(Date().timeIntervalSince(app.startedAt ?? Date()) - r.elapsed) < 0.2, "then it can be resumed, and the clock is recorded time after two pauses")

    // Pause while Resume is still opening the devices calls that off
    await paused()
    FakeCore.opening = 0.6
    app.resume(); await wait(0.1)
    expect(app.mode == .paused && app.resuming && r.paused, "until the devices are open again, the window still says Paused")
    app.pause()
    expect(app.pausing && !app.resuming, "Pause pressed while Resume is still opening the devices is taken at once")
    await wait(1.2)
    expect(app.mode == .paused && !app.resuming && !app.pausing && r.paused && app.page.session?.files != nil, "and it stays paused when that opening returns")
    FakeCore.opening = 0
    // Resuming is shown from the press, never the paused face; an opening that fails goes back to Paused
    FakeCore.opening = 0.5; FakeCore.resumeFails = .micMissing
    app.resume(); await wait(0.1)
    expect(app.resuming && bar.face == .starting && bar.dockFace == .starting, "from the press on Resume the menu bar and the Dock say that it is starting, not paused")
    await wait(0.8)
    expect(app.mode == .paused && !app.resuming && bar.face != .starting && bar.face != .live && app.notice?.priority == .failure, "and Paused again, with the reason, when the opening fails")
    FakeCore.resumeFails = nil; app.closeNotice()
    // Quit asked while Resume is still opening: the opening is called off before the question says "paused"
    FakeCore.opening = 1
    app.resume(); await wait(0.1); app.askedToQuit()
    expect(app.pausing && !app.resuming, "asking to quit calls off a Resume that is still opening")
    await wait(1.4)
    expect(app.mode == .paused && r.paused && !app.pausing, "so Stay Paused is true")
    FakeCore.opening = 0
    // Resume asked for, and Pause before anything of it has run: the opening belongs to the cut before
    app.resume(); app.pause(); await until(2) { !app.pausing }; await wait(0.3)
    expect(app.mode == .paused && r.paused && !app.resuming, "Pause right behind Resume: the earlier Resume does not lift the later cut")
    // no Resume while a pause is being finished: every pause is whole
    await resumed(); await wait(0.4)
    let lines = app.page.session?.pauses?.count ?? 0
    FakeCore.pausing = 0.3
    app.pause(); app.resume(); app.press()
    expect(app.pausing && !app.resuming, "while a pause is being finished, Resume is off")
    await until(2) { !app.pausing }; await wait(0.3)
    expect(app.mode == .paused && r.paused && app.page.session?.pauses?.count == lines + 1 && app.page.session?.files != nil && saved()?.files != nil, "so every pause gets its last words, its line and its save")
    FakeCore.pausing = 0.08
    await resumed()
    // a step of one recording never holds up the next recording
    await paused()
    FakeCore.opening = 1.5
    app.resume(); await wait(0.1); await app.stop()
    await live()
    let fresh = core.latest!
    app.pause()
    expect(fresh !== r && fresh.paused && app.mode == .paused, "Finish during a slow Resume, a new recording, Pause: its capture is cut before Paused is shown")
    await until(1) { app.page.session?.files != nil }
    expect(app.page.session?.files != nil, "and its pause is complete without waiting for the earlier recording")
    FakeCore.opening = 0
    await resumed()
    r = fresh
    FakeCore.pausing = 0.02
    for _ in 0..<12 { app.pause(); app.press(); app.resume() }
    await until(3) { !app.pausing }; await wait(0.2)
    expect(app.mode == .paused && r.paused && !app.resuming && FakeCore.running == 1 && app.page.session?.files != nil, "twelve quick presses of Pause and Resume end in one whole pause")
    await resumed()
    // the small button, with the mouse: a press belongs to what the button was when it began
    if let w = window {
      let frame = w.frame
      w.setContentSize(NSSize(width: 960, height: 740)); await wait(0.6)
      func mouse(_ type: NSEvent.EventType, _ count: Int = 1) async {
        w.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 566, y: 123), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1)!, atStart: false)
        await wait(0.05)
      }
      await mouse(.leftMouseDown); await mouse(.leftMouseUp); await until(2) { app.mode == .paused }
      expect(app.mode == .paused, "a click on Pause pauses")
      await resumed()
      await mouse(.leftMouseDown, 2); await mouse(.leftMouseUp, 2); await until(2) { app.mode == .paused }
      expect(app.mode == .paused && r.paused, "a Pause right after Resume from the menu is never left out, however soon")
      await resumed()
      await mouse(.leftMouseDown); await mouse(.leftMouseUp); await mouse(.leftMouseDown, 2); await mouse(.leftMouseUp, 2); await wait(0.5)
      expect(app.mode == .paused && FakeCore.running == 1, "a double click on Pause pauses and does not finish")
      await resumed()
      await mouse(.leftMouseDown); await wait(0.1); app.pause(); await until(2) { app.page.session?.files != nil }; await mouse(.leftMouseUp); await wait(0.5)
      expect(app.mode == .paused && FakeCore.running == 1, "held as Pause while the menu pauses, let go as Finish: the recording is not ended")
      FakeCore.opening = 0.5
      await until(2) { !app.pausing }; app.resume(); await wait(0.1)
      await mouse(.leftMouseDown); await until(3) { app.mode == .live }; await mouse(.leftMouseUp); await until(2) { app.mode == .paused }
      expect(app.mode == .paused && r.paused, "Pause held down while Resume opens, let go when it has opened: it pauses")
      FakeCore.opening = 0
      await until(2) { !app.pausing }
      await mouse(.leftMouseDown); await mouse(.leftMouseUp); await until(3) { app.mode == .idle }
      expect(app.mode == .idle && FakeCore.running == 0, "a click on Finish finishes")
      w.setFrame(frame, display: false)
      await live(); await wait(0.5)
      r = core.latest!
    } else { expect(false, "main window for the Pause button") }
    var wrong = [String]()
    FakeCore.opening = 0.04
    for k in 0..<81 {
      var rest = k, name = "", last = app.mode == .paused  // what the last press that counted asked for
      for _ in 0..<4 {
        switch rest % 3 {
        case 0: if app.mode == .live || app.resuming { last = true }; app.pause(); name += "pause "
        case 1: if app.mode == .paused, !app.pausing, !app.resuming { last = false }; app.resume(); name += "resume "
        default: await wait(0.03); name += "wait "
        }
        rest /= 3
      }
      func settled() -> Bool { (app.mode == .paused) == last && !app.resuming && !app.pausing && r.paused == last && app.recorded && FakeCore.running == 1 && (app.mode == .live) == (app.page.session?.files == nil) }
      await wait(0.15); await until(3) { settled() }
      if !settled() { wrong.append(name) }
    }
    expect(wrong.isEmpty, "81 orders of pause, resume and wait: the last press that counts wins, and what is shown is what runs \(wrong.prefix(3))")
    FakeCore.opening = 0
    if app.mode == .paused { await resumed() }
    await wait(0.5)
    FakeCore.pausing = 0.6
    app.pause(); await wait(0.2)
    expect(app.mode == .paused && saved()?.files == nil, "until the last words are written, the transcript on disk says its sound is unfinished: a crash then offers it")
    await app.stop()
    expect(app.mode == .idle && FakeCore.running == 0 && saved()?.files != nil && saved()?.isEmpty == false && app.pausedAt == nil && bar.face == .idle && bar.image.isTemplate, "Finish while it is still pausing ends the recording and saves it")
    let done = app.page.session?.id
    app.resume(); app.pause(); expect(app.mode == .idle && done != nil, "a finished recording cannot be paused or resumed")
    await live()
    let next = core.latest!, nextID = app.page.session!.id
    await wait(0.8)
    expect(app.mode == .live && nextID != done && app.page.session?.id == nextID && app.page.session?.pauses == nil && !next.paused, "a pause that was on its way does not touch the next recording")
    FakeCore.pausing = 0.08
    next.send(.warning("Microsoft Teams quit. Recording goes on.", urgent: true)); await wait()
    await paused()
    expect(app.mode == .paused && app.notice?.actions.first?.0 == "Stop Recording", "a message stays through a pause")
    app.notice?.actions.first?.1(); await until(3) { app.mode == .idle }
    expect(app.mode == .idle && FakeCore.running == 0 && saved()?.files != nil, "Stop in a message ends a paused recording")
    await live(); await wait(1.2); app.pause()
    var asked = 0
    let quit = await app.mayQuit { _ in asked += 1; return .stay }
    expect(quit && asked == 0 && app.mode == .idle && FakeCore.running == 0 && saved().map { $0.files != nil && !$0.isEmpty } == true, "quitting in a pause finishes the recording and saves it")

    // the end is a cut too, at the press
    await live(); await wait(0.5)
    let ending = core.latest!
    app.press()
    expect(ending.paused, "Stop cuts at the press, before Finishing is shown and before anything else has its turn")
    await until(3) { app.mode == .idle }
    await live(); await paused()
    let finishing = core.latest!, was = finishing.cut
    app.stopPressed()
    expect(finishing.cut > was, "and so does Finish")
    await until(3) { app.mode == .idle }
    // dictation in a pause, as during a recording
    await live(); await wait(1); await paused()
    let call = core.latest!, words = count(), d = app.dictation, old = (d.keyIsDown, d.front, d.spot, d.insert)
    var typed = [String]()
    d.keyIsDown = { _ in true }; d.front = { 42 }; d.spot = { _ in nil }; d.insert = { t, _, _ in typed.append(t); return .inserted }
    d.turn(true); d.press(); await wait(2.5)
    let face = bar.face
    d.release(); await wait(1.4)
    expect(typed.count == 1 && face == .dictating && app.mode == .paused && call.paused && count() == words && bar.face == .paused, "dictation works in a pause and leaves it paused")
    await d.wrapUp(); d.close(); d.turn(false); (d.keyIsDown, d.front, d.spot, d.insert) = old
    await app.stop()

    // the line in the transcript is drawn, not written: it cannot be copied, found or saved
    func w(_ t: String, _ a: Double) -> Word { Word(text: t, start: a, end: a + 0.4) }
    let v = TranscriptScroll(player: Player())
    v.text.still = true; v.setFrameSize(NSSize(width: 640, height: 400)); v.layoutSubtreeIfNeeded()
    s = Session(kind: .call, lang: "en", me: [w("One", 0), w("two.", 0.5), w("Five", 20)], others: [w("Three", 10.2), w("four.", 10.7)]); s.pauses = [10, 15, 30]
    v.show(s, partial: [:], live: false); v.layoutSubtreeIfNeeded()
    let text = v.text.string, places = ["two.", "Three", "four.", "Me  0:20", "Five"].map { text.range(of: $0)?.lowerBound }
    expect(v.text.pauseLines == ["Paused at 0:10", "Paused at 0:15"] && !text.contains("Paused") && !places.contains(nil) && places.compactMap { $0 } == places.compactMap { $0 }.sorted(), "pauses are lines between the words, and one that nothing follows is left out: \(v.text.pauseLines)")
    expect(!s.text.contains("Paused") && !s.export.contains("Paused") && s.text.contains("Others: Three four.") && s.duration == 20.4, "and no part of the text, its times or its length")
    v.show(s, partial: [:], live: true)
    expect(v.text.pauseLines.count == 3, "while the recording can go on, the last pause is shown")
    s = Session(kind: .dictation, me: [w("a", 0), w("b", 12)]); s.pauses = [10]
    v.show(s, partial: [:], live: false)
    expect(v.text.pauseLines == ["Paused at 0:10"] && v.text.string.split(whereSeparator: \.isWhitespace) == ["a", "b"] && s.text == "a b", "also without speakers")
    let before = try? JSONDecoder().decode(Session.self, from: Data(#"{"id":"\#(UUID().uuidString)","at":0,"kind":"call","me":[],"others":[]}"#.utf8))
    let plain = String(data: (try? JSONEncoder().encode(Session(kind: .call))) ?? Data(), encoding: .utf8) ?? "pauses"
    expect(before != nil && before?.pauses == nil && before?.parts.count == 1 && !plain.contains("pauses"), "a transcript from before opens unchanged, and one without pauses is stored as before")

    func picture(_ i: NSImage) -> Data? { i.tiffRepresentation }
    expect(Bar.ear.isTemplate && Bar.ear.size.height <= 18 && Bar.draw(.paused).size.width <= 26, "the menu bar shows the ear in its own colour, and no state is wider than an icon")
    expect(picture(Bar.draw(.live, 0)) != picture(Bar.draw(.live, 12)) && picture(Bar.draw(.live, 6)) != picture(Bar.draw(.live, 6, muted: true)) && picture(Bar.draw(.paused)) != picture(Bar.draw(.live)), "the key in it follows the voice, and muted and paused look different")

    bar.still = still; app.dismissNotice()
    for s in app.sessions { app.delete(s) }; app.dismissToast(); app.show(nil); app.callApp = nil
    for k in ["primedMic", "primedCall"] { app.prefs.removeObject(forKey: k) }
    try? files.removeItem(at: app.root.appending(path: "Recordings"))
  }
}
