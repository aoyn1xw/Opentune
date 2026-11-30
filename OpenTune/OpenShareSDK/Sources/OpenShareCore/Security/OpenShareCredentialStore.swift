import Foundation
#if canImport(Security)
import Security
#endif

/**
 * Where provider credentials (OAuth tokens) are kept. Values are opaque bytes;
 * implementations must never log them.
 */
public protocol OpenShareCredentialStore: Sendable {
    /** The bytes stored under [key], or nil when there are none. */
    func data(forKey key: String) throws -> Data?
    /** Stores [data] under [key], replacing what was there; nil removes the entry. */
    func setData(_ data: Data?, forKey key: String) throws
}

#if canImport(Security)
/**
 * Generic-password Keychain items for one service. Items are readable after the first
 * unlock, never synchronized and never migrated to another device
 * (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
 */
public struct OpenShareKeychainCredentialStore: OpenShareCredentialStore {
    /** The Keychain service name the items are filed under. */
    public let service: String

    public init(service: String = "org.openshare.sdk.credentials") {
        self.service = service
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }

    public func data(forKey key: String) throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw Self.error(status)
        }
    }

    public func setData(_ data: Data?, forKey key: String) throws {
        guard let data else {
            let status = SecItemDelete(baseQuery(key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery(key) as CFDictionary, attributes as CFDictionary)
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var add = baseQuery(key)
            add.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw Self.error(addStatus) }
        default:
            throw Self.error(status)
        }
    }

    /** Only the status code is reported, never the item's contents. */
    private static func error(_ status: OSStatus) -> OpenShareError {
        .storage("The Keychain refused the request (status \(status)).")
    }
}
#endif

/** A credential store for tests, Linux and tools; nothing persists beyond the instance. */
public final class OpenShareInMemoryCredentialStore: OpenShareCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func data(forKey key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    public func setData(_ data: Data?, forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = data
    }
}

/** Picks the credential store for the current platform. */
public enum OpenShareCredentialStores {
    /** The Keychain where it exists, otherwise an in-memory store (credentials are then lost when the process ends). */
    public static func platformDefault(service: String = "org.openshare.sdk.credentials") -> any OpenShareCredentialStore {
        #if canImport(Security)
        return OpenShareKeychainCredentialStore(service: service)
        #else
        return OpenShareInMemoryCredentialStore()
        #endif
    }
}
