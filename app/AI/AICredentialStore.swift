import Foundation
import Security

struct OAuthTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?

    func expires(within seconds: TimeInterval, from now: Date = Date()) -> Bool {
        guard let e = expiresAt else { return false }
        return e.timeIntervalSince(now) < seconds
    }
}

/// The only place AI secrets live: macOS Keychain generic passwords. An API key and an OAuth token
/// set use separate accounts ("<uuid>.apikey", "<uuid>.oauth") so one can never be read as the other.
/// This is the file-based login keychain (the app is ad-hoc signed, so no data-protection keychain):
/// access is tied to the app's code signature, and a rebuilt app may trigger a "newc wants to access"
/// prompt. kSecAttrAccessible is not enforced there, so it is not set.
final class AICredentialStore {
    static let defaultService = "com.sorenbasnet.newc.ai"
    static let shared = AICredentialStore()

    private let service: String

    init(service: String = AICredentialStore.defaultService) { self.service = service }

    static func apiKeyAccount(_ id: UUID) -> String { id.uuidString + ".apikey" }
    static func oauthAccount(_ id: UUID) -> String { id.uuidString + ".oauth" }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func save(_ data: Data, account: String) throws {
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw AIError.keychain(Int(status)) }
        var add = query(account)
        add[kSecValueData as String] = data
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw AIError.keychain(Int(addStatus)) }
    }

    func load(account: String) throws -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AIError.keychain(Int(status)) }
        return out as? Data
    }

    func delete(account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }

    func has(account: String) -> Bool {
        var q = query(account)
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    // MARK: Typed helpers

    func saveAPIKey(_ key: String, for id: UUID) throws { try save(Data(key.utf8), account: Self.apiKeyAccount(id)) }
    func apiKey(for id: UUID) throws -> String? {
        try load(account: Self.apiKeyAccount(id)).flatMap { String(data: $0, encoding: .utf8) }
    }
    func hasAPIKey(_ id: UUID) -> Bool { has(account: Self.apiKeyAccount(id)) }
    func deleteAPIKey(for id: UUID) { delete(account: Self.apiKeyAccount(id)) }

    func saveTokens(_ tokens: OAuthTokens, for id: UUID) throws {
        try save(try JSONEncoder().encode(tokens), account: Self.oauthAccount(id))
    }
    func tokens(for id: UUID) throws -> OAuthTokens? {
        guard let d = try load(account: Self.oauthAccount(id)) else { return nil }
        return try? JSONDecoder().decode(OAuthTokens.self, from: d)
    }
    func hasTokens(_ id: UUID) -> Bool { has(account: Self.oauthAccount(id)) }
    func deleteTokens(for id: UUID) { delete(account: Self.oauthAccount(id)) }

    /// Deletes everything stored for a provider, including the old single "<uuid>" item.
    func deleteAll(for id: UUID) {
        deleteAPIKey(for: id)
        deleteTokens(for: id)
        delete(account: id.uuidString)
    }
}
