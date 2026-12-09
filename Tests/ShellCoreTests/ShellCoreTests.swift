import XCTest
@testable import ShellCore

/// Runs a real Jupyter server in a temporary folder. The real notebooks folder is not touched.
final class ShellCoreTests: XCTestCase {
    let venv = URL(fileURLWithPath: NSHomeDirectory() + "/notebooks/.venv")
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nbtest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    private func startKernel(_ server: JupyterServer) async throws {
        var request = URLRequest(url: server.baseURL.appendingPathComponent("api/kernels"))
        request.httpMethod = "POST"
        request.setValue("token \(server.token)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data("{}".utf8)
        let (_, response) = try await JupyterServer.session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201)
    }

    private func children(of pid: Int32) throws -> [Int32] {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-P", "\(pid)"]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").compactMap { Int32($0) }
    }

    func testStopShutsDownServerAndKernels() async throws {
        let server = try JupyterServer(root: root, venv: venv)
        try await server.start()
        try await startKernel(server)
        let count = try await server.kernels().count
        XCTAssertEqual(count, 1)
        let kernels = try children(of: server.processIdentifier)
        XCTAssertFalse(kernels.isEmpty)
        let started = Date()
        server.stop(timeout: 15)
        XCTAssertLessThan(Date().timeIntervalSince(started), 14, "had to be killed")
        XCTAssertFalse(server.isRunning)
        for pid in kernels { XCTAssertFalse(alive(pid), "kernel \(pid) left behind") }
        XCTAssertFalse(server.recentLog.contains(server.token))
    }

    /// Cookies are shared by all ports, and Jupyter sets one per port. Sent all together they
    /// become more than Jupyter accepts.
    func testStartsDespiteCookiesOfEarlierServers() async throws {
        let store = HTTPCookieStorage.shared
        let cookies = try (0..<400).map { i in
            try XCTUnwrap(HTTPCookie(properties: [
                .name: "pytoplasm-test-\(i)", .value: String(repeating: "A", count: 300), .domain: "127.0.0.1", .path: "/",
            ]))
        }
        cookies.forEach(store.setCookie)
        defer { cookies.forEach(store.deleteCookie) }
        let before = store.cookies(for: URL(string: "http://127.0.0.1/")!)?.count
        let server = try JupyterServer(root: root, venv: venv)
        try await server.start()
        defer { server.stop() }
        try await startKernel(server)
        XCTAssertEqual(store.cookies(for: URL(string: "http://127.0.0.1/")!)?.count, before, "left a cookie behind")
    }

    func testRejectsRequestsWithoutToken() async throws {
        let server = try JupyterServer(root: root, venv: venv)
        try await server.start()
        defer { server.stop() }
        let (_, response) = try await URLSession(configuration: .ephemeral)
            .data(from: server.baseURL.appendingPathComponent("api/kernels"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 403)
    }

    func testMissingEnvironmentIsReported() async throws {
        let server = try JupyterServer(root: root, venv: root.appendingPathComponent("nope"))
        do {
            try await server.start()
            XCTFail("should have thrown")
        } catch { XCTAssertTrue(error.localizedDescription.contains("no Python environment")) }
    }
}
