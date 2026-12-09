import Foundation
import Security

/// The Jupyter server to run code on instead of this Mac's own, if one is set. The address is a default,
/// the token is in the Keychain.
public enum RemoteServer {
    public static let addressKey = "RemoteServerURL"
    static let service = "Pytoplasm Jupyter Server"

    public static var address: URL? {
        get {
            guard let text = UserDefaults.standard.string(forKey: addressKey)?.trimmingCharacters(in: .whitespaces),
                  !text.isEmpty else { return nil }
            return URL(string: text)
        }
        set { UserDefaults.standard.set(newValue?.absoluteString, forKey: addressKey) }
    }

    /// The token for a server, by its host.
    public static func token(for url: URL) -> String? {
        var item: CFTypeRef?
        let query = base(url).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func setToken(_ token: String?, for url: URL) -> Bool {
        SecItemDelete(base(url) as CFDictionary)
        guard let token, !token.isEmpty else { return true }
        let item = base(url).merging([kSecValueData as String: Data(token.utf8),
                                      kSecAttrLabel as String: "Pytoplasm: Jupyter server token"]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static func base(_ url: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account(url)]
    }

    static func account(_ url: URL) -> String {
        "\(url.scheme ?? "http")://\(url.host ?? "")\(url.port.map { ":\($0)" } ?? "")"
    }
}
