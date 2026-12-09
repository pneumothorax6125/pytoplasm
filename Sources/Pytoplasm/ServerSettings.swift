import ShellCore
import SwiftUI

/// Where code runs: Python on this Mac, or the kernels of a Jupyter server elsewhere.
/// The notebooks stay in the folder on this Mac either way.
struct ServerSettings: View {
    @State private var remote = RemoteServer.address != nil
    @State private var address = RemoteServer.address?.absoluteString ?? ""
    @State private var token = ""
    @State private var hasToken = RemoteServer.address.flatMap(RemoteServer.token(for:)) != nil
    @State private var state = Check.none

    enum Check: Equatable { case none, checking, ok, failed(String) }

    var body: some View {
        Section {
            Picker("Run code on", selection: $remote) {
                Text("This Mac").tag(false)
                Text("A Jupyter server").tag(true)
            }
            .onChange(of: remote) { _, on in if !on { apply() } }
            if remote {
                TextField("Server address", text: $address, prompt: Text("https://jupyter.example.edu/user/ada/"))
                    .textContentType(.URL)
                SecureField("Token", text: $token, prompt: Text(hasToken ? "Saved in the Keychain" : "From the server’s URL or jupyter server list"))
                HStack {
                    switch state {
                    case .none: EmptyView()
                    case .checking: ProgressView().controlSize(.small)
                    case .ok: Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failed(let message): Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Connect") { apply() }
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || state == .checking)
                }
            }
        } header: {
            Text("Kernels")
        } footer: {
            Text("Notebooks stay on this Mac. Only their code runs on the server.")
                .foregroundStyle(.secondary)
        }
    }

    private func apply() {
        guard remote else {
            if RemoteServer.address != nil {
                RemoteServer.address = nil
                state = .none
                Task { await AppState.shared.reconnect() }
            }
            return
        }
        guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)) else {
            state = .failed("That is not a web address.")
            return
        }
        let secret = token.isEmpty ? RemoteServer.token(for: url) ?? "" : token
        state = .checking
        Task {
            do {
                let server = try JupyterServer(remote: url, token: secret, root: AppState.shared.root, venv: URL(fileURLWithPath: "/"))
                try await server.start()
                if !token.isEmpty { RemoteServer.setToken(token, for: url) }
                token = ""
                hasToken = !secret.isEmpty
                RemoteServer.address = server.baseURL
                address = server.baseURL.absoluteString
                state = .ok
                await AppState.shared.reconnect()
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }
}
