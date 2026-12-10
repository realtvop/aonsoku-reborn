import AonsokuCoreGenerated
import Foundation
import Security

public protocol CoreSecureStorage: Sendable {
    func get(_ key: String) async throws -> String?
    func set(_ value: String, for key: String) async throws
    func delete(_ key: String) async throws
}

public struct HostSecureStorageAdapter: Sendable {
    private let storage: any CoreSecureStorage

    public init(storage: any CoreSecureStorage) { self.storage = storage }

    public func secureGet(_ payload: HostSecureGetPayload) async throws -> String? {
        do { return try await storage.get(payload.key) }
        catch { throw HostSecureGetError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func secureSet(_ payload: HostSecureSetPayload) async throws {
        do { try await storage.set(payload.value, for: payload.key) }
        catch { throw HostSecureSetError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func secureDelete(_ payload: HostSecureDeletePayload) async throws {
        do { try await storage.delete(payload.key) }
        catch { throw HostSecureDeleteError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }
}

struct CoreKeychainStorage: CoreSecureStorage {
    private static let baseService = "github.realtvop.aonsoku.unified-core"

    /// A DEBUG run with its own credentials item (the Mac app's snapshot
    /// runs) keeps the core's session apart too, so that it never reads or
    /// replaces the session of the app the user runs.
    private var service: String {
        #if DEBUG
        if let suffix = KeychainManager.debugServiceSuffix { return "\(Self.baseService).\(suffix)" }
        #endif
        return Self.baseService
    }

    func get(_ key: String) throws -> String? {
        var query = query(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { throw CoreHostFailure(.other) }
        return value
    }

    func set(_ value: String, for key: String) throws {
        let query = query(for: key)
        let data = Data(value.utf8)
        let update = [kSecValueData as String: data] as CFDictionary
        var status = SecItemUpdate(query as CFDictionary, update)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem { status = SecItemUpdate(query as CFDictionary, update) }
        }
        guard status == errSecSuccess else { throw CoreHostFailure(.other) }
    }

    func delete(_ key: String) throws {
        let status = SecItemDelete(query(for: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CoreHostFailure(.other) }
    }

    private func query(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }
}
