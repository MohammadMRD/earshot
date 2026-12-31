import SwiftUI
import EarshotCore

/// A call begins in another app and Earshot asks, with made-up calls. It never starts by itself.
extension Director {
  func checkCalls(_ expect: (Bool, String) -> Void) async {
    func wait(_ s: Double = 0.1) async { try? await Task.sleep(for: .seconds(s)) }
    func until(_ s: Double, _ done: () -> Bool) async { let end = Date(timeIntervalSinceNow: s); while !done(), Date() < end { await wait(0.02) } }
    let core = app.core as! FakeCore, bar = app.bar, d = app.dictation, seen = app.string.visible
    let zoom = AudioApp(bundleID: "us.zoom.xos", name: "Zoom", playing: true), chrome = AudioApp(bundleID: "com.google.Chrome", name: "Google Chrome", playing: true), face = AudioApp(bundleID: CallWatch.faceTime, name: "FaceTime", playing: true)
    func begin(_ a: AudioApp) async { FakeCore.ringing.insert(a.bundleID); FakeCore.calls?.event(.began(a)); await wait() }
    func end(_ a: AudioApp) async { FakeCore.ringing.remove(a.bundleID); FakeCore.calls?.event(.ended(AudioApp(bundleID: a.bundleID, name: a.name, playing: false))); await wait() }
    func act(_ name: String) { app.notice?.actions.first { $0.0 == name }?.1() }
    var asked: AudioApp? { app.notice?.call }
    app.string.visible = false; app.pointer = { NSPoint(x: -9999, y: -9999) }; app.startMuted = false; app.callApp = nil; app.show(nil)
    for k in ["primedMic", "primedCall"] { app.prefs.set(true, forKey: k) }

    expect(!app.offers && FakeCore.calls == nil, "calls: off at first, and nothing watches")
    app.offers = true; expect(FakeCore.calls != nil && app.prefs.bool(forKey: "offerCalls"), "switched on, Earshot watches")
    await begin(zoom)
    expect(asked == zoom && app.notice?.text == "Zoom is in a call. Record it?" && app.notice?.actions.map(\.0) == ["Record", "Not Now", "Never for This App"], "a call: the question and its three answers")
    expect(app.mode == .idle && FakeCore.running == 0 && !bar.alert && !bar.unread && bar.face == .idle && app.card?.canBecomeKey == false && (app.card?.frame.width ?? 0) > 300, "on a card without focus; nothing is recorded, and no amber sign")
    act("Not Now"); await wait(0.4)
    expect(app.notice == nil && app.calls == [zoom], "Not Now: the question goes, the menu bar keeps the call")
    await end(zoom); expect(app.calls.isEmpty, "until it ends")
    await begin(zoom); app.closeNotice(); await wait(0.4); expect(app.notice == nil && app.calls == [zoom], "the X means the same"); await end(zoom)
    await begin(chrome); expect(app.notice?.text == "Google Chrome may be in a call. Record it?", "a browser may be in a call")
    await end(chrome); expect(app.notice == nil && app.calls.isEmpty, "the end of the call takes the question away at once")
    // the time
    app.offerTime = 1
    await begin(zoom); await wait(1.7); expect(app.notice == nil && app.calls == [zoom], "after its time it counts as Not Now"); await end(zoom)
    await begin(zoom); app.pointer = { [weak app] in app?.card.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? .zero }; await wait(1.8)
    expect(asked == zoom, "it stays while the pointer is on it"); app.pointer = { NSPoint(x: -9999, y: -9999) }
    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil); await wait(1.8)
    expect(asked == zoom, "and while a menu is open"); NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nil)
    await wait(1.7); expect(app.notice == nil, "and then goes"); await end(zoom); app.offerTime = 30
    // the language, without opening the menu
    await begin(zoom); let lang = app.lang; app.lang = "fa"; await wait(0.4)
    expect(asked == zoom && app.mode == .idle && app.prefs.string(forKey: "lang") == "fa" && app.installed.flatMap(\.langs).contains("fa"), "choosing a language starts nothing and leaves the question")
    // Record, and all that a recording can do
    act("Record"); await until(3) { app.mode == .live }
    let r = core.latest!
    expect(app.mode == .live && app.callApp == zoom.bundleID && app.page.session?.kind == .call && FakeCore.asked.lang == "fa" && FakeCore.asked.source == .call(apps: [zoom.bundleID]), "Record records this app's call, in that language")
    app.toggleMic(); expect(r.muted, "mute works in it"); app.toggleMic()
    app.mark(); expect(app.page.session?.marks?.count == 1, "marks too"); app.pause(); await until(3) { !app.pausing && app.page.session?.files != nil }; expect(app.mode == .paused && r.paused, "and pause")
    app.resume(); await until(3) { app.mode == .live }
    await begin(chrome); expect(app.notice == nil && !app.calls.contains(chrome), "no question while something is recorded")
    app.lang = lang; await app.stop(); await wait(0.5); expect(app.notice == nil && app.calls == [zoom], "nor afterwards about a call that began meanwhile")
    await end(chrome); await end(zoom)
    // too late
    await begin(zoom); FakeCore.ringing = []; act("Record"); await wait(0.8)
    expect(app.mode == .idle && FakeCore.running == 0 && asked == nil && app.notice?.text == "The call in Zoom is over, so nothing is recorded." && app.calls.isEmpty, "Record after the app has quit starts nothing and says why"); app.dismissNotice()
    app.recordCall(zoom); await wait(0.5); expect(app.mode == .idle && app.notice != nil, "nor from an old menu"); app.dismissNotice()
    app.prefs.removeObject(forKey: "primedCall"); await begin(zoom); var opened = 0; let show = app.showWindow; app.showWindow = { opened += 1 }
    act("Record"); await wait(0.3); expect(app.panel == .primer(call: true) && opened == 1 && app.mode == .idle, "before the first call the window explains what macOS will ask")
    await end(zoom); app.primed(call: true); await wait(0.8); expect(app.mode == .idle && FakeCore.running == 0 && app.notice?.text.contains("is over") == true, "and if the call ends meanwhile, nothing starts"); app.dismissNotice()
    app.prefs.removeObject(forKey: "primedCall"); await begin(zoom); act("Record"); await wait(0.3); app.primed(call: true); await until(3) { app.mode == .live }; expect(app.mode == .live, "otherwise it does"); await app.stop(); await end(zoom); app.showWindow = show
    // FaceTime
    await begin(face); expect(app.notice?.text == "FaceTime is in a call. Record it?\nAll sound on your Mac will be recorded.", "FaceTime: all sound, and the question says so")
    act("Record"); await until(3) { app.mode == .live }; expect(app.callApp == "" && app.page.session?.app == "all apps" && FakeCore.asked.source == .call(apps: []), "and so it is recorded"); await app.stop(); await end(face)
    app.startMuted = true; await begin(zoom); act("Record"); await until(3) { app.mode == .live }; expect(app.muted && core.latest?.muted == true, "“start muted” stays as it is"); await app.stop(); app.startMuted = false; await end(zoom)
    // other messages
    app.say("Sound lost.", priority: .urgent); await begin(zoom); await wait(0.5); expect(app.notice?.text == "Sound lost.", "a warning is never replaced")
    app.closeNotice(); await wait(0.5); expect(asked == zoom, "after it the question comes")
    app.say("A download failed.", bad: true); expect(app.notice?.bad == true && asked == nil, "a new warning goes first"); app.dismissNotice(); await wait(0.5); expect(asked == zoom, "and the question comes back")
    app.say("Just so you know."); app.say("Just so you know."); expect(asked == zoom, "a plain message waits"); act("Not Now"); expect(app.notice?.text == "Just so you know.", "and is not lost"); app.dismissNotice(); expect(app.notice == nil, "nor shown twice when it was said twice"); app.say("Just so you know."); await end(zoom)
    await begin(zoom); expect(asked == zoom, "a plain message already there makes room"); await end(zoom); expect(app.notice?.text == "Just so you know.", "and comes back"); app.dismissNotice()
    // two calls
    await begin(zoom); await begin(chrome); await wait(0.4); expect(asked == chrome && app.calls == [zoom, chrome], "two calls: the newer one is asked about, both are in the menu")
    act("Not Now"); await wait(0.5); expect(app.notice == nil, "the older one not again"); app.recordCall(zoom); await until(3) { app.mode == .live }; expect(app.callApp == zoom.bundleID, "but the menu records it"); await app.stop()
    expect(app.calls == [zoom, chrome], "and has it again while the call goes on"); await end(zoom); await end(chrome)
    // something else is going on
    let old = (d.keyIsDown, d.front, d.spot, d.insert); d.keyIsDown = { _ in true }; d.front = { 42 }; d.spot = { _ in nil }; d.insert = { _, _, _ in .inserted }
    d.turn(true); d.press(); await wait(1); await begin(zoom); await wait(0.4); expect(app.notice == nil && d.busy, "no question during a dictation"); d.release(); await d.wrapUp(); await wait(0.5); expect(asked == zoom, "but after it, if the call goes on")
    app.say("Once."); d.press(); await wait(1); expect(d.busy && asked == nil && app.notice?.text == "Once." && app.calls == [zoom], "a question already up makes room for a dictation")
    d.release(); await d.wrapUp(); await wait(0.5); expect(asked == zoom, "and is back after it")
    d.press(); await wait(0.6); await end(zoom); d.release(); await d.wrapUp(); await wait(0.5); expect(asked == nil && app.notice?.text == "Once.", "unless the call has ended"); app.dismissNotice()
    d.close(); d.turn(false); (d.keyIsDown, d.front, d.spot, d.insert) = old
    app.transcribe(URL(fileURLWithPath: "/tmp/example.wav")); await wait(0.2); await begin(zoom); expect(app.mode == .file && app.notice == nil, "nor while a file is read"); await end(zoom); app.press(); await until(3) { app.mode == .idle }; await wait(0.4); expect(asked == nil, "nor after it when the call is over"); app.dismissToast()
    await begin(zoom); app.callApp = chrome.bundleID; await app.record(); expect(asked == nil && app.mode != .idle, "a recording started otherwise takes the question away"); await app.stop(); await wait(0.5); expect(app.notice == nil, "for good"); await end(zoom)
    for p in app.installed { app.remove(p.file) }; await until(3) { !app.ready }; await begin(zoom); await wait(0.4); expect(!app.ready && app.notice == nil, "no question without a language to write in"); await end(zoom)
    for f in ["en-ru-uk.tzf", "fa.tzf"] { app.install(f) }; for f in ["en-ru-uk.tzf", "fa.tzf"] { await app.installs[f]?.task?.value }; app.dismissToast()
    // never, and off
    await begin(zoom); act("Never for This App"); await wait(0.4); expect(app.notice == nil && app.calls.isEmpty && app.never == [zoom.bundleID: "Zoom"], "Never: not in the menu either"); await end(zoom)
    await begin(zoom); expect(app.notice == nil && app.calls.isEmpty, "nor at the next call"); await end(zoom)
    let again = AppModel(core: core, root: app.root, prefs: app.prefs, isFake: true); expect(again.never == [zoom.bundleID: "Zoom"] && again.offers, "both choices are remembered")
    app.askAgain(zoom.bundleID); await begin(zoom); expect(asked == zoom, "Ask again")
    app.offers = false; expect(FakeCore.calls == nil && app.notice == nil && app.calls.isEmpty, "switched off: nothing watches any more, and the question is gone")
    // the hint
    app.prefs.removeObject(forKey: "offerHint"); app.callApp = nil; await app.record(); await until(3) { app.mode == .live }; await app.stop(); expect(app.notice == nil, "no hint after a recording of the microphone")
    app.callApp = zoom.bundleID; await app.record(); await until(3) { app.mode == .live }; await app.stop(); expect(app.notice?.text == "Earshot can ask when a call starts." && app.notice?.actions.map(\.0) == ["Turn On"], "a hint after the first call")
    act("Turn On"); expect(app.offers && FakeCore.calls != nil && app.notice == nil, "which can switch it on")
    app.offers = false; await app.record(); await until(3) { app.mode == .live }; await app.stop(); expect(app.notice == nil, "and comes once")

    FakeCore.ringing = []; app.string.visible = seen; app.pointer = { NSEvent.mouseLocation }; app.callApp = nil; app.dismissNotice()
    for s in app.sessions { app.delete(s) }; app.dismissToast(); app.show(nil)
    for k in ["primedMic", "primedCall", "offerCalls", "neverOffer"] { app.prefs.removeObject(forKey: k) }
    try? FileManager.default.removeItem(at: app.root.appending(path: "Recordings"))
  }
}
