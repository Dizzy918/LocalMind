//
//  ServerTokenStore.swift
//  LocalMind
//
//  Keeps the API token for the OpenAI-compatible server in the Keychain
//  rather than UserDefaults. LM Studio 0.4+ (and so LM Studio Bionic's local
//  models) can be set to require one.
//

import Foundation
import Security

nonisolated enum ServerTokenStore {
    private static let service = AppFolder.keychain("com.localmind.app.server-token")
    private static let account = "openai-compatible"

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { return nil }
        return token
    }

    /// Saves `token`, or removes the stored one when it's empty.
    static func save(_ token: String) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query[kSecValueData as String] = Data(trimmed.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(query as CFDictionary, nil)
    }
}
