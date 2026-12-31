import SwiftUI
import EarshotCore

extension Director {
  func checkRecording(_ expect: (Bool, String) -> Void) async {
    func wait(_ s: Double = 0.06) async { try? await Task.sleep(for: .seconds(s)) }
    let bar = app.bar, core = app.core as! FakeCore
    func state(_ face: Bar.Face, ticking: Bool) {
      expect(bar.face == face && bar.dockFace == face && bar.ticking == ticking && bar.image.isTemplate == (face == .idle), face.rawValue + " in menu and Dock, clock " + (ticking ? "on" : "off"))
    }
    let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    let groups = HistoryList.days([0, 0, 1, 3, 400].map { Session(at: noon - $0 * 86400, kind: .call) }, now: noon)
    expect(groups.map(\.sessions.count) == [2, 1, 1, 1] && groups[0].name == "Today" && groups[1].name == "Yesterday", "transcripts by day")
    expect([0.2, 42, 1984, 3600, 3725].map(HistoryList.Row.length) == ["1 s", "42 s", "33 min", "1 h", "1 h 2 min"], "lengths in words")
    expect([1e30, .infinity, .nan, -1e30].map(clock) == ["277777:46:40", "277777:46:40", "0:00", "0:00"] && [1e30, .infinity, .nan, -5].map(HistoryList.Row.length).allSatisfy { !$0.isEmpty } && !HistoryList.days([Session(at: Date(timeIntervalSinceReferenceDate: 1e30), kind: .call), Session(at: Date(timeIntervalSinceReferenceDate: -1e30), kind: .call)]).isEmpty, "absurd numbers from a damaged file end nothing")
    app.openSettings(); expect(app.panel == .general, "Settings opens at its first page")
    let look = NSApp.appearance
    app.look = .dark; expect(NSApp.appearance?.name == .darkAqua && app.prefs.string(forKey: "look") == "dark", "dark, and remembered")
    app.look = .light; expect(NSApp.appearance?.name == .aqua, "light")
    app.look = .system; expect(NSApp.appearance == nil, "as macOS")
    NSApp.appearance = look
    app.open(.languages); app.open(.history); app.openSettings(); expect(app.panel == .languages, "and later at the page seen last")
    app.open(nil)
    let still = bar.still
    bar.still = false
    state(.idle, ticking: false)
    bar.dictating = true; state(.dictating, ticking: true)
    bar.still = true; state(.dictating, ticking: false)
    bar.dictating = false; bar.still = false
    expect(!app.canMute && !app.startMuted, "microphone is on by default and has no solo mute")
    app.callApp = "com.microsoft.teams2"; micPictures("idle"); app.toggleMic(); micPictures("idle")
    expect(app.startMuted && app.prefs.bool(forKey: "startMuted"), "the call preference is saved")
    FakeCore.mute = true
    let opening = Task { await app.record() }
    await wait()
    expect(app.canMute && app.muted && app.panel == nil, "muted start skips the microphone primer")
    expect(bar.image.size.width <= 26, "no wider than a normal icon, or macOS hides it beside the notch")
    app.toggleMic(); await opening.value
    expect(core.latest?.muted == false && app.startMuted && !bar.muted, "unmute during start reaches the recording only")
    await app.stop()
    var time = 0.0
    app.now = { time }
    await app.record(); state(.starting, ticking: false)
    let r = core.latest!
    expect(r.muted && bar.muted && app.micCommand == "Unmute My Microphone", "the next call starts muted")
    micPictures("starting")
    r.send(.started); r.send(.language(.me, "en", nil)); r.send(.language(.others, "en", nil)); await wait()
    state(.live, ticking: true)
    micPictures("live")
    time = 299; r.send(.commit(.me, [])); await wait(); app.checkSilence(); expect(app.notice == nil, "no early reminder")
    time += 1; app.checkSilence(); state(.attention, ticking: true)
    expect(app.notice?.priority == .silence && app.card?.canBecomeKey == false && app.card?.canBecomeMain == false, "five minutes, card leaves focus alone")
    app.notice?.actions.last?.1(); time += 899; app.checkSilence(); expect(app.notice == nil, "Keep gives fifteen more minutes")
    time += 1; app.checkSilence(); expect(app.notice?.priority == .silence, "reminder returns")
    let word = Word(text: "Hi", start: 0, end: 1)
    r.send(.partial(.others, open: [], tail: [word])); await wait(); expect(app.notice == nil, "the others are speaking")
    app.toggleMic(); micPictures("live")
    expect(!r.muted && app.startMuted && !bar.muted, "live unmute leaves the preference alone")
    app.toggleMic(); expect(r.muted && bar.muted, "live mute"); app.toggleMic()
    time += 300; app.checkSilence(); r.send(.commit(.me, [word])); await wait(); expect(app.notice == nil, "I spoke")
    let hint = CoreEvent.otherLanguage(.others, lang: "fa", file: "fa.tzf")
    r.send(hint); await wait()
    expect(app.notice?.text == "The others seem to speak Persian, but English is being written.", "names the side and both languages")
    if let n = app.notice { pictures(n) }
    r.send(.missingPack(lang: "ar", file: "ar.tzf")); r.send(.warning("Sound lost.", urgent: true)); r.send(.warning("Quiet.")); await wait()
    expect(app.notice?.text == "Sound lost.", "urgent wins over language, missing pack and quiet warning")
    app.closeNotice(); expect(app.notice?.priority == .missing, "next is missing pack")
    app.closeNotice(); expect(app.notice?.actions.first?.0 == "Switch to Persian", "language suggestion still available")
    let original = app.lang
    app.notice?.actions.first?.1(); await wait()
    expect(r.writes.first?.0 == .others && app.page.session?.langOthers == "fa" && app.page.session?.lang == "en" && app.lang == original, "switch only this side in this call")
    let mine = CoreEvent.otherLanguage(.me, lang: "fa", file: "fa.tzf")
    r.send(mine); await wait(); app.notice?.actions.last?.1(); r.send(mine); await wait()
    expect(app.notice == nil && r.writes.count == 1, "Keep English lasts for the recording")
    let download = CoreEvent.otherLanguage(.me, lang: "fr", file: "fr-de.tzf")
    r.send(download); await wait()
    expect(app.notice?.actions.first?.0 == "Download 32.3 MB", "shows the size of the missing pack")
    app.notice?.actions.first?.1()
    await app.installs["fr-de.tzf"]?.task?.value; await wait()
    expect(r.writes.last?.1 == "fr" && app.page.session?.lang == "fr" && app.lang == original, "switch after download")
    r.send(.otherLanguage(.me, lang: "ar", file: "ar.tzf")); await wait(); app.notice?.actions.first?.1()
    r.send(.otherLanguage(.me, lang: "de", file: "fr-de.tzf")); await wait(); app.notice?.actions.last?.1()
    await app.installs["ar.tzf"]?.task?.value; await wait()
    expect(r.writes.count == 2, "a later choice wins over a download")
    time += 300; app.checkSilence(); app.closeNotice(); time += 900; app.checkSilence()
    expect(app.notice == nil && app.mode == .live, "closing leaves recording running")
    r.send(.otherLanguage(.me, lang: "he", file: "he.tzf")); await wait(); app.notice?.actions.first?.1()
    r.send(.warning("Teams quit. Recording goes on.", urgent: true)); await wait()
    expect(app.notice?.actions.first?.0 == "Stop Recording", "call app quit")
    app.notice?.actions.first?.1()
    for _ in 0..<100 where app.mode == .live { await wait(0.01) }
    state(.stopping, ticking: false)
    await app.stop(); state(.idle, ticking: false)
    await app.record(); r.send(.warning("Earlier", urgent: true)); r.send(.commit(.me, [word])); await wait()
    expect(app.notice == nil && app.page.session?.isEmpty == true, "late events stay with the earlier recording")
    let next = core.latest!
    next.send(.started); await wait()
    app.toggleMic()
    next.send(.warning("Microphone access denied. Your side stays silent.", urgent: true)); await wait()
    expect(app.muted && bar.muted && app.notice?.priority == .urgent, "denied access restores the off indicator")
    app.closeNotice()
    await app.installs["he.tzf"]?.task?.value
    expect(r.writes.count == 2 && next.writes.isEmpty, "a download cannot change the next recording")
    next.stopError = .diskFull; await app.stop()
    expect(app.notice?.priority == .failure && bar.alert, "stop error stays available")
    app.closeNotice(); state(.idle, ticking: false)
    app.startMuted = false; app.prefs.set(true, forKey: "primedCall")
    let starting = Task { await app.record() }
    await wait(); app.toggleMic(); await starting.value
    for _ in 0..<100 where core.latest === next || core.latest == nil { await wait(0.02) }
    expect(app.muted && core.latest?.muted == true && !app.startMuted, "mute replaces a pending unmuted start")
    await app.stop()
    FakeCore.mute = false
    app.transcribe(URL(fileURLWithPath: "/tmp/example.wav")); state(.file, ticking: false)
    app.press(); await app.wrapUp(); state(.idle, ticking: false)
    expect(NSApp.dockTile.contentView == nil && FakeCore.running == 0, "back to the original icon")
    app.now = { ProcessInfo.processInfo.systemUptime }; bar.still = still
    for s in app.sessions { app.delete(s) }; app.dismissToast(); app.show(nil); app.callApp = nil
    await checkSessions(expect)
    await checkNext(expect)
    await checkScroll(expect)
    await checkFollowing(expect)
    await checkResizing(expect)
    await checkPanels(expect)
    await checkTyping(expect)
  }

