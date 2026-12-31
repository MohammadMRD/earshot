import AppKit
import Carbon.HIToolbox
import EarshotCore

struct Around: Hashable {
  let cursor: Int, before: String, selected: String, after: Character?
  func matches(_ other: Around) -> Bool {
    cursor == other.cursor && before.utf16.elementsEqual(other.before.utf16) && selected.utf16.elementsEqual(other.selected.utf16) && after == other.after
  }
}

protocol Spot: AnyObject {
  var timedOut: Bool { get }
  func around(_ count: Int) -> Around?
  /// The same field of the same app.
  func same(_ other: Spot) -> Bool
  func write(_ delete: Int, _ text: String, seen: Around) -> Bool
}

/// Only remove letters we wrote and found again. After typing or moving the cursor,
/// leave earlier words alone and continue at the new place once typing pauses.
final class LiveText {
  private let spot: Spot, now: () -> Double
  private var written = "", lead = "", original = ""
  private var taken = ""  // the selection the first words replaced
  private var start = 0, changed = 0, end = 0.0, left = 0.0
  private var sure = false, lost = false, slow = false
  private var begun: Int?, seen: Int?, since = 0.0
  private let check = 32
  private(set) var active = false
  var readable: Bool { begun != nil }
  /// Something was selected when this field was first read.
  var selects: Bool { !original.isEmpty }
  var stopped: Bool { slow || spot.timedOut || lost }
  var pending: Bool { !stopped && !written.isEmpty && !sure }

  init(_ spot: Spot, now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
    self.spot = spot; self.now = now
    if let a = read(check) { begun = a.hashValue; start = a.cursor; original = a.selected }
  }

  private func read(_ count: Int) -> Around? {
    guard !stopped else { return nil }
    let asked = now(), a = spot.around(count)
    if now() - asked > 0.5 { slow = true; return nil }
    return a
  }
  private func holds(_ a: Around, _ n: Int) -> Bool {
    let tail = written.utf16.suffix(n)
    return a.cursor == start + written.utf16.count && a.selected.isEmpty && a.before.utf16.suffix(tail.count).elementsEqual(tail)
  }
  func here() -> Bool {
    let n = max(check, changed + 8)
    guard let a = read(n) else { return false }
    if written.isEmpty { return !active && a.hashValue == begun }
    if holds(a, n) { sure = true; return true }
    return false
  }
  func settled() -> Bool { active && !stopped && (written.isEmpty || here()) }

  @discardableResult func show(_ words: [Word], last: Bool = false) -> Bool {
    guard readable, !stopped else { return false }
    // A later guess may split the same sound into different words.
    func rest() -> [Word] {
      left == 0 ? words : Array(words.drop { isBreak($0) || ($0.start + $0.end) / 2 <= left })
    }
    var remaining = rest(), text = Insertion.oneLine(remaining, trailing: false)
    let next = lead + text
    if !last && (text.isEmpty || sure && seen == nil && (written.utf16.elementsEqual(next.utf16) || written.utf16.elementsEqual((next + " ").utf16))) { return true }
    let need = max(check, changed + 8, written.utf16.count - common(next) + 8)
    guard let a = read(need) else { return false }
    if !active {
      if !a.selected.isEmpty && (a.cursor != start || !a.selected.utf16.elementsEqual(original.utf16)) { return false }
      original = a.selected; start = a.cursor
    } else if !written.isEmpty && holds(a, need) { sure = true; seen = nil }
    else {
      if a.hashValue != seen { seen = a.hashValue; since = now() }
      if !last && now() - since < 1.5 { return true }
      if !a.selected.isEmpty { return false }
      if !written.isEmpty {
        // If typing moved the cursor before verification, look at the original position.
        if !sure {
          let gap = a.cursor - start - written.utf16.count, tail = written.utf16.suffix(max(check, changed))
          guard gap >= 0, gap <= 3 * need, let nearby = read(gap + tail.count), nearby.cursor == a.cursor,
                nearby.before.utf16.dropLast(gap).suffix(tail.count).elementsEqual(tail) else { lost = true; return false }
        }
        left = end
      }
      written = ""; original = ""; start = a.cursor; changed = 0
      lead = a.before.last?.isWhitespace == false ? " " : ""
      remaining = rest(); text = Insertion.oneLine(remaining, trailing: false)
      if text.isEmpty { return true }
    }
    if text.isEmpty { return written.isEmpty || replace(original, a) }
    if let c = a.after {
      if !c.isWhitespace && !".,;:!?…،؛؟。！？、)]}»”’".contains(c) { text += " " }
    } else if last { text += " " }
    guard replace(lead + text, a) else { return false }
    if let word = remaining.last(where: { !isBreak($0) }) { end = word.end }
    return true
  }

