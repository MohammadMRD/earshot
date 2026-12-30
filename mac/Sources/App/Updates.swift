import SwiftUI

struct Release: Sendable {
  let version: String, download: URL, page: URL?, notes: String
  static let limit = 512 * 1024
  static let root = "https://github.com/MohammadMRD/earshot/releases/"

  static func numbers(_ version: String) -> [Int]? {
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.count <= 9 && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
    return parts.compactMap { Int($0) }
  }
  static func newer(_ a: String, than b: String) -> Bool {
    guard let x = numbers(a), let y = numbers(b) else { return false }
    return y.lexicographicallyPrecedes(x)
  }
  static func latest(_ data: Data) throws -> Release? {
    guard data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
    struct Asset: Decodable { let name: String, browser_download_url: String }
    struct Item: Decodable {
      let draft: Bool, tag_name: String, assets: [Asset]
      let html_url: String?, body: String?
    }
    func link(_ raw: String?, download: Bool) -> URL? {
      let prefix = root + (download ? "download/" : "")
      guard let raw, raw.count <= 2048, raw.hasPrefix(prefix), raw.count > prefix.count,
            let url = URL(string: raw, encodingInvalidCharacters: false),
            let decoded = url.path.removingPercentEncoding, !decoded.contains("\\"),
            !decoded.split(separator: "/").contains(".."), url.standardized.absoluteString.hasPrefix(prefix),
            !download || url.pathExtension.lowercased() == "dmg" else { return nil }
      return url
    }
    let items = try JSONDecoder().decode([Item].self, from: data)
    var best: Release?
    for item in items.prefix(10) where !item.draft && item.tag_name.first == "v" {
      let version = String(item.tag_name.dropFirst())
      guard numbers(version) != nil, best.map({ newer(version, than: $0.version) }) ?? true,
            let file = item.assets.lazy.filter({ $0.name.lowercased().hasSuffix(".dmg") })
              .compactMap({ link($0.browser_download_url, download: true) }).first else { continue }
      let lines = (item.body ?? "").prefix(500).split(whereSeparator: \.isNewline).prefix(3)
      best = Release(version: version, download: file, page: link(item.html_url, download: false), notes: lines.joined(separator: "\n"))
    }
    return best
  }

  private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
  }
  static func fetch() async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCache = nil; config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 20
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: URL(string: "https://api.github.com/repos/MohammadMRD/earshot/releases?per_page=10")!)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Earshot", forHTTPHeaderField: "User-Agent")
    let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
    var data = Data()
    for try await byte in bytes {
      guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
      data.append(byte)
    }
    return data
  }
}

@MainActor final class Updates: ObservableObject {
  private unowned let app: AppModel
  let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
  @Published var daily: Bool { didSet {
    app.prefs.set(!daily, forKey: "skipUpdates")
    if !daily { interrupt() }
    schedule()
  } }
  @Published private(set) var status = ""
  @Published private(set) var notes = ""
  @Published private(set) var checking = false
  private var release: Release?
  var fetch: () async throws -> Data
  var now: () -> Date = Date.init
  private var wake: Task<Void, Never>?, request: Task<Void, Never>?
  private var remaining: Double { ((app.prefs.object(forKey: "lastUpdateCheck") as? Date)?.timeIntervalSince(now()) ?? -86400) + 86400 }
  private var busy: Bool { app.mode != .idle || app.dictation.busy || app.bar.dictating }

  init(_ app: AppModel) {
    self.app = app; daily = !app.prefs.bool(forKey: "skipUpdates")
    fetch = Release.fetch
    if app.isFake { fetch = { throw URLError(.notConnectedToInternet) } }
  }
  func schedule() {
    wake?.cancel(); wake = nil
    guard !app.isFake, daily else { return }
    let delay = max(8, min(86400, remaining))
    wake = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, let self else { return }
      if self.busy { return self.schedule() }
      await self.check(manual: false)
    }
  }
  func interrupt() {
    request?.cancel()
    wake?.cancel(); wake = nil
  }
  func check(manual: Bool) async {
    guard !checking, manual || daily && remaining <= 0 else { return }
    guard !busy else {
      if manual { status = "Finish recording, dictation or transcription first." }
      return
    }
    checking = true; status = ""; notes = ""; release = nil
    app.prefs.set(now(), forKey: "lastUpdateCheck")
    let task = Task {
      defer { checking = false; request = nil; schedule() }
      do {
        let data = try await fetch()
        try Task.checkCancellation()
        let found = try await Task.detached(priority: .utility) { try Release.latest(data) }.value
        guard !Task.isCancelled, !busy else { return }
        guard let found, Release.newer(found.version, than: installed) else {
          status = "You have the newest version"; return
        }
        let hidden = app.prefs.string(forKey: "laterVersion") ?? "0.0.0"
        guard Release.newer(found.version, than: hidden) else {
          status = "You chose Later for this version."; return
        }
        release = found; notes = found.notes
        status = "Earshot \(found.version) is available."
        offer()
      } catch {
        if manual, !Task.isCancelled {
          status = (error as? URLError)?.code == .notConnectedToInternet ? "No internet connection." :
            error is DecodingError ? "GitHub returned an unreadable version list." : "Could not check GitHub. Try again later."
        }
      }
    }
    request = task
    await task.value
  }
  func offer() {
    guard let release, !busy, app.notice == nil else { return }
    self.release = nil
    var actions: [(String, @MainActor () -> Void)] = [("Download", { NSWorkspace.shared.open(release.download) })]
    if let page = release.page { actions.append(("What's new", { NSWorkspace.shared.open(page) })) }
    actions.append(("Later", { [weak self] in
      self?.app.prefs.set(release.version, forKey: "laterVersion")
      self?.notes = ""; self?.status = "You chose Later for this version."
    }))
    if app.panel == .about { app.open(nil) }
    app.say("Earshot \(release.version) is available.", update: true, actions)
  }
}
