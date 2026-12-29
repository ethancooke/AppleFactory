import Foundation
import Security

/// Production macOS Keychain implementation using generic password items restricted to this device.
public struct KeychainSecretStore: SecretStore, Sendable {
    public let service: String
    public let useDataProtectionKeychain: Bool

    public init(service: String, useDataProtectionKeychain: Bool = true) throws {
        let trimmed = service.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SecretStoreError.emptyService
        }
        self.service = trimmed
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    public func setSecret(_ secret: Data, forAccount account: String) async throws {
        let validAccount = try validatedAccount(account)

        var query = baseQuery(forAccount: validAccount)
        query[kSecValueData as String] = secret
        // Restrict item accessibility to after first unlock on this Mac only (no iCloud Keychain sync).
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(query as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let matchQuery = baseQuery(forAccount: validAccount)
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: secret,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let updateStatus = SecItemUpdate(matchQuery as CFDictionary, attributesToUpdate as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw SecretStoreError.keychainStatus(updateStatus)
            }
            return
        }

        throw SecretStoreError.keychainStatus(addStatus)
    }

    public func secret(forAccount account: String) async throws -> Data? {
        let validAccount = try validatedAccount(account)

        var query = baseQuery(forAccount: validAccount)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = kCFBooleanTrue

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychainStatus(status)
        }
        return result as? Data
    }

    public func deleteSecret(forAccount account: String) async throws {
        let validAccount = try validatedAccount(account)

        let query = baseQuery(forAccount: validAccount)
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw SecretStoreError.keychainStatus(status)
    }

    private func validatedAccount(_ account: String) throws -> String {
        let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SecretStoreError.emptyAccount
        }
        return trimmed
    }

    private func baseQuery(forAccount account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue
        }
        return query
    }
}