  /// Takes the words out again. Returns the selection they replaced if it is not back: see `missing`.
  @discardableResult func undo() -> String? {
    let n = written.utf16.count
    if n > 0, let a = read(n), holds(a, n) { _ = replace(original, a) }
    return missing()
  }
  /// The selection the first words replaced, unless the field shows it in its place again. That a write was accepted
  /// proves nothing: some editors accept it and change nothing. Also when the field is slow or gone, or somebody typed there.
  func missing() -> String? {
    if taken.isEmpty { return nil }
    let n = taken.utf16.count
    guard original == taken, written == taken, let a = read(max(check, n)), holds(a, n) else { return taken }
    return nil
  }
  // Compare whole letters, including combining marks and joiners. AX counts UTF-16 units.
  private func common(_ next: String) -> Int {
    var n = 0
    for (a, b) in zip(written, next) {
      guard a == b, a.utf16.elementsEqual(b.utf16) else { break }
      n += a.utf16.count
    }
    return n
  }
  private func replace(_ next: String, _ a: Around) -> Bool {
    let same = common(next)
    if same == written.utf16.count && same == next.utf16.count { return true }
    if !active { taken = original }
    active = true
    let asked = now()
    guard spot.write(written.utf16.count - same, String(decoding: next.utf16.dropFirst(same), as: UTF16.self), seen: a) else { lost = true; return false }
    slow = now() - asked > 0.5
    changed = next.utf16.count - same
    written = next; sure = false
    return true
  }
}

/// One per dictation. Accessibility messages can block, so keep them off the main thread.
actor LiveWriter {
  typealias Find = @Sendable (pid_t) throws -> Spot?
  private var live: LiveText?, field: Spot?, stopped = false, free = false
  /// Words are in the field.
  var began: Bool { live?.active == true }
  /// The field the words would have gone to had a selection that is not ours to replace.
  private(set) var foreign = false

  /// At the press: the field that has the keyboard, and what is selected in it. Only that selection may be replaced.
  /// `free`: hands-free, where people press first and then click into the field they mean.
  func bind(_ pid: pid_t?, find: Find, free: Bool) {
    self.free = free
    guard let pid, !stopped, let found = try? find(pid) else { return }
    let bound = LiveText(found)
    stopped = bound.stopped
    if bound.readable { live = bound; field = found }
  }
  /// `pid`: the app in front. Until the first word is in, it decides where the words go; after that the field stays.
  func show(_ words: [Word], in pid: pid_t?, find: Find, last: Bool = false) async -> Bool {
    guard !stopped, !words.isEmpty else { return false }
    if live?.active != true {
      guard let pid, let now = try? find(pid) else { return false }
      if field.map(now.same) != true {
        // Another field than at the press. Held, the words belong to the field of the press and nowhere else.
        // Hands-free, or when no field had the keyboard then, they go where the keyboard is, but never over a selection.
        guard free || field == nil else { return false }
        let other = LiveText(now)
        guard other.readable else { return false }
        foreign = other.selects
        if foreign { return false }
        live = other; field = now
      }
    }
    guard let live else { return false }
    if last { await waitForWrite() }
    return live.show(words, last: last)
  }

  /// Some editors acknowledge the change before their accessible text catches up.
  private func waitForWrite() async {
    guard let live, live.pending else { return }
    let until = ContinuousClock.now + .milliseconds(300)
    while ContinuousClock.now < until {
      if live.here() || live.stopped { return }
      try? await Task.sleep(for: .milliseconds(50))
    }
  }
  func undo() async -> String? {
    await waitForWrite()
    defer { live = nil }
    guard let live else { return nil }
    var lost = live.undo()
    // some editors show the change a moment later
    let until = ContinuousClock.now + .milliseconds(300)
    while lost != nil, !live.stopped, ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(50)); lost = live.missing() }
    return lost
  }
  enum Result { case placed, copy, paste }
  func settle(_ shown: Bool) async -> Result {
    guard let live else { return foreign ? .copy : .paste }
    await waitForWrite()
    if shown && live.settled() { return .placed }
    return .copy
  }
}