  /// In the real window, where the room above and below the text is known only after the first layout.
  func checkFollowing(_ expect: (Bool, String) -> Void) async {
    func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    guard let w = window, let content = w.contentView else { return expect(false, "main window for the live transcript") }
    let old = w.frame, core = app.core as! FakeCore, words = (0..<400).map { Word(text: "word\($0)", start: Double($0), end: Double($0) + 0.5) }
    w.setContentSize(NSSize(width: 960, height: 740)); app.page.guess.visible = true
    app.prefs.set(true, forKey: "primedMic"); FakeCore.mute = true
    await app.record(); core.latest!.send(.started); await wait(0.8)
    for part in 0..<4 { core.latest!.send(.commit(.me, Array(words[part * 100..<(part + 1) * 100]))); await wait(0.25) }
    let text = content.words, scroll = text?.enclosingScrollView as? TranscriptScroll
    func hidden() -> CGFloat { guard let text, let scroll else { return .infinity }; return text.frame.height - scroll.contentView.bounds.minY - (scroll.bounds.height - scroll.contentInsets.bottom) }
    expect(scroll?.following == true && scroll?.offersJump == false && abs(hidden()) < 1, "a new recording follows its newest words, clear of the controls")
    app.say("Something above.", priority: .quiet); core.latest!.send(.commit(.me, words)); await wait(0.6)
    expect(scroll?.following == true && abs(hidden()) < 1, "also when a message appears above")
    app.dismissNotice(); await wait(0.6); w.setContentSize(NSSize(width: 700, height: 600)); await wait(0.5)
    expect(scroll?.following == true && abs(hidden()) < 1, "and in a smaller window")
    guard let text, let scroll else { return }
    // Reading back: whatever comes and goes, no line moves.
    scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY - 500)); scroll.reflectScrolledClipView(scroll.contentView); await wait(0.3)
    let index = text.characterIndexForInsertion(at: NSPoint(x: 60, y: scroll.contentView.bounds.minY + 260))
    func place() -> CGFloat { text.firstRect(forCharacterRange: NSRange(location: index, length: 1), actualRange: nil).midY }
    let at = place(); var most: CGFloat = 0
    for step in 0..<8 {
      switch step {
      case 1: app.say("Something above.", priority: .quiet)
      case 3: app.dismissNotice()
      case 4: app.open(.history)
      case 5: app.open(nil)
      case 6: app.renaming = app.page.session?.id
      case 7: app.renaming = nil
      default: break
      }
      core.latest!.send(.commit(.me, Array(words.prefix(40)))); core.latest!.send(.partial(.me, open: Array(words.prefix(5)), tail: []))
      for _ in 0..<12 { await wait(0.04); most = max(most, abs(place() - at)) }
    }
    expect(!scroll.following && scroll.offersJump && most < 1, "reading back, no line moves while words, a message, a panel and a name come and go")
    FakeCore.mute = false; await app.stop(); w.setFrame(old, display: false)
    for s in app.sessions { app.delete(s) }; app.dismissToast(); app.show(nil); app.prefs.removeObject(forKey: "primedMic"); await wait(0.4)
  }

  /// AppKit ends the app here if SwiftUI still sets the frame of the window from inside its layout.
  private func checkResizing(_ expect: (Bool, String) -> Void) async {
    func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    guard let w = window else { return expect(false, "main window for resizing") }
    let old = w.frame
    app.adopt(Session(kind: .dictation, me: [Word(text: "one", start: 0, end: 1)]))
    for step in 0..<4 {
      w.setContentSize(NSSize(width: 960, height: 740)); await wait(0.5)
      switch step {
      case 0: app.say("Leaving.", priority: .quiet); await wait(0.6); app.dismissNotice()
      case 1: app.show(nil)
      case 2: app.open(.history)
      default: app.open(nil)
      }
      if step < 2 { w.setContentSize(NSSize(width: 700, height: 640)) }
      else { for k in 1...20 { w.setContentSize(NSSize(width: 960 - CGFloat(k) * 13, height: 740 - CGFloat(k) * 5)); await wait(0.01) } }
      await wait(0.6)
    }
    expect(w.frame.width == 700, "the window shrinks while a message leaves, the page changes and a panel opens or closes")
    w.setFrame(old, display: false)
    for s in app.sessions { app.delete(s) }; app.dismissToast(); app.show(nil); await wait(0.4)
  }

  /// After a meeting, one press of the record key begins another transcript from nothing.
  private func checkNext(_ expect: (Bool, String) -> Void) async {
    func wait(_ s: Double = 0.06) async { try? await Task.sleep(for: .seconds(s)) }
    let core = app.core as! FakeCore
    func word(_ t: String) -> Word { Word(text: t, start: 0, end: 1) }
    app.callApp = "com.microsoft.teams2"; app.startMuted = false; FakeCore.mute = true
    await app.record()
    let first = core.latest!, id = app.page.session!.id
    first.send(.started); first.send(.commit(.others, [word("Earlier")])); await wait()
    app.toggleMic(); await app.stop()
    let kept = Store.read(app.root).first { $0.id == id }
    expect(app.page.session?.id == id && kept?.isEmpty == false && kept?.files != nil, "the first meeting is saved and still open")
    app.deleting = kept
    app.press()
    for _ in 0..<200 where app.mode != .starting || core.latest === first { await wait(0.01) }
    expect(app.deleting == nil && app.sessions.contains { $0.id == id }, "a new recording cancels pending deletion")
    let second = core.latest!
    first.send(.commit(.others, [word("late")])); first.send(.replace(.me, [word("late")]))
    second.send(.started); await wait()
    expect(app.mode == .live && app.page.session?.id != id && app.page.session?.isEmpty == true && app.page.session?.recording != kept?.recording, "one press begins an empty transcript")
    expect(app.startedAt.map { Date().timeIntervalSince($0) < 5 } == true && !app.muted && !second.muted, "its clock starts again, with the usual microphone choice")
    second.send(.commit(.others, [word("New")])); await wait(); await app.stop()
    let now = Store.read(app.root), old = now.first { $0.id == id }
    expect(old?.others.map(\.text) == ["Earlier"] && old?.me.isEmpty == true && old?.files == kept?.files, "the first transcript and its audio are unchanged")
    expect(now.first { $0.id == app.page.session?.id }?.others.map(\.text) == ["New"], "the second has only its own words")
    FakeCore.mute = false
    for s in app.sessions { app.delete(s) }; app.dismissToast(); app.show(nil); app.callApp = nil
  }

  func checkUpdates(_ expect: (Bool, String) -> Void) async {
    let u = app.updates, base = Release.root, was = (u.fetch, u.now)
    func item(_ v: String, draft: Bool = false, file: String = "Earshot.dmg", from: String? = nil) -> String {
      "{\"tag_name\":\"\(v)\",\"draft\":\(draft),\"prerelease\":true,\"html_url\":\"\(base)tag/\(v)\",\"body\":\"News\",\"assets\":[{\"name\":\"\(file)\",\"browser_download_url\":\"\(from ?? base + "download/\(v)/")\(file)\"}]}"
    }
    func data(_ items: String...) -> Data { Data("[\(items.joined(separator: ","))]".utf8) }
    let best = try? Release.latest(data(item("v0.9.0"), item("v0.10.0"), item("v1.0.0", draft: true), item("v2.0.0", file: "a.apk"), item("v3.0.0-beta"), item("v4.0.0", from: "https://example.org/")))
    expect(best?.version == "0.10.0" && best?.download.absoluteString == base + "download/v0.10.0/Earshot.dmg", "newest usable release, pre-releases included")
    func read(_ d: Data) -> String { do { return try Release.latest(d)?.version ?? "none" } catch { return "refused" } }
    expect(read(data(item("v1.0.0", from: base + "download/../../x/"))) == "none", "no address outside our releases")
    expect(read(Data("{".utf8)) == "refused" && read(Data(count: Release.limit + 1)) == "refused", "broken and huge answers are refused")
    expect(!Release.newer(u.installed, than: u.installed) && !Release.newer("0.0.1", than: "0.1.0") && Release.newer("0.10.0", than: "0.9.0"), "versions compare as numbers")
    var calls = 0, version = "v98.0.0", clock = Date(), offline = false
    u.now = { clock }
    u.fetch = { calls += 1; if offline { throw URLError(.notConnectedToInternet) }; return data(item(version)) }
    await u.check(manual: false)
    expect(calls == 1 && app.notice?.text == "Earshot 98.0.0 is available." && app.notice?.priority == .quiet, "a new version is offered quietly")
    expect(app.notice?.actions.map(\.0) == ["Download", "What's new", "Later"] && app.card?.isVisible != true, "with its choices and without a card")
    app.notice?.actions.last?.1()
    clock += 86_000; await u.check(manual: false); expect(calls == 1, "not twice in a day")
    clock += 401; await u.check(manual: false); expect(calls == 2 && app.notice == nil, "Later hides this version")
    version = "v98.0.1"; await u.check(manual: true); expect(app.notice?.text.contains("98.0.1") == true, "but not the next one")
    app.closeNotice()
    version = "v0.0.1"; await u.check(manual: true); expect(u.status == "You have the newest version" && app.notice == nil, "nothing newer")
    offline = true; await u.check(manual: true); expect(u.status == "No internet connection.", "says why it could not check")
    clock += 90_000; await u.check(manual: false); expect(u.status.isEmpty && app.notice == nil, "a failed daily check is silent")
    let before = calls
    clock += 90_000; u.daily = false; await u.check(manual: false); u.daily = true; expect(calls == before, "can be turned off")
    app.prefs.set(true, forKey: "primedMic"); await app.record()
    await u.check(manual: false); await u.check(manual: true); expect(calls == before, "never while recording")
    await app.stop(); for s in app.sessions { app.delete(s) }; app.dismissToast(); app.show(nil)
    (u.fetch, u.now) = was
    for k in ["laterVersion", "lastUpdateCheck", "skipUpdates", "primedMic"] { app.prefs.removeObject(forKey: k) }
  }

  private func checkSessions(_ expect: (Bool, String) -> Void) async {
    let core = app.core as! FakeCore
    app.prefs.set(true, forKey: "primedMic")
    await app.record()
    try? await Task.sleep(for: .seconds(0.7))
    let id = app.page.session!.id
    app.newRecording()
    expect(app.mode == .live && app.page.session?.id == id && !app.canMute, "New leaves a running recording alone")
    app.rename(id, "Meeting")
    micPictures("named")
    await app.stop()
    expect(Store.read(app.root).first(where: { $0.id == id })?.title == "Meeting", "live title survives stop and reload")
    if Launch.shots != nil { try? await Task.sleep(for: .seconds(1.7)) }
    app.renaming = id; micPictures("editing"); app.renaming = nil
    app.rename(id, "   "); expect(app.page.session?.title == nil, "empty title restores automatic name")
    let title = "جلسهٔ برنامه‌ریزی تیم و بررسی گزارش‌های هفتهٔ آینده"
    app.rename(id, title)
    micPictures("finished")
    app.newRecording()
    expect(app.page.session == nil && app.mode == .idle && Store.read(app.root).first(where: { $0.id == id })?.title == title, "New returns to start and preserves the renamed transcript")
    micPictures("new")
    await app.record(); try? await Task.sleep(for: .seconds(0.2)); await app.stop()
    let second = app.page.session?.id
    expect(second != id && app.mode == .idle, "second recording after New")
    await app.record(); try? await Task.sleep(for: .seconds(0.2))
    let third = app.page.session!.id
    expect(third != second && app.mode == .live, "record again directly from a finished transcript")
    let folder = app.root.appending(path: "Recordings/\(core.latest!.id.uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? Data(count: 4096).write(to: folder.appending(path: "me.caf"))
    app.stopLimit = 0.05; await app.stop(); app.stopLimit = 45
    expect(app.mode == .idle && app.page.session?.files != nil && app.page.session?.missing != nil, "deadline releases Stop and keeps audio for Finish the text")
    app.newRecording(); try? await Task.sleep(for: .seconds(0.7))
    expect(app.page.session == nil && Store.read(app.root).contains(where: { $0.id == third && $0.missing != nil }), "late stop leaves the next screen alone")
    app.dismissNotice()
    for s in app.sessions { app.delete(s) }; app.dismissToast()
  }

  private func micPictures(_ phase: String) {
    guard let out = Launch.shots else { return }
    for dark in [false, true] {
      if phase == "editing" { app.renaming = app.page.session?.id }
      let view = RootView(page: app.page).environmentObject(app).environment(\.colorScheme, dark ? .dark : .light)
      let host = NSHostingView(rootView: view)
      host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      host.setFrameSize(NSSize(width: 480, height: 560)); host.layoutSubtreeIfNeeded()
      let name = "call-\(phase)-\((phase == "idle" ? app.startMuted : app.muted) ? "off" : "on")-\(dark ? "dark" : "light").png"
      if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appending(path: name))
      }
    }
  }

  func checkPanels(_ expect: (Bool, String) -> Void) async {
    guard let w = window, let content = w.contentView else { return expect(false, "main window for panel checks") }
    func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    func click(_ x: CGFloat, _ y: CGFloat) {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        NSApp.sendEvent(e)  // passes the event monitors too
      }
    }
    let old = w.frame
    w.setContentSize(NSSize(width: 960, height: 740))
    let sample = Session(kind: .dictation, me: [Word(text: "Hello", start: 0, end: 1)])
    for page in ["empty", "finished", "live"] {
      if page == "finished" { app.show(sample) }
      app.page.live = page == "live"
      await wait(0.55)
      for (panel, y) in [(Panel.history, 500.0), (.general, w.frame.height - 27), (.primer(call: false), 108)] {
        if let text = content.words { w.makeFirstResponder(text) }
        app.open(panel); await wait(0.45)
        let text = content.words
        if let text, let scroll = text.enclosingScrollView {
          text.setSelectedRange(NSRange(location: 0, length: 3))
          let p = NSPoint(x: scroll.frame.midX, y: scroll.frame.midY)
          expect(scroll.hitTest(p) == nil && !text.trackingAreas.contains { $0.userInfo?["words"] != nil } && w.firstResponder !== text, "no transcript hits, tracking or keys under panel")
        }
        let x = y == 108 ? 460.0 : 155
        click(x, y)
        await wait(0.08)
        expect(app.panel == nil && app.mode == .idle && app.player.playing == nil && (text == nil || text?.selectedRange().length == 3), "outside click at y=\(y) closes only panel over \(page)")
        app.open(nil)
        if let text {
          let scroll = text.enclosingScrollView!, middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
          expect(text.trackingAreas.contains { $0.userInfo?["words"] != nil } && content.hitTest(middle) === text, "tracking and clicks return without moving the pointer")
        }
      }
    }
    app.page.live = false
    app.adopt(sample); app.open(.history); await wait(0.55)
    click(800, 100); await wait(0.08)
    expect(app.panel == .history, "empty space inside panel keeps it open")
    click(509, w.frame.height - 13); await wait(0.1)
    expect(app.panel == nil, "rounded corner is outside the panel")
    app.open(.history); await wait(0.5)
    app.deleting = sample; await wait(0.45)
    click(155, 500); await wait(0.12)
    expect(app.deleting == nil && app.panel == .history && app.sessions.contains { $0.id == sample.id }, "outside click cancels only deletion")
    app.deleting = sample; await wait(0.4)
    app.confirmDeletion(sample.id); let toast = app.toast?.id
    app.confirmDeletion(sample.id)
    expect(app.deleting == nil && app.panel == .history && app.page.session == nil && !app.sessions.contains { $0.id == sample.id } && toast != nil && app.toast?.id == toast, "delete once with undo, retaining history")
    app.deleting = sample; app.confirmDeletion(sample.id)
    expect(app.deleting == nil && app.toast?.id == toast, "stale deletion ignored")
    app.dismissToast(); app.open(nil)
    app.adopt(sample)
    func field(_ v: NSView) -> NSTextField? { (v as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? v.subviews.lazy.compactMap(field).first }
    func type(_ name: String) async {
      app.renaming = sample.id; await wait(0.3)
      if let f = field(content) { w.makeFirstResponder(f); f.currentEditor()?.selectAll(nil); (f.currentEditor() as? NSTextView)?.insertText(name, replacementRange: NSRange(location: NSNotFound, length: 0)) }
      await wait(0.1)
    }
    var name: String? { Store.read(app.root).first { $0.id == sample.id }?.title }
    await type("Typed"); app.newRecording(); await wait(0.6)
    expect(name == "Typed" && app.renaming == nil, "leaving the transcript saves the name being typed")
    app.show(app.sessions.first { $0.id == sample.id }); await wait(0.6)
    await type("Clicked"); click(400, w.frame.height - 27); await wait(0.2)
    expect(name == "Clicked" && app.renaming == nil, "a click elsewhere saves it")
    await type("Dropped"); field(content)?.currentEditor()?.doCommand(by: #selector(NSResponder.cancelOperation(_:))); await wait(0.2)
    expect(name == "Clicked" && app.renaming == nil, "Escape does not")
    app.deleting = sample; await wait(0.4)
    let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    w.makeFirstResponder(nil); if !w.performKeyEquivalent(with: escape) { w.sendEvent(escape) }; await wait(0.1)
    expect(app.deleting == nil && app.sessions.contains { $0.id == sample.id }, "Escape cancels deletion wherever the focus is")
    app.delete(sample); app.dismissToast(); await wait(0.6); w.setFrame(old, display: false)
  }

  /// Keys typed into a name belong to the name. They are given to this window only, in the order the app gives them:
  /// shortcuts first, then whoever has the keyboard. No key of whoever uses this Mac is read or sent.
  func checkTyping(_ expect: (Bool, String) -> Void) async {
    guard let w = window, let content = w.contentView else { return expect(false, "main window for typing a name") }
    func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    func press(_ characters: String, _ code: UInt16) async {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        if type == .keyUp || !(w.performKeyEquivalent(with: e) || NSApp.mainMenu?.performKeyEquivalent(with: e) == true) { w.sendEvent(e) }
      }
      await wait(0.06)
    }
    func fields(_ v: NSView) -> [NSTextField] { ((v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + v.subviews.flatMap(fields) }
    let old = w.frame
    w.setContentSize(NSSize(width: 960, height: 740))
    // with sound, so that Return could also mean "Play from Selection"; the file is not there, so nothing can be heard
    var sample = Session(kind: .dictation, title: "Old", me: [Word(text: "Hello", start: 0, end: 1)])
    sample.files = RecordingFiles(me: URL(fileURLWithPath: "/tmp/earshot-no-sound.wav"), others: nil, duration: 1)
    var name: String? { Store.read(app.root).first { $0.id == sample.id }?.title }
    func type(_ keys: [(String, UInt16)]) async -> Bool {
      guard let f = fields(content).first(where: { $0.stringValue == name }) else { return false }
      w.makeFirstResponder(f); f.currentEditor()?.selectAll(nil); await wait(0.1)
      for k in keys { await press(k.0, k.1) }
      await wait(0.4)
      return true
    }
    // A, Space, b, c, Delete, Left, Z, Return; then Persian with a space; then a letter and Escape
    let latin: [(String, UInt16)] = [("A", 0), (" ", 49), ("b", 11), ("c", 8), ("\u{7f}", 51), ("\u{f702}", 123), ("Z", 6), ("\r", 36)]
    let persian: [(String, UInt16)] = [("س", 1), (" ", 49), ("ب", 3), ("\r", 36)], dropped: [(String, UInt16)] = [("x", 7), ("\u{1b}", 53)]
    app.adopt(sample); await wait(0.6)
    for (keys, wanted) in [(latin, "A Zb"), (persian, "س ب"), (dropped, "س ب")] {
      app.renaming = sample.id; await wait(0.4)
      let found = await type(keys)
      expect(found && name == wanted && app.renaming == nil && app.page.session?.id == sample.id && app.deleting == nil && app.player.playing == nil, "the name above the transcript takes Space, Delete, an arrow, Return and Escape as any text field: \(name ?? "-") for \(wanted)")
    }
    app.rename(sample.id, "Old"); app.show(nil); app.open(.history); await wait(0.8)
    for (keys, wanted) in [(latin, "A Zb"), (persian, "س ب"), (dropped, "س ب")] {
      HistoryList.rename?(sample.id); await wait(0.4)
      let found = await type(keys)
      expect(found && name == wanted && app.panel == .history && app.page.session == nil && app.deleting == nil, "and so does the name in the list of transcripts, which neither opens nor asks to delete: \(name ?? "-") for \(wanted)")
    }
    app.open(nil); app.deleting = nil
    if let s = app.sessions.first(where: { $0.id == sample.id }) { app.delete(s) }; app.dismissToast(); app.show(nil); await wait(0.6)
    w.setFrame(old, display: false)
  }

  private func checkScroll(_ expect: (Bool, String) -> Void) async {
    let v = TranscriptScroll(player: Player())
    v.text.still = true
    func size(_ w: CGFloat, _ h: CGFloat) { v.setFrameSize(NSSize(width: w, height: h)); v.layoutSubtreeIfNeeded() }
    size(640, 270)
    let words = (0..<6000).map { Word(text: "word\($0)", start: Double($0), end: Double($0)+0.5) }
    var s = Session(kind: .dictation, me: words)
    func show(_ live: Bool = true) { v.show(s, partial: [:], live: live); v.layoutSubtreeIfNeeded() }
    func scroll(_ y: CGFloat) { v.contentView.scroll(to: NSPoint(x: 0, y: y)); v.reflectScrolledClipView(v.contentView) }
    var y: CGFloat { v.contentView.bounds.minY }
    var bottom: CGFloat { v.text.frame.height - v.contentView.bounds.height }
    show(); expect(v.following && bottom > 100 && abs(y-bottom) < 1, "long transcript follows")
    scroll(y-1); let read = y
    expect(!v.following && v.offersJump && !v.hasNewWords, "one point up shows the arrow")
    v.show(s, partial: [.me: ([], Array(words.prefix(30)))], live: true)
    expect(v.hasNewWords && y == read, "guesses light the dot without scrolling")
    scroll(350); let before = y
    v.text.setSelectedRange(NSRange(location: 120, length: 5))
    s.me += words.prefix(30); show()
    expect(!v.following && before == y && v.text.selectedRange().length == 5, "words preserve position and selection")
    size(640, 210); expect(y == before && !v.following, "notice changes height")
    let a = v.text.anchor(at: y)!
    size(780, 260)
    expect(abs(v.text.offset(for: a)! - y) < 1 && !v.following, "rewrap keeps the same line")
    s.me.insert(contentsOf: (1...40).map { Word(text: "before", start: -Double($0), end: 0) }, at: 0); show()
    expect(abs(v.text.offset(for: a)! - y) < 1, "replacement above the reader")
    s.me = []; show(); s.me = words; show()
    expect(abs(v.text.offset(for: a)! - y) < 1 && !v.following, "reset and replacement restore the line")
    v.resumeFollowing(); expect(v.following && !v.offersJump && abs(y-bottom) < 1, "Reduce Motion jumps straight down")
    v.text.setSelectedRange(NSRange(location: 60, length: 0))
    v.text.setSelectedRange(NSRange(location: 52, length: 8), affinity: .upstream, stillSelecting: true)
    expect(!v.following, "selecting backwards pauses before autoscroll")
    v.text.setSelectedRange(NSRange(location: 52, length: 8)); v.resumeFollowing()
    v.text.scrollRangeToVisible(NSRange(location: 10, length: 3))
    expect(!v.following, "Find or accessibility jump pauses following")
    scroll(bottom); expect(v.following && !v.offersJump, "scroll to end resumes")
    scroll(100); v.text.still = false; v.resumeFollowing()
    s.me += words.prefix(30); show()
    try? await Task.sleep(for: .seconds(0.35))
    expect(v.following && abs(y-bottom) < 1, "smooth return lands on incoming words")
    scroll(180); let left = y; show(false)
    expect(!v.offersJump && y == left, "end leaves reader alone")
    s = Session(kind: .file, me: words); show(); expect(v.following && abs(y-bottom) < 1, "file starts following")
    scroll(y-5); show(); expect(!v.following && v.offersJump, "file can pause too")
    show(false); expect(!v.offersJump, "no arrow in a finished transcript")
    // the header and the controls float over the text
    let above = 116.0, below = 190.0
    let box = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 600)); box.addSubview(v)
    v.text.still = true; size(640, 600); show(); v.resumeFollowing(); v.clear(above, below); v.layoutSubtreeIfNeeded()
    var lowest: CGFloat { v.text.frame.height - y }
    expect(v.following && abs(lowest - (600 - below)) < 1, "the newest words stay above the controls")
    s.me += words.prefix(30); show(); expect(v.following && abs(lowest - (600 - below)) < 1, "also as more arrive")
    scroll(y - 90); let line = v.text.anchor(at: y + above)!
    v.clear(above + 60, below); v.layoutSubtreeIfNeeded()
    expect(!v.following && abs(v.text.offset(for: line)! - y - above) < 1, "a message above moves no line while reading")
    v.clear(above, below)
    let arrow = v.subviews.first { $0 is NSButton }!
    expect(!arrow.isHidden && arrow.frame.maxY <= 600 - below && arrow.frame.minY > above, "the arrow sits above the controls")
    func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? { v.hitTest(v.convert(NSPoint(x: x, y: y), to: box)) }
    expect(hit(320, 300) === v.text && hit(320, 40) == nil && hit(320, 560) == nil && hit(arrow.frame.midX, arrow.frame.midY) === arrow, "clicks reach the text only where nothing floats over it")
    v.text.still = false; v.resumeFollowing(); try? await Task.sleep(for: .seconds(0.35)); expect(abs(lowest - (600 - below)) < 1, "and leads back above them")
    s = Session(kind: .dictation, me: words); show(false); expect(abs(y + above) < 1, "a transcript opens with its first line below the header")
    v.clear(above + 60, below); expect(abs(y + above + 60) < 1, "and stays below it when a message appears")
    let find = NSMenuItem(); find.tag = NSTextFinder.Action.showFindInterface.rawValue; v.text.performTextFinderAction(find)
    expect(v.isFindBarVisible && abs(y + v.contentView.contentInsets.top) < 1 && y < -above - 70, "the find bar covers no line either")
    find.tag = NSTextFinder.Action.hideFindInterface.rawValue; v.text.performTextFinderAction(find)
    scroll(900); v.clear(above, below); expect(abs(y - 900) < 1, "in the middle nothing jumps")
    scroll(bottom + below); expect(abs(lowest - (600 - below)) < 1, "its last line can be scrolled clear of the controls")
  }
}

