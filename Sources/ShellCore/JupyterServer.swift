import Foundation

public struct ShellError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A private Jupyter Notebook server owned by this process.
///
/// The server watches its stdin pipe. When this process goes away, even by a crash,
/// the pipe closes and the server shuts itself and its kernels down.
public final class JupyterServer: @unchecked Sendable {
    public struct Kernel: Decodable {
        public let id: String
        public let execution_state: String?
    }

    public let root: URL
    public let venv: URL
    public let port: UInt16
    public let token: String

    /// Called on the main queue if the server exits without `stop()` being called.
    public var onUnexpectedExit: (() -> Void)?

    /// Without cookies. The token is enough, and cookies of all earlier servers would be sent along,
    /// as they are per host and not per port, until there are more than Jupyter accepts.
    public static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private let process = Process()
    private let stdinPipe = Pipe()
    private let outputPipe = Pipe()
    private let lock = NSLock()
    private var log = ""
    private var stopping = false

    private static let launcher = """
    import os, signal, sys, threading
    def watch():
        try:
            while os.read(0, 1024):
                pass
        except OSError:
            pass
        os.kill(os.getpid(), signal.SIGTERM)
    threading.Thread(target=watch, daemon=True).start()
    if os.environ.pop("PYTOPLASM_KERNELS_ONLY", ""):
        # Only for checking international URLs in JSON schemas, and as slow to load as all the rest
        # together. jsonschema goes without it when it is not there.
        sys.modules["rfc3987_syntax"] = None
        from jupyter_server.serverapp import main
        from tornado.platform.asyncio import BaseAsyncIOLoop as Loop
        # Jupyter asks a new kernel whether it is there, often a moment too soon, and asks again
        # only after half a second. The first few times, ask sooner.
        later = Loop.call_later
        def call_later(self, delay, callback, *args, **kwargs):
            name = getattr(callback, "__qualname__", "")
            if delay == 0.5 and name.endswith("nudge.<locals>.nudge") and args and args[0] <= 6:
                delay = 0.05
            return later(self, delay, callback, *args, **kwargs)
        Loop.call_later = call_later
    else:
        from notebook.app import main
    sys.exit(main())
    """

    /// Without Jupyter's own pages and extensions, for an app that only runs kernels. It starts sooner.
    private let kernelsOnly: Bool
    private var starting: Task<Void, Error>?

    /// A server someone else runs, such as on a lab machine or JupyterHub. Only its kernels are used:
    /// the notebooks stay in this Mac's folder. Nil for the app's own server.
    public let remote: URL?

    public init(root: URL, venv: URL, kernelsOnly: Bool = false) throws {
        self.root = root
        self.venv = venv
        self.kernelsOnly = kernelsOnly
        self.port = try Self.freePort()
        self.token = UUID().uuidString + UUID().uuidString
        self.remote = nil
    }

