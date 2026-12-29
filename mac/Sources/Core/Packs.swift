import Foundation
import CryptoKit
import CTinyASR

typealias Emit = @Sendable (CoreEvent) -> Void
let fm = FileManager.default

struct Catalog: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let file: String, name: String, langs: [String], bytes: Int, sha256: String
    }
    let models: [Entry], base: URL
}

final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (Int, Int) -> Void
    let size: Int
    let destination: URL
    private let lock = NSLock()
    private var completion: CheckedContinuation<Void, Error>?, ended: Result<Void, Error>?
    private var result: Result<Void, Error> = .failure(CoreError.offline)
    init(_ size: Int, destination: URL, _ report: @escaping @Sendable (Int, Int) -> Void) {
        self.size = size; self.destination = destination; self.report = report
    }
    func fetch(_ url: URL) async throws {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        let task = session.downloadTask(with: url)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // Cancelled at once, the task may have ended already.
                let ended = lock.withLock { if self.ended == nil { completion = continuation }; return self.ended }
                if let ended { continuation.resume(with: ended) } else { task.resume() }
            }
        } onCancel: { task.cancel() }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        result = Result {
            guard let http = downloadTask.response as? HTTPURLResponse else { throw CoreError.offline }
            guard (200..<300).contains(http.statusCode) else { throw CoreError.http(http.statusCode) }
            try fm.moveItem(at: location, to: destination)
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let tooLong = task.countOfBytesReceived > size
        let end = tooLong ? .failure(CoreError.integrity) : error.map { .failure($0) } ?? result
        let waiting = lock.withLock { ended = end; defer { completion = nil }; return completion }
        waiting?.resume(with: end)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > size { return downloadTask.cancel(byProducingResumeData: { _ in }) }  // not our file: stop before it fills the disk
        report(Int(totalBytesWritten), size)
    }
}

struct Store: Sendable {
    let root: URL, resources: URL
    let catalog: Catalog
    var recordings: URL { root.appendingPathComponent("Recordings") }
    var folder: URL { root.appendingPathComponent("Packs") }
    func path(_ file: String) -> URL { folder.appendingPathComponent(file) }
    init(root: URL, resources: URL) {
        self.root = root
        self.resources = resources
        catalog = (try? JSONDecoder().decode(Catalog.self, from: Data(contentsOf: resources.appendingPathComponent("packs.json"))))
            ?? Catalog(models: [], base: resources)
    }
    var installed: [Catalog.Entry] { catalog.models.filter { fm.fileExists(atPath: path($0.file).path) } }
    func entry(_ file: String) throws -> Catalog.Entry {
        guard let item = catalog.models.first(where: { $0.file == file }) else { throw CoreError.noPack }
        return item
    }
    /// Small choices to remember: the last language heard, and which variant of a language the user picked.
    func saved(_ key: String) -> String? { try? String(contentsOf: root.appendingPathComponent(key), encoding: .utf8) }
    func save(_ key: String, _ value: String) { try? value.write(to: root.appendingPathComponent(key), atomically: true, encoding: .utf8) }
    /// The code this pack uses for a language: exact, else the variant picked before, else its first.
    func variant(_ pack: Catalog.Entry, _ lang: String) -> String? {
        let tag = ["nn": "no-Nynorsk", "nb": "no", "kmr": "ku-Kurmanji", "ckb": "ku-Sorani"][lang] ?? lang
        if pack.langs.contains(tag) { return tag }
        let all = pack.langs.filter { base($0) == tag }
        return saved("variant-" + tag).flatMap { all.contains($0) ? $0 : nil } ?? all.first
    }
    /// The first of the user's languages that one of these packs has.
    func preferred(_ packs: [Catalog.Entry]) -> (pack: Catalog.Entry, lang: String)? {
        for locale in Locale.preferredLanguages {
            for pack in packs { if let lang = variant(pack, base(locale)) { return (pack, lang) } }
        }
        return packs.first.map { ($0, $0.langs[0]) }
    }
    func install(_ file: String, progress: @escaping @Sendable (Int, Int) -> Void) async throws {
        let item = try entry(file)
        if fm.fileExists(atPath: path(file).path) { progress(item.bytes, item.bytes); return }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // Parts left by a crash. Younger ones may belong to a download in progress.
        for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where old.pathExtension == "part" {
            if let date = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < Date(timeIntervalSinceNow: -86400) { try? fm.removeItem(at: old) }
        }
        let url = folder.appendingPathComponent(UUID().uuidString + ".part")
        let delegate = DownloadProgress(item.bytes, destination: url, progress)
        defer { try? fm.removeItem(at: url) }
        do {
            try await delegate.fetch(catalog.base.appendingPathComponent(file + ".gz"))
            try unpack(url, item)
            progress(item.bytes, item.bytes)
        } catch { throw mapError(error) }
    }
    func unpack(_ url: URL, _ item: Catalog.Entry) throws {
        try Task.checkCancellation()
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256(), size = 0
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            size += chunk.count
            hash.update(data: chunk)
        }
        guard size == item.bytes, hash.finalize().map({ String(format: "%02x", $0) }).joined() == item.sha256 else { throw CoreError.integrity }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(UUID().uuidString + ".part")
        defer { try? fm.removeItem(at: staging) }
        guard fm.createFile(atPath: staging.path, contents: nil), let gz = gzopen(url.path, "rb") else { throw CoreError.integrity }
        defer { gzclose(gz) }
        let output = try FileHandle(forWritingTo: staging)
        defer { try? output.close() }
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            try Task.checkCancellation()
            let n = gzread(gz, &buffer, UInt32(buffer.count))
            guard n >= 0 else { throw CoreError.integrity }
            if n == 0 { break }
            try output.write(contentsOf: buffer.prefix(Int(n)))
        }
        try output.synchronize()
        try Task.checkCancellation()
        guard rename(staging.path, path(item.file).path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

func base(_ lang: String) -> String { lang.split(separator: "-").first.map(String.init) ?? lang }

func mapError(_ error: Error) -> CoreError {
    if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return CoreError.aborted }
    if let error = error as? CoreError { return error }
    let ns = error as NSError
    if (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC)) ||
       (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError) ||
       (error as? URLError)?.code == .cannotWriteToFile { return .diskFull }
    if error is URLError { return .offline }
    return .engine(error is DeviceError ? "\(error)" : error.localizedDescription)
}
