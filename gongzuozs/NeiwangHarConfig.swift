import Foundation

class NeiwangHarConfig {
    static let shared = NeiwangHarConfig()

    var sessionId: String = ""
    var userAgent: String = ""
    var userId: String = ""   // 🆕 HAR 解析出的工号（查询与工单同工号两用）
    var userName: String = "" // 🆕 HAR 响应解析出的姓名（如 吴安乐），无则空

    private let defaults = UserDefaults.standard

    func load() {
        // sessionId 是内网会话凭据，走 Keychain（旧明文数据首次读取时自动迁移）
        sessionId = SecureStore.migrated("sessionId") ?? ""
        userAgent = defaults.string(forKey: "userAgent") ?? ""
        userId = defaults.string(forKey: "userId") ?? ""
        userName = defaults.string(forKey: "userName") ?? ""
    }

    func save(sessionId: String, userAgent: String, userId: String = "", userName: String = "") {
        self.sessionId = sessionId
        self.userAgent = userAgent
        self.userId = userId
        self.userName = userName
        SecureStore.save(sessionId, for: "sessionId")
        defaults.set(userAgent, forKey: "userAgent")
        defaults.set(userId, forKey: "userId")
        defaults.set(userName, forKey: "userName")
    }

    var isConfigured: Bool {
        !sessionId.isEmpty
    }

    var isIOS: Bool {
        userAgent.contains("iPhone")
    }
}
