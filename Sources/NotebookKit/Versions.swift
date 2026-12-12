import CryptoKit
import Foundation

/// Earlier states of a notebook, kept as copies of its file, to go back to after a change that was a mistake.
/// A copy is made of what is on disk before it is saved over, at most one every ten minutes.
public enum Versions {
    public struct Version: Identifiable, Hashable, Sendable {
        public let url: URL
        public let date: Date
        public var id: URL { url }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var place: URL?

    /// Where the copies are kept. Nothing is kept until this is set, so that tests leave nothing behind.
    public static var folder: URL? {
        get { lock.withLock { place } }
        set { lock.withLock { place = newValue } }
    }

    /// Between two kept copies of the same notebook.
    public static let interval: TimeInterval = 600
    public static let most = 40

    /// The folder for one notebook, named after where the notebook is.
    static func folder(for url: URL) -> URL? {
        guard let folder else { return nil }
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
        return folder.appendingPathComponent(digest.prefix(12).map { String(format: "%02x", $0) }.joined(), isDirectory: true)
    }

    /// Made once: making one takes longer than using it. DateFormatter is safe to share between threads.
    private static let format: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd-HHmmss"
        return format
    }()

    private static func name(_ date: Date) -> String { format.string(from: date) }

    private static func date(_ name: String) -> Date? { format.date(from: name) }

    /// The newest first.
    public static func list(for url: URL) -> [Version] {
        guard let folder = folder(for: url),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { file in
            guard file.pathExtension == "ipynb", let date = date(file.deletingPathExtension().lastPathComponent) else { return nil }
            return Version(url: file, date: date)
        }
        .sorted { $0.date > $1.date }
    }

    /// Copies the file as it is on disk now. Not if it is the same as the last copy, and unless `always`,
    /// not sooner than ten minutes after it. Returns whether a copy was made.
    @discardableResult
    public static func keep(_ url: URL, now: Date = Date(), always: Bool = false,
                            read: (URL) -> Data? = { try? Data(contentsOf: $0) }) -> Bool {
        guard let folder = folder(for: url) else { return false }
        let kept = list(for: url)
        // Before reading the file, which can be large.
        if let last = kept.first, !always, now.timeIntervalSince(last.date) < interval { return false }
        guard let data = read(url), !data.isEmpty else { return false }
        if let last = kept.first, (try? Data(contentsOf: last.url)) == data { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var date = now
            // Two in the same second do not write over one another.
            while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name(date) + ".ipynb").path) { date += 1 }
            try data.write(to: folder.appendingPathComponent(name(date) + ".ipynb"), options: .atomic)
        } catch { return false }
        for old in kept.dropFirst(most - 1) { try? FileManager.default.removeItem(at: old.url) }
        return true
    }

    /// After a notebook was renamed or moved, its copies stay with it.
    public static func moved(from old: URL, to new: URL) {
        guard let from = folder(for: old), let to = folder(for: new), FileManager.default.fileExists(atPath: from.path),
              !FileManager.default.fileExists(atPath: to.path) else { return }
        try? FileManager.default.moveItem(at: from, to: to)
    }

    /// Puts an earlier state back as the notebook's file. What is there now is kept first, so this can be undone.
    public static func restore(_ version: Version, to url: URL) throws {
        keep(url, always: true)
        let data = try Data(contentsOf: version.url)
        try data.write(to: url, options: .atomic)
    }
}
