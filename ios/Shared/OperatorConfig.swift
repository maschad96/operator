import Foundation
import Security

public enum OperatorConfig {
    public static let appGroupID = "group.com.example.operator"
    public static let defaultHubURL = ""
    private static let keychainService = "com.example.operator.auth"
    private static let tokenAccount = "hub_bearer_token"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    private enum Keys {
        static let hubURL = "operator.hub_url"
        static let defaultModel = "operator.default_model"
        static let defaultAgent = "operator.default_agent"
        static let defaultEffort = "operator.default_effort"
        static let defaultWorkspace = "operator.default_workspace"
        static let useVault = "operator.use_vault"
        static let sharedTokenMirror = "operator.shared_token_v1"
    }

    public static var hubURL: String {
        get {
            let stored = defaults.string(forKey: Keys.hubURL)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false ? stored! : defaultHubURL).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")), forKey: Keys.hubURL)
        }
    }

    public static var defaultModel: String {
        get { defaults.string(forKey: Keys.defaultModel) ?? "auto" }
        set { defaults.set(newValue, forKey: Keys.defaultModel) }
    }

    public static var defaultAgent: String {
        get { defaults.string(forKey: Keys.defaultAgent) ?? "codex" }
        set { defaults.set(newValue, forKey: Keys.defaultAgent) }
    }

    public static var defaultEffort: String {
        get { defaults.string(forKey: Keys.defaultEffort) ?? "medium" }
        set { defaults.set(newValue, forKey: Keys.defaultEffort) }
    }

    public static var defaultWorkspace: String {
        get { defaults.string(forKey: Keys.defaultWorkspace) ?? "scratch" }
        set { defaults.set(newValue, forKey: Keys.defaultWorkspace) }
    }

    public static var useVault: Bool {
        get {
            if defaults.object(forKey: Keys.useVault) == nil { return true }
            return defaults.bool(forKey: Keys.useVault)
        }
        set { defaults.set(newValue, forKey: Keys.useVault) }
    }

    public static var isConfigured: Bool {
        !hubURL.isEmpty && !bearerToken.isEmpty
    }

    public static var bearerToken: String {
        get {
            if let fromKeychain = readKeychainToken(), !fromKeychain.isEmpty {
                return fromKeychain
            }
            return defaults.string(forKey: Keys.sharedTokenMirror) ?? ""
        }
        set {
            let cleaned = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            saveKeychainToken(cleaned)
            // Also keep accessible inside the private App Group container for Share Extension / Widget
            defaults.set(cleaned, forKey: Keys.sharedTokenMirror)
        }
    }

    /// Reads an ephemeral `Documents/pairing.json` pushed via USB `devicectl` during initial provisioning,
    /// stores the token securely, and immediately deletes the plaintext bootstrap file.
    @discardableResult
    public static func importBootstrapPairingIfPresent() -> Bool {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return false
        }
        let fileURL = docs.appendingPathComponent("pairing.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return false
        }
        defer {
            try? FileManager.default.removeItem(at: fileURL)
        }
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(PairingBootstrap.self, from: data),
              !payload.url.isEmpty,
              !payload.token.isEmpty else {
            return false
        }
        hubURL = payload.url
        bearerToken = payload.token
        return true
    }

    public static func clearCredentials() {
        deleteKeychainToken()
        defaults.removeObject(forKey: Keys.sharedTokenMirror)
    }

    private struct PairingBootstrap: Decodable {
        let url: String
        let token: String
    }

    private static func saveKeychainToken(_ token: String) {
        deleteKeychainToken()
        guard let data = token.data(using: .utf8), !token.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: tokenAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func readKeychainToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: tokenAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func deleteKeychainToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: tokenAccount
        ]
        SecItemDelete(query as CFDictionary)
    }
}
