import CryptoKit
import XCTest
@testable import Pytoplasm

final class PythonDownloadTests: XCTestCase {
    /// Someone who can change the release can change the checksum beside it too. Only the app's own tells them apart.
    func testAnotherUVIsRefusedEvenWithItsOwnChecksum() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        let packed = folder.appendingPathComponent("uv-aarch64-apple-darwin")
        try FileManager.default.createDirectory(at: packed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = packed.appendingPathComponent("uv")
        try Data("#!/bin/sh\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let file = folder.appendingPathComponent("fake.tar.gz")
        let made = await PythonTool.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-czf", file.path, "-C", folder.path, "uv-aarch64-apple-darwin"])
        XCTAssertEqual(made?.status, 0)
        let archive = try Data(contentsOf: file)
        let sum = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()

        var asked: [URL] = []
        let kept = folder.appendingPathComponent("kept")
        let result = await PythonDownload.tool(in: kept) { url in
            asked.append(url)
            let data = url.pathExtension == "sha256" ? Data("\(sum)  uv-aarch64-apple-darwin.tar.gz\n".utf8) : archive
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        if case .success(let tool) = result { XCTFail("took \(tool.path)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path), "nothing of it is kept")
        XCTAssertFalse(asked.isEmpty)
        for url in asked { XCTAssertFalse(url.path.contains("latest"), "\(url) changes with each release of uv") }
    }

    func testADownloadIsTakenOnlyWithItsChecksum() {
        let empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        XCTAssertTrue(PythonDownload.matches(Data(), checksum: "\(empty)  uv-aarch64-apple-darwin.tar.gz\n"))
        XCTAssertTrue(PythonDownload.matches(Data(), checksum: empty.uppercased()))
        XCTAssertFalse(PythonDownload.matches(Data("x".utf8), checksum: empty))
        XCTAssertFalse(PythonDownload.matches(Data(), checksum: ""))
        XCTAssertFalse(PythonDownload.matches(Data(), checksum: "Not Found"))
        // The app's own is whole, or no download would ever be taken.
        XCTAssertEqual(PythonDownload.checksum.filter(\.isHexDigit).count, 64)
        XCTAssertEqual(PythonDownload.checksum.count, 64)
    }
}
