import Foundation
import PrivacyRecipes
import Testing

@Suite("SecretStore recipe")
struct SecretStoreTests {
    @Test("Stores, updates, reads, and deletes synthetic secrets in fake store")
    func roundTripLifecycle() async throws {
        let store = InMemorySecretStore()
        let syntheticToken = "synthetic-local-fixture-token-001"
        let updatedToken = "synthetic-local-fixture-token-002"

        #expect(try await store.stringSecret(forAccount: "sync.account") == nil)

        try await store.setStringSecret(syntheticToken, forAccount: "sync.account")
        #expect(try await store.stringSecret(forAccount: "sync.account") == syntheticToken)

        try await store.setStringSecret(updatedToken, forAccount: "sync.account")
        #expect(try await store.stringSecret(forAccount: "sync.account") == updatedToken)
        #expect(await store.storedAccounts() == ["sync.account"])

        try await store.deleteSecret(forAccount: "sync.account")
        #expect(try await store.stringSecret(forAccount: "sync.account") == nil)
        #expect(await store.storedAccounts().isEmpty)
    }

    @Test("Rejects empty account and empty Keychain service names")
    func validationRejectsBlankIdentifiers() async throws {
        let store = InMemorySecretStore()

        await #expect(throws: SecretStoreError.emptyAccount) {
            try await store.setStringSecret("synthetic-value", forAccount: "   ")
        }
        await #expect(throws: SecretStoreError.emptyAccount) {
            _ = try await store.secret(forAccount: "")
        }
        #expect(throws: SecretStoreError.emptyService) {
            _ = try KeychainSecretStore(service: "  ")
        }
    }

    @Test("Rejects non-UTF8 bytes when decoded via string helper")
    func invalidUTF8Throws() async throws {
        let store = InMemorySecretStore()
        try await store.setSecret(Data([0xFF, 0xFE, 0xFD]), forAccount: "binary.key")

        await #expect(throws: SecretStoreError.invalidUTF8) {
            _ = try await store.stringSecret(forAccount: "binary.key")
        }
    }

    @Test("KeychainSecretStore initializes with valid service without accessing login keychain")
    func keychainStoreConfiguration() throws {
        let store = try KeychainSecretStore(service: "dev.example.FieldNotes")
        #expect(store.service == "dev.example.FieldNotes")
        #expect(store.useDataProtectionKeychain == true)
    }
}
