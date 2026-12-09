import Foundation

// MARK: - SecretStore

/// Where the LLM API key lives — and the only place it may live.
///
/// API keys **never** touch SQLite, UserDefaults, plain files, or logs
/// (`AGENTS.md` hard constraint). `KeychainStore` is the production
/// implementation on top of `Security.framework`; `InMemorySecretStore`
/// backs the unit tests.
public protocol SecretStore: Sendable {
    /// Persists the API key, overwriting any previous value.
    func saveAPIKey(_ key: String) throws
    /// Loads the API key, or nil when none is saved.
    func loadAPIKey() throws -> String?
    /// Removes the API key (missing keys are not an error).
    func deleteAPIKey() throws
}

// MARK: - KeychainStore

/// The production `SecretStore` — a real `Security.framework` Keychain
/// implementation (`SecItemAdd` / `SecItemCopyMatching` /
/// `SecItemUpdate` / `SecItemDelete`).
///
/// - Service: `com.jojo.listen`
/// - Account: `llm_api_key`
///
/// The key travels only between the Keychain and in-memory use; it is
/// never logged and never persisted through `JoJoCoreClient` settings.
public struct KeychainStore: SecretStore {
    public static let defaultService = "com.jojo.listen"
    public static let llmAPIKeyAccount = "llm_api_key"

    /// A Keychain failure with the raw `OSStatus` for diagnostics.
    /// The message never includes key material.
    public struct KeychainError: Error, Equatable, Sendable {
        public let status: OSStatus
        public let operation: String

        public init(status: OSStatus, operation: String) {
            self.status = status
            self.operation = operation
        }
    }

    /// The Keychain service every secret lives under.
    public let service: String
    /// The Keychain account for the LLM API key.
    public let account: String

    public init(
        service: String = KeychainStore.defaultService,
        account: String = KeychainStore.llmAPIKeyAccount
    ) {
        self.service = service
        self.account = account
    }

    public func saveAPIKey(_ key: String) throws {
        let data = Data(key.utf8)
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return
        case errSecDuplicateItem:
            let updateQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            let updateAttributes: [String: Any] = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(
                updateQuery as CFDictionary,
                updateAttributes as CFDictionary
            )
            guard updateStatus == errSecSuccess else {
                throw KeychainError(status: updateStatus, operation: "SecItemUpdate")
            }
        default:
            throw KeychainError(status: status, operation: "SecItemAdd")
        }
    }

    public func loadAPIKey() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
                throw KeychainError(status: errSecItemNotFound, operation: "decode")
            }
            return key
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status, operation: "SecItemCopyMatching")
        }
    }

    public func deleteAPIKey() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status, operation: "SecItemDelete")
        }
    }
}

// MARK: - InMemorySecretStore

/// A lock-guarded in-memory `SecretStore` for unit tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    private let account: String

    public init(account: String = KeychainStore.llmAPIKeyAccount) {
        self.account = account
    }

    public func saveAPIKey(_ key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[account] = key
    }

    public func loadAPIKey() throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    public func deleteAPIKey() throws {
        lock.lock()
        defer { lock.unlock() }
        storage[account] = nil
    }
}
