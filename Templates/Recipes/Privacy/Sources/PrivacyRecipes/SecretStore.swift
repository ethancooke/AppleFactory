import Foundation

public enum SecretStoreError: Error, Equatable, Sendable {
    case emptyAccount
    case emptyService
    case invalidUTF8
    case keychainStatus(Int32)
}

public protocol SecretStore: Sendable {
    func setSecret(_ secret: Data, forAccount account: String) async throws
    func secret(forAccount account: String) async throws -> Data?
    func deleteSecret(forAccount account: String) async throws
}

public extension SecretStore {
    func setStringSecret(_ value: String, forAccount account: String) async throws {
        try await setSecret(Data(value.utf8), forAccount: account)
    }

    func stringSecret(forAccount account: String) async throws -> String? {
        guard let data = try await secret(forAccount: account) else {
            return nil
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.invalidUTF8
        }
        return text
    }
}

/// Deterministic in-memory fake for unit tests. Never writes to the user's macOS Keychain.
public actor InMemorySecretStore: SecretStore {
    private var storage: [String: Data] = [:]

    public init(initialSecrets: [String: Data] = [:]) {
        self.storage = initialSecrets
    }

    public func setSecret(_ secret: Data, forAccount account: String) throws {
        guard !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SecretStoreError.emptyAccount
        }
        storage[account] = secret
    }

    public func secret(forAccount account: String) throws -> Data? {
        guard !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SecretStoreError.emptyAccount
        }
        return storage[account]
    }

    public func deleteSecret(forAccount account: String) throws {
        guard !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SecretStoreError.emptyAccount
        }
        storage.removeValue(forKey: account)
    }

    public func storedAccounts() -> [String] {
        storage.keys.sorted()
    }
}