    /// `url` is where the server answers, with any base path, such as `https://hub.example.edu/user/ada/`.
    /// `venv` is still this Mac's Python, for exporting.
    public init(remote url: URL, token: String, root: URL, venv: URL) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else {
            throw ShellError("The server address must start with http:// or https://.")
        }
        var text = url.absoluteString
        if let query = text.firstIndex(of: "?") { text = String(text[..<query]) }
        // Pages of the server, such as /tree or /lab, are not its base.
        for page in ["/tree", "/lab", "/notebooks"] where text.hasSuffix(page) || text.contains(page + "/") {
            text = String(text[..<text.range(of: page)!.lowerBound])
        }
        // No slash at the end, as for the app's own server, so that "\(baseURL)/path" is right.
        while text.hasSuffix("/") { text.removeLast() }
        self.remote = URL(string: text)!
        self.root = root
        self.venv = venv
        self.kernelsOnly = true
        self.port = UInt16(url.port ?? (scheme == "https" ? 443 : 80))
        self.token = token
    }

    public var baseURL: URL { remote ?? URL(string: "http://127.0.0.1:\(port)")! }

    /// Where a kernel's messages go, by WebSocket.
    public func channelsURL(kernel: String, session: String) -> URL {
        var parts = URLComponents(url: baseURL.appendingPathComponent("api/kernels/\(kernel)/channels"), resolvingAgainstBaseURL: false)!
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        parts.queryItems = [URLQueryItem(name: "session_id", value: session)]
        return parts.url!
    }

    public var processIdentifier: Int32 { remote == nil ? process.processIdentifier : 0 }
    public var isRunning: Bool { remote == nil ? process.isRunning : true }
    public var recentLog: String { lock.withLock { log } }

    /// Starts the server, or waits until it has started.
    public func start() async throws {
        let task = lock.withLock {
            if let starting { return starting }
            let task = Task { try await self.launch() }
            starting = task
            return task
        }
        try await task.value
    }

    private func launch() async throws {
        if remote != nil { return try await connect() }
        let python = venv.appendingPathComponent("bin/python")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ShellError("The notebooks folder is missing: \(root.path)")
        }
        guard FileManager.default.isExecutableFile(atPath: python.path) else {
            throw ShellError("There is no Python environment at \(venv.path)")
        }

        process.executableURL = python
        process.arguments = [
            "-c", Self.launcher,
            "--ServerApp.ip=127.0.0.1",
            "--ServerApp.port=\(port)",
            "--ServerApp.port_retries=0",
            "--ServerApp.root_dir=\(root.path)",
            "--ServerApp.open_browser=False",
        ] + (kernelsOnly ? [
            "--ServerApp.jpserver_extensions={'jupyter_lsp': False, 'jupyter_server_terminals': False, "
                + "'jupyterlab': False, 'notebook': False, 'notebook_shim': False}",
        ] : [
            "--JupyterNotebookApp.expose_app_in_browser=True",
            "--LabApp.expose_app_in_browser=True",
        ])
        process.currentDirectoryURL = root
        var env = ProcessInfo.processInfo.environment
        env["JUPYTER_TOKEN"] = token  // Not an argument, so `ps` does not show it.
        if kernelsOnly { env["PYTOPLASM_KERNELS_ONLY"] = "1" }
        env["VIRTUAL_ENV"] = venv.path
        env["PATH"] = "\(venv.path)/bin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        process.environment = env
        process.standardInput = stdinPipe
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.append(String(decoding: data, as: UTF8.self))
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.lock.withLock({ self.stopping }) else { return }
                self.onUnexpectedExit?()
            }
        }
        try process.run()

        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            guard process.isRunning else { throw ShellError("Jupyter stopped while starting.") }
            if (try? await get("api/status")) != nil { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        stop()
        throw ShellError("Jupyter did not start within 60 seconds.")
    }

    /// A remote server is there, and takes the token.
    private func connect() async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/kernelspecs"), timeoutInterval: 15)
        request.setValue("token \(token)", forHTTPHeaderField: "Authorization")
        let response: URLResponse
        do {
            (_, response) = try await JupyterServer.session.data(for: request)
        } catch {
            throw ShellError("Could not reach the Jupyter server at \(baseURL.absoluteString): \(error.localizedDescription)")
        }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return
        case 401, 403: throw ShellError("The Jupyter server at \(baseURL.absoluteString) did not accept the token.")
        case let code: throw ShellError("The Jupyter server at \(baseURL.absoluteString) answered with error \(code).")
        }
    }

    public func kernels() async throws -> [Kernel] {
        try JSONDecoder().decode([Kernel].self, from: await get("api/kernels"))
    }

    /// A kind of kernel that can be started, such as Python in one environment.
    public struct KernelSpec: Decodable, Hashable, Sendable {
        public let name: String
        public let displayName: String
        public let language: String

        public init(name: String, displayName: String, language: String) {
            self.name = name
            self.displayName = displayName
            self.language = language
        }
    }

    /// The kernels Jupyter knows, the default first and the rest by name.
    public func kernelSpecs() async throws -> [KernelSpec] {
        struct Reply: Decodable {
            struct Entry: Decodable {
                struct Spec: Decodable {
                    let display_name: String?
                    let language: String?
                }
                let name: String
                let spec: Spec
            }
            let `default`: String?
            let kernelspecs: [String: Entry]
        }
        let reply = try JSONDecoder().decode(Reply.self, from: await get("api/kernelspecs"))
        return reply.kernelspecs.values
            .map { KernelSpec(name: $0.name, displayName: $0.spec.display_name ?? $0.name, language: $0.spec.language ?? "") }
            .sorted { ($0.name == reply.default ? 0 : 1, $0.displayName) < ($1.name == reply.default ? 0 : 1, $1.displayName) }
    }

    /// Asks Jupyter to shut down with its kernels, and forces it after `timeout`. Blocks.
    public func stop(timeout: TimeInterval = 8) {
        lock.withLock { stopping = true }
        // Someone else's server keeps running. The app's kernels on it are shut down by their notebooks.
        guard remote == nil, process.isRunning else { return }
        try? stdinPipe.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { usleep(5_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func get(_ path: String) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: 3)
        request.setValue("token \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await JupyterServer.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ShellError("Jupyter refused a request.") }
        return data
    }

    private func append(_ text: String) {
        lock.withLock { log = String((log + text.replacingOccurrences(of: token, with: "…")).suffix(6000)) }
    }

    private static func freePort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ShellError("Could not open a local port.") }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard ok else { throw ShellError("Could not find a free local port.") }
        return UInt16(bigEndian: address.sin_port)
    }
}
