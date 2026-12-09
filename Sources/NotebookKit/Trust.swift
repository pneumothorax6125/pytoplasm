import CryptoKit
import Foundation

/// Which notebook files this app wrote itself. Output that was saved in a notebook can hold scripts, and a
/// notebook may come from someone else, so scripts in saved output only run in a file that is known, or after
/// the student says they trust it. Jupyter does the same with its signatures.
public enum Trust {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var place: URL?
    nonisolated(unsafe) private static var known: Set<String>?
    private static let most = 4000

    /// Where the list is kept. Until this is set every file counts as known, so that tests leave nothing behind.
    public static var file: URL? {
        get { lock.withLock { place } }
        set { lock.withLock { place = newValue; known = nil } }
    }

    private static func name(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Call with the lock held.
    private static func load() -> Set<String> {
        if let known { return known }
        let lines = place.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.split(separator: "\n").map(String.init) ?? []
        // The oldest are let go. Their notebooks ask again, once.
        if lines.count > most, let place {
            try? lines.suffix(most / 2).joined(separator: "\n").appending("\n").write(to: place, atomically: true, encoding: .utf8)
        }
        let read = Set(lines.suffix(most))
        known = read
        return read
    }

    /// Whether the app wrote a file with exactly this content.
    public static func isKnown(_ data: Data) -> Bool {
        lock.withLock {
            guard place != nil else { return true }
            return load().contains(name(data))
        }
    }

    /// After the app wrote this content, with nothing in it that the student did not make or trust.
    public static func remember(_ data: Data) {
        lock.withLock {
            guard let place else { return }
            let name = name(data)
            var all = load()
            guard all.insert(name).inserted else { return }
            known = all
            try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: place) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data((name + "\n").utf8))
            } else {
                try? Data((name + "\n").utf8).write(to: place, options: .atomic)
            }
        }
    }
}
