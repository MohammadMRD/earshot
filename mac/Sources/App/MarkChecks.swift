import SwiftUI
import EarshotCore

/// One press marks a moment. It is there after a crash, it stays beside the words, and it is no part of them.
extension Director {
  func checkMarks(_ expect: (Bool, String) -> Void) async {
    func wait(_ s: Double = 0.1) async { try? await Task.sleep(for: .seconds(s)) }
    func until(_ s: Double, _ done: () -> Bool) async { let end = Date(timeIntervalSinceNow: s); while !done(), Date() < end { await wait(0.02) } }
    func saved() -> Session? { Store.read(app.root).first { $0.id == app.page.session?.id } }
    func picture(_ i: NSImage) -> Data? { i.tiffRepresentation }
    let core = app.core as! FakeCore, d = app.dictation, bar = app.bar, still = bar.still
    app.prefs.set(true, forKey: "primedMic"); app.prefs.set(true, forKey: "primedCall")
    app.callApp = "com.microsoft.teams2"; app.startMuted = false; app.show(nil); bar.still = false

    app.mark(); expect(!app.justMarked && !d.taken.contains(.mark), "nothing to mark, and the shortcut left to others, while nothing is recorded")
    FakeCore.mute = true
    await app.record(); app.mark(); expect(app.page.session?.marks == nil, "nor while a recording is starting")
    let r = core.latest!
    r.send(.started); await until(2) { app.mode == .live }; await wait(0.3)
    expect(d.taken == [.mark], "the shortcut is taken while a recording runs, also with dictation off")
    let calm = picture(bar.image)
    app.mark()
    let first = app.page.session?.marks ?? []
    expect(first.count == 1 && first[0] > 0.2 && first[0] < 2 && saved()?.marks == first, "one press marks the time, and it is on disk at once, before the first word")
    expect(app.justMarked && bar.flagged && picture(bar.image) != calm && bar.image.size.width <= 26 && app.card?.canBecomeKey == false && app.notice == nil, "the button, the menu bar and a card that takes no focus say so")
    app.mark(); expect(app.page.session?.marks == first, "a second press right away is the same moment")
    await wait(1.9); expect(!app.justMarked && !bar.flagged && picture(bar.image) == picture(Bar.draw(.live, 0)), "the sign goes by itself")
    r.send(.commit(.me, [Word(text: "Hi", start: 0, end: 0.4)])); await wait(1.4)
    expect(saved()?.me.count == 1 && saved()?.marks == first, "words that come later leave it alone")
    app.pause(); app.mark(); await until(3) { app.page.session?.pauses != nil && !app.pausing }
    let at = app.page.session!.pauses![0]
    expect(app.page.session?.marks == [first[0], at] && saved()?.marks == [first[0], at] && d.taken == [.mark], "a mark in a pause is the point of the pause, however early it was pressed")
    app.mark(); expect(app.page.session?.marks?.count == 2, "once")
    app.resume(); await until(3) { app.mode == .live }; await wait(1.2); app.mark()
    let all = app.page.session!.marks!
    expect(all.count == 3 && all[2] > at + 1 && all[2] < at + 3, "after it the marks count recorded time")
    let again = AppModel(core: core, root: app.root, prefs: app.prefs, isFake: true)
    expect(again.sessions.first { $0.id == app.page.session!.id }?.marks == all, "after a crash they are there")
    app.say("Sound lost.", priority: .urgent); app.mark(); expect(app.notice?.text == "Sound lost." && bar.alert, "a mark takes no message away"); app.dismissNotice()
    FakeCore.mute = false; await app.stop()
    expect(app.page.session?.marks?.count ?? 0 >= 3 && saved()?.marks == app.page.session?.marks && !d.taken.contains(.mark), "they stay with the finished recording, and the shortcut is free again")
    let kept = app.page.session?.marks; app.mark(); expect(app.page.session?.marks == kept, "which takes no new ones")
    app.callApp = nil; await app.record(); await until(3) { app.mode == .live }; app.mark(); expect(app.page.session?.kind == .dictation && app.page.session?.marks?.count == 1, "a recording of the microphone alone can be marked too \(app.mode) \(app.callApp ?? "-") \(String(describing: app.page.session?.marks)) \(app.notice?.text ?? "")"); await app.stop()

    // the shortcut
    expect(Shortcut.mark.label == "⌃⌥⌘M" && !Shortcut.mark.usedByMac && d.trouble[.mark] == nil, "its default is free")
    d.turn(true); d.change(.mark, .handsFree); expect(d.trouble[.mark] != nil && d.shortcuts[.mark] == .mark, "it must differ from those of dictation")
    let other = Shortcut(key: 40, mods: Shortcut.mark.mods); d.change(.mark, other); expect(d.shortcuts[.mark] == other && app.prefs.string(forKey: "markShortcut") == other.stored && d.taken == [.hold, .free], "it can be changed")
    d.change(.mark, .mark); app.prefs.removeObject(forKey: "markShortcut"); d.turn(false)

    // in the transcript
    func words(_ side: Speaker, _ n: Int, _ from: Double, fa: Bool = false) -> [Word] { (0..<n).map { Word(text: (fa ? "کلمه" : "word") + "\($0)" + ($0 % 12 == 11 ? "." : ""), start: from + Double($0) * 0.4, end: from + Double($0) * 0.4 + 0.3) } }
    var s = Session(kind: .call, lang: "en", langOthers: "fa", me: words(.me, 60, 0) + words(.me, 60, 60), others: words(.others, 60, 30, fa: true)); s.marks = [10, 40, 41.5, 200]
    s.files = RecordingFiles(me: URL(fileURLWithPath: "/tmp/earshot-no-sound.wav"), others: nil, duration: 90)
    let before = s.text
    let v = TranscriptScroll(player: Player()), page = Page(); v.text.page = page; page.session = s; v.text.still = true
    v.setFrameSize(NSSize(width: 760, height: 400)); v.layoutSubtreeIfNeeded(); v.show(s, partial: [:], live: false); v.layoutSubtreeIfNeeded()
    /// The word a flag stands beside.
    func beside(_ i: Int) -> CGFloat { let f = v.text.flagPlaces[i]; return f.midY }
    func line(_ word: String) -> CGFloat {
      let t = v.text, g = t.layoutManager!.glyphIndexForCharacter(at: (t.string as NSString).range(of: word).location)
      return t.layoutManager!.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).midY + t.textContainerOrigin.y
    }
    for width in [760.0, 480, 1200] {
      v.setFrameSize(NSSize(width: width, height: 400)); v.layoutSubtreeIfNeeded()
      let side = v.text.textContainerInset.width, f = v.text.flagPlaces
      expect(f.count == 4 && abs(beside(0) - line("word25")) < 16 && abs(beside(1) - line("کلمه25")) < 22 && f[0].maxX <= side && f[1].minX >= v.text.frame.width - side && f[0].minX >= 0 && f[1].maxX <= v.text.frame.width && !f[1].equalTo(f[2]) && f[3].maxY <= v.text.frame.height, "flags in the margin beside what was being said, right of Persian lines, at \(Int(width)) points")
    }
    expect(!v.text.string.contains("Marked") && s.text == before && s.export.contains("Marked: 0:10, 0:40, 0:41, 3:20\n\n"), "no part of the text or what is copied; an exported file names them in its head")
    expect(v.text.flagMenus.first == ["Play from Here", "Remove Mark"], "a flag offers to play and to remove it")
    v.text.goToMark(1); expect(page.flag == 10 && (v.text.string as NSString).substring(with: v.text.selectedRange()) == "word25", "next: the first mark, with the word selected")
    v.text.goToMark(1); v.text.goToMark(1); v.text.goToMark(1); expect(page.flag == 200, "and on to the last"); v.text.goToMark(1); expect(page.flag == 10, "and round"); v.text.goToMark(-1); expect(page.flag == 200, "and back")
    var asked = [(Double, Bool)](); page.setMark = { t, on in asked.append((t, on)) }
    v.text.removeMark(40); v.text.removeMark(77); expect(asked.count == 1 && asked[0] == (40, false), "removing asks for exactly that one")
    page.session = Session(kind: .file); expect(page.flag == nil, "another transcript starts without a chosen mark")
    // a mark while the words are still being guessed
    s = Session(kind: .call, lang: "en", me: words(.me, 30, 0)); s.marks = [14]; page.session = s
    let guess = words(.me, 60, 12.4).map { Word(text: "guess" + $0.text, start: $0.start, end: $0.end) }
    v.setFrameSize(NSSize(width: 760, height: 400)); v.show(s, partial: [.me: (guess, [])], live: true); v.layoutSubtreeIfNeeded()
    expect(abs(beside(0) - line("guessword4")) < 16, "beside words that are not final yet")
    s.me += guess; v.show(s, partial: [:], live: true); v.layoutSubtreeIfNeeded(); expect(abs(beside(0) - line("guessword4")) < 16, "and in the same place once they are")
    // long: ten hours, a hundred marks
    s = Session(kind: .call, lang: "en", me: words(.me, 90_000, 0)); s.marks = (0..<100).map { Double($0) * 350 + 7 }; page.session = s
    let began = Date(); v.show(s, partial: [:], live: false); v.layoutSubtreeIfNeeded(); let took = Date().timeIntervalSince(began)
    v.text.goToMark(-1); let y = v.contentView.bounds, f = v.text.flagPlaces[99]
    expect(took < 6 && y.intersects(f), String(format: "90000 words with 100 marks open in %.1f s, and the last mark is brought into view", took))
    // the open transcript, removed and put back
    let mine = app.sessions.first { ($0.marks?.count ?? 0) >= 3 }!; app.show(mine); await wait(0.6)
    if let t = window?.contentView?.words, let m = app.page.session?.marks {
      t.goToMark(1); t.removeMark(m[0]); await wait(0.3)
      expect(app.page.session?.marks == Array(m.dropFirst()) && saved()?.marks == Array(m.dropFirst()) && app.page.flag == nil && t.flagPlaces.count == m.count - 1, "removed from the open transcript, the disk and the margin")
      t.undoManager?.undo(); await wait(0.3); expect(saved()?.marks == m, "and Undo brings it back")
      for x in m { app.setMark(mine.id, x, false) }; expect(saved()?.marks == nil && app.sessions.contains { $0.id == mine.id && $0.marks == nil }, "without marks nothing is left in the file")
    } else { expect(false, "the open transcript for the marks") }
    let old = try? JSONDecoder().decode(Session.self, from: Data(#"{"id":"\#(UUID().uuidString)","at":0,"kind":"call","me":[],"others":[]}"#.utf8)), plain = String(data: (try? JSONEncoder().encode(Session(kind: .call))) ?? Data(), encoding: .utf8) ?? "marks"
    expect(old != nil && old?.marks == nil && old?.isPrivate == nil && !plain.contains("marks") && !plain.contains("isPrivate"), "a transcript from before opens unchanged, and one without marks is stored as before")

    bar.still = still; app.dismissNotice()
    for s in app.sessions { app.delete(s) }; app.dismissToast(); app.show(nil); app.callApp = nil
    for k in ["primedMic", "primedCall"] { app.prefs.removeObject(forKey: k) }
    try? FileManager.default.removeItem(at: app.root.appending(path: "Recordings"))
  }
}
