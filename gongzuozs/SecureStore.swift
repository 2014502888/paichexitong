import Foundation
import Security

/// 敏感串存储：优先 Keychain，Keychain 不可用时自动回退 UserDefaults。
///
/// 背景：账号、密码、登录态、Cookie、内网 sessionId 原来是明文存 UserDefaults（plist 可直接读）。
/// 这里做一层 Keychain 封装，并带"老数据迁移"：第一次读到旧的 UserDefaults 值会搬进 Keychain，
/// 只有写入成功才删除旧值，所以即使设备上 Keychain 不可用（未签名/权限异常）也不会丢登录态。
enum SecureStore {
    private static let service = "com.gongzuozhushou.secure"

    /// 写 Keychain。返回是否成功，调用方据此决定要不要回退 UserDefaults。
    @discardableResult
    static func set(_ value: String, for key: String) -> Bool {
        if value.isEmpty { return remove(key) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func remove(_ key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// 保存：Keychain 成功就清掉明文旧值；失败则回退 UserDefaults，保证功能不断
    static func save(_ value: String, for key: String) {
        if set(value, for: key) {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    /// 读取 + 迁移：Keychain 优先；没有再读 UserDefaults 并尝试搬过去（成功才删旧值）
    static func migrated(_ key: String) -> String? {
        if let value = get(key), !value.isEmpty { return value }
        guard let legacy = UserDefaults.standard.string(forKey: key), !legacy.isEmpty else { return nil }
        if set(legacy, for: key) {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return legacy
    }

    /// 彻底删除（两处一起删）
    static func delete(_ key: String) {
        remove(key)
        UserDefaults.standard.removeObject(forKey: key)
    }
}