/// One element for the entire dictation, even if its app goes into the background.
final class AXSpot: Spot {
  private struct Timeout: Error {}
  private let element: AXUIElement
  private(set) var timedOut = false
  private var size: Int?
  private var deadline = ContinuousClock.now + .milliseconds(500)
  // Limit a series of slow replies too. Never start another message after the budget expires.
  private var ready: Bool {
    if ContinuousClock.now >= deadline { timedOut = true }
    return !timedOut
  }
  private init(_ element: AXUIElement) {
    self.element = element
    AXUIElementSetMessagingTimeout(element, 0.25)
  }
  private func ok(_ error: AXError) -> Bool {
    if error == .cannotComplete { timedOut = true }
    return error == .success
  }
  private func get(_ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard ready, ok(AXUIElementCopyAttributeValue(element, name as CFString, &value)) else { return nil }
    return value
  }
  private func editable(_ name: String) -> Bool {
    var yes = DarwinBoolean(false)
    return ready && ok(AXUIElementIsAttributeSettable(element, name as CFString, &yes)) && yes.boolValue
  }
  private var safe: Bool {
    !timedOut && AXIsProcessTrusted() && !IsSecureEventInputEnabled() && get(kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole && !timedOut
  }
  static func focused(_ pid: pid_t) throws -> Spot? {
    guard pid != getpid(), AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
    let app = AXSpot(AXUIElementCreateApplication(pid))
    let value = app.get(kAXFocusedUIElementAttribute)
    if !app.ready { throw Timeout() }
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    let field = AXSpot(value as! AXUIElement)
    field.deadline = app.deadline
    var owner: pid_t = 0
    guard AXUIElementGetPid(field.element, &owner) == .success, owner == pid else { return nil }
    let suitable = field.safe && [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(field.get(kAXRoleAttribute) as? String ?? "")
      && field.editable(kAXSelectedTextAttribute) && field.editable(kAXSelectedTextRangeAttribute)
    if !field.ready { throw Timeout() }
    return suitable ? field : nil
  }
  private func range() -> CFRange? {
    var r = CFRange()
    guard let v = get(kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID(),
          AXValueGetValue(v as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0, r.location < Int.max - r.length else { return nil }
    return r
  }
  private func encoded(_ r: CFRange) -> AXValue {
    var r = r
    return AXValueCreate(.cfRange, &r)!
  }
  private func read(_ r: CFRange, minimum: Int) -> NSString? {
    var v: CFTypeRef?
    if ready, ok(AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, encoded(r), &v)),
       let s = v as? NSString, (minimum...r.length).contains(s.length) { return s }
    guard let s = get(kAXValueAttribute) as? NSString, s.length >= r.location + minimum else { return nil }
    size = s.length
    return s.substring(with: NSRange(location: r.location, length: min(r.length, s.length - r.location))) as NSString
  }
  func same(_ other: Spot) -> Bool { (other as? AXSpot).map { CFEqual(element, $0.element) } ?? false }
  func around(_ count: Int) -> Around? {
    deadline = .now + .milliseconds(500)
    return snapshot(count)
  }
  private func snapshot(_ count: Int) -> Around? {
    guard safe, let r = range() else { return nil }
    let n = min(count, r.location), end = r.location + r.length
    size = (get(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
    if let size, size < end { return nil }
    let length = n + r.length + (size == end ? 0 : 1)
    guard let s = read(CFRange(location: r.location - n, length: length), minimum: size == nil ? n + r.length : length) else { return nil }
    return Around(cursor: r.location, before: s.substring(to: n), selected: s.substring(with: NSRange(location: n, length: r.length)), after: s.substring(from: n + r.length).first)
  }
  private func select(_ start: Int, _ length: Int) -> Bool {
    ready && ok(AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, encoded(CFRange(location: start, length: length))))
  }
  func write(_ delete: Int, _ text: String, seen: Around) -> Bool {
    let n = seen.before.utf16.count
    guard seen.cursor >= delete, n >= delete, let current = snapshot(n), current.matches(seen) else { return false }
    let r = CFRange(location: seen.cursor, length: seen.selected.utf16.count), start = r.location - delete
    if delete > 0 {
      let before = seen.before as NSString
      let expected = Around(cursor: start, before: before.substring(to: n - delete),
                            selected: before.substring(from: n - delete) + seen.selected, after: seen.after)
      guard select(start, delete + r.length), let selected = snapshot(n - delete), selected.matches(expected) else { return false }
    }
    guard let selected = range(), selected.location == start, selected.length == delete + r.length else { return false }
    guard ready, ok(AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)) else {
      if delete > 0 { _ = select(r.location, r.length) }
      return timedOut  // delivery unknown: never paste a second copy
    }
    // A stale field may still contain the original selection. Do not move its cursor
    // into unrelated text before the replacement has been applied.
    if let size, let current = get(kAXNumberOfCharactersAttribute) as? NSNumber,
       current.intValue != size - delete - r.length + text.utf16.count { return true }
    _ = select(start + text.utf16.count, 0)
    return true
  }
}
