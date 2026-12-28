import CryptoKit
import Foundation

/// Gets a Python for a Mac that has none, so that nobody has to install one in the Terminal first.
///
/// It downloads uv, Astral's tool for Python, from its releases on GitHub, and uv downloads Python. Both are kept
/// outside the app, uv in the app's folder in Application Support and Python where uv keeps its own.
enum PythonDownload {
    struct Problem: Error { let message: String }

    /// The Python asked for: new enough for every library, old enough that they all have builds for it.
    static let version = "3.13"

    /// The app needs Apple silicon, so this is the only build.
    static let archive = "uv-aarch64-apple-darwin.tar.gz"
    /// The uv that is taken, and the SHA-256 of its archive. Kept here and not read from the release, where whoever could
    /// change the archive could change its checksum too. For a newer uv, change both: the checksum is in the release's
    /// `uv-aarch64-apple-darwin.tar.gz.sha256`.
    static let uvVersion = "0.14.0"
    static let checksum = "9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1"
    static let source = URL(string: "https://github.com/astral-sh/uv/releases/download/\(uvVersion)/")!

    /// One for each version, so that a uv from before is not taken for this one.
    static var folder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Pytoplasm", isDirectory: true).appendingPathComponent("uv", isDirectory: true)
            .appendingPathComponent(uvVersion, isDirectory: true)
    }

    /// uv, downloaded if it is not there yet. Tests give a folder and a download of their own.
    static func tool(in folder: URL? = folder,
                     fetch: (URL) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(from: $0) }) async -> Result<URL, Problem> {
        guard let folder else { return .failure(Problem(message: "There is no place to keep it.")) }
        let tool = folder.appendingPathComponent("uv")
        if FileManager.default.isExecutableFile(atPath: tool.path) { return .success(tool) }
        do {
            let (data, response) = try await fetch(source.appendingPathComponent(archive))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return .failure(Problem(message: "The download was refused.")) }
            guard matches(data, checksum: checksum) else {
                return .failure(Problem(message: "The download arrived damaged."))
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(archive)
            try data.write(to: file, options: .atomic)
            defer { try? FileManager.default.removeItem(at: file) }
            // The archive holds one folder with uv in it.
            let unpacked = await PythonTool.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", file.path, "-C", folder.path, "--strip-components", "1"])
            guard unpacked?.status == 0, FileManager.default.isExecutableFile(atPath: tool.path) else {
                return .failure(Problem(message: "The download could not be unpacked."))
            }
            return .success(tool)
        } catch {
            return .failure(Problem(message: error.localizedDescription))
        }
    }

    /// Whether the data has this SHA-256, given in hex.
    static func matches(_ data: Data, checksum: String) -> Bool {
        guard let wanted = checksum.split(whereSeparator: \.isWhitespace).first?.lowercased(), wanted.count == 64 else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == wanted
    }
}
