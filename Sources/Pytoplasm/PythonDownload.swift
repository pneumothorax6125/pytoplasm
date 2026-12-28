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
    static let source = URL(string: "https://github.com/astral-sh/uv/releases/latest/download/")!

    static var folder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Pytoplasm", isDirectory: true).appendingPathComponent("uv", isDirectory: true)
    }

    /// uv, downloaded if it is not there yet.
    static func tool() async -> Result<URL, Problem> {
        guard let folder else { return .failure(Problem(message: "There is no place to keep it.")) }
        let tool = folder.appendingPathComponent("uv")
        if FileManager.default.isExecutableFile(atPath: tool.path) { return .success(tool) }
        do {
            let (data, response) = try await URLSession.shared.data(from: source.appendingPathComponent(archive))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return .failure(Problem(message: "The download was refused.")) }
            let (sum, sumResponse) = try await URLSession.shared.data(from: source.appendingPathComponent(archive + ".sha256"))
            guard (sumResponse as? HTTPURLResponse)?.statusCode == 200, matches(data, checksum: String(decoding: sum, as: UTF8.self)) else {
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

    /// Whether the data has the SHA-256 that the release gives for it, as `<hex>  <file name>`.
    static func matches(_ data: Data, checksum: String) -> Bool {
        guard let wanted = checksum.split(whereSeparator: \.isWhitespace).first?.lowercased(), wanted.count == 64 else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == wanted
    }
}