extension Director {
  func pictures(_ hint: Notice) {
    guard let out = Launch.shots else { return }
    func save(_ rep: NSBitmapImageRep, _ name: String) {
      try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appending(path: name + ".png"))
    }
    func draw(_ name: String, _ w: Int, _ h: Int, _ paint: () -> Void) {
      let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      paint()
      NSGraphicsContext.restoreGraphicsState()
      save(rep, name)
    }
    for face in Bar.Face.allCases {
      for size in [64, 128] {
        for strength in [0, 6, 12] {
          draw("dock-\(face)-\(size)-\(strength)", size, size) {
            RecordingIcon.draw(face, face == .file ? 65 : face == .live || face == .dictating ? strength : 0, in: NSRect(x: 0, y: 0, width: size, height: size))
          }
        }
      }
    }
    for dark in [false, true] {
      let theme = dark ? "dark" : "light", appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
      appearance.performAsCurrentDrawingAppearance {
        draw("bar-\(theme)", 240, (Bar.Face.allCases.count + 1) * 60) {
          (dark ? NSColor.darkGray : .lightGray).setFill(); NSRect(x: 0, y: 0, width: 240, height: 480).fill()
          for (i, face) in (Bar.Face.allCases + [.live]).enumerated() {
            let image = face == .idle ? Bar.ear : Bar.draw(face, 7, muted: i == Bar.Face.allCases.count)
            image.draw(in: NSRect(x: 94, y: i*60+12, width: face == .idle ? 36 : 52, height: 36))
          }
        }
        @MainActor func shot(_ v: NSView, _ name: String) {
          v.appearance = appearance
          v.layoutSubtreeIfNeeded()
          if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: rep); save(rep, "\(name)-\(theme)") }
        }
        for (i, n) in [hint, Notice(text: AppModel.explain(CoreError.systemAudioDenied), actions: [("Open System Settings", {})]), Notice(text: "Still recording. Nobody has spoken for 5 minutes.", actions: [("Stop Recording", {}), ("Keep Recording", {})])].enumerated() {
          let v = NSHostingView(rootView: AttentionCard(notice: n, app: app, close: {}))
          v.setFrameSize(v.fittingSize); shot(v, "card-\(i)")
        }
        for fa in [false, true] {
          let v = TranscriptScroll(player: Player())
          v.text.still = true; v.appearance = appearance
          v.setFrameSize(NSSize(width: 520, height: 310)); v.layoutSubtreeIfNeeded()
          let core = FakeCore(.init(persian: fa), root: app.root)
          let lines = core.lines(4)
          var s = Session(kind: .call, lang: fa ? "fa" : "en", me: lines.filter { $0.0 == .me }.flatMap(\.1), others: lines.filter { $0.0 == .others }.flatMap(\.1))
          v.show(s, partial: [:], live: true)
          v.contentView.scroll(to: NSPoint(x: 0, y: 12)); v.reflectScrolledClipView(v.contentView)
          s.me.append(Word(text: "…", start: 500, end: 501)); v.show(s, partial: [:], live: true)
          v.drawsBackground = true; v.backgroundColor = Theme.background.ns
          shot(v, fa ? "persian" : "english")
        }
      }
    }
  }
}
