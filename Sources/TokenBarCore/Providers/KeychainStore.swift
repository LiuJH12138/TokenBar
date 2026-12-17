import Foundation
import Security
import Synchronization

protocol KeychainBackend: Sendable {
    func read(_ query: [String: Any]) -> (OSStatus, Data?)
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus
    func add(_ item: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

private struct SystemKeychain: KeychainBackend {
    func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, values as CFDictionary)
    }

    func add(_ item: [String: Any]) -> OSStatus { SecItemAdd(item as CFDictionary, nil) }
    func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}

enum KeychainError: LocalizedError, Equatable {
    case cancelled, denied, locked, corrupted, unavailable, other(OSStatus)

    var message: String {
        switch self {
        case .cancelled: "已取消钥匙串访问。"
        case .denied: "没有访问钥匙串凭证的权限，请检查访问控制。"
        case .locked: "请解锁钥匙串或允许访问后重试。"
        case .corrupted: "钥匙串凭证已损坏，请重新导入。"
        case .unavailable: "钥匙串暂不可用，请稍后重试。"
        case .other(let status): "钥匙串操作失败（\(status)）。"
        }
    }
    var errorDescription: String? { message }
}

public struct KeychainStore: Sendable {
    private let service: String
    private let backend: any KeychainBackend
    private let writeLock: NSLock
    private static let writeLocks = Mutex(NSMapTable<NSString, NSLock>.strongToWeakObjects())

    public init(service: String = "TokenBar.GeminiOAuth") {
        self.init(service: service, backend: SystemKeychain())
    }

    init(service: String, backend: any KeychainBackend) {
        self.service = service
        self.backend = backend
        self.writeLock = Self.writeLocks.withLock { locks in
            if let existing = locks.object(forKey: service as NSString) { return existing }
            let lock = NSLock()
            locks.setObject(lock, forKey: service as NSString)
            return lock
        }
    }

    // The ad-hoc app uses the default macOS file keychain without an access-group entitlement.
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "access_token"]
    }

    public func readToken() throws -> String? {
        var search = query
        search[kSecReturnData as String] = true
        let (status, result) = backend.read(search)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result, let token = nonempty(String(data: data, encoding: .utf8)) else {
            throw KeychainError.corrupted
        }
        return token
    }

    public func saveToken(_ token: String) throws {
        guard let token = nonempty(token) else { throw URLError(.userAuthenticationRequired) }
        let values: [String: Any] = [kSecValueData as String: Data(token.utf8),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        try writeLock.withLock {
            var status = backend.update(query, values: values)
            if status == errSecItemNotFound {
                status = backend.add(query.merging(values) { _, new in new })
                // Another process may have inserted the same item after our update.
                if status == errSecDuplicateItem { status = backend.update(query, values: values) }
            }
            try check(status)
        }
    }

    public func deleteToken() throws {
        try writeLock.withLock {
            let status = backend.delete(query)
            if status != errSecItemNotFound { try check(status) }
        }
    }

    private func check(_ status: OSStatus) throws(KeychainError) {
        switch status {
        case errSecSuccess: return
        case errSecUserCanceled: throw .cancelled
        case errSecAuthFailed, errSecMissingEntitlement, errSecNoAccessForItem, errSecWrPerm, errSecReadOnly:
            throw .denied
        case errSecInteractionNotAllowed, errSecInteractionRequired: throw .locked
        case errSecDecode, errSecInvalidKeychain: throw .corrupted
        case errSecNotAvailable, errSecNoSuchKeychain, errSecNoDefaultKeychain: throw .unavailable
        default: throw .other(status)
        }
    }
}
