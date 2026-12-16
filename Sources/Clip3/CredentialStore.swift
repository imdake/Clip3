import Foundation
import Security

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 按服务配置 ID 存取密钥。界面编辑已有服务时不回填密钥，测试可注入独立的内存实现。
protocol CredentialStore {
    /// 没有保存凭证时返回空字符串。访问被拒绝或数据无法解码时抛错，
    /// 避免调用方将钥匙串故障误判为无需鉴权。
    func read(_ id: UUID) throws -> String
    func save(_ key: String, for id: UUID) throws

    /// 允许删除尚未保存凭证的服务，例如无需密钥的本地模型。
    func remove(_ id: UUID) throws
}

/// 每个服务配置在 macOS 钥匙串中对应一项通用密码。
struct KeychainCredentialStore: CredentialStore {
    // 服务名隔离应用，账户名隔离各个模型配置。读取、更新、删除都使用同一个查询，
    // 即使配置 UUID 相同，也不会回退查找或修改旧应用保存的凭证。
    static let service = Clip3Identity.bundleIdentifier + ".ai"

    private func query(_ id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service, kSecAttrAccount as String: id.uuidString,
        ]
    }

    func read(_ id: UUID) throws -> String {
        var query = query(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw CredentialError(status)
        }
        return key
    }

    /// 先更新已有项，仅在明确查无此项时新增。更新失败时保留原项，
    /// 避免先删除再新增导致可用凭证丢失。
    func save(_ key: String, for id: UUID) throws {
        let data = Data(key.utf8)
        let status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var query = query(id)
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let adding = SecItemAdd(query as CFDictionary, nil)
            guard adding == errSecSuccess else { throw CredentialError(adding) }
        } else if status != errSecSuccess {
            throw CredentialError(status)
        }
    }

    func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CredentialError(status) }
    }
}

/// 错误描述仅包含系统状态码，避免携带查询字典或密钥内容。
private struct CredentialError: LocalizedError {
    let status: OSStatus
    init(_ status: OSStatus) { self.status = status }
    var errorDescription: String? { L("无法访问 macOS Keychain（%@），请检查授权或重试。", String(describing: status)) }
}
