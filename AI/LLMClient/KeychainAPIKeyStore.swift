import Foundation
import Security
import os
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 系统钥匙串 API Key 存取器（D11：密钥绝不落入代码、仓库或工程包）。
public enum KeychainAPIKeyStore {

    private static let logger = Logger(subsystem: "local.focuscut.ai", category: "KeychainAPIKeyStore")

    public enum KeychainError: Error, LocalizedError, Sendable {
        case unexpectedStatus(OSStatus)
        case invalidEncoding

        public var errorDescription: String? {
            switch self {
            case .unexpectedStatus(let status):
                return "系统钥匙串访问失败（OSStatus=\(status)）"
            case .invalidEncoding:
                return "API Key 无法按 UTF-8 编码"
            }
        }
    }

    /// 原子更新或新增 API Key：先尝试原地 `SecItemUpdate`，避免先删后加失败丢失旧 Key。
    public static func save(key: String, account: String = "default") throws {
        guard let data = key.data(using: .utf8) else {
            throw KeychainError.invalidEncoding
        }

        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: AppConstants.llmKeychainService,
            kSecAttrAccount: account
        ]
        let attributesToUpdate: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData] = data
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }

    /// 读取 API Key：缺失返回 `nil`，钥匙串锁定/拒绝访问等真实错误显式抛出。
    public static func loadThrowing(account: String = "default") throws -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: AppConstants.llmKeychainService,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidEncoding
        }
        return value
    }

    public static func load(account: String = "default") -> String? {
        do {
            return try loadThrowing(account: account)
        } catch {
            logger.error("读取钥匙串 Key 失败：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    public static func deleteThrowing(account: String = "default") throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: AppConstants.llmKeychainService,
            kSecAttrAccount: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public static func delete(account: String = "default") {
        do {
            try deleteThrowing(account: account)
        } catch {
            logger.error("删除钥匙串 Key 失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
