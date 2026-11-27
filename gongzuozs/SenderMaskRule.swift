import Foundation

// MARK: - 寄件人信息脱敏规则
//
// 只存「哪一项、从第几位、到第几位打星号」这类规则，不存任何具体文字。
// 打印面单时才拿当前存着的寄件人信息去套规则，所以：
//   - 改了寄件人信息，规则自动套到新内容上；
//   - 关掉总开关只打原文，规则留在本地；
//   - 三项各自独立，可以只遮手机、只遮姓名，或者都不遮。

/// 单项脱敏规则：从第 from 位到第 to 位替换成 *（从 1 开始，按字符数计）
struct MaskRange: Codable, Equatable {
    var enabled: Bool = false
    /// 起始位，1 开始；小于 1 按 1 处理
    var from: Int = 1
    /// 结束位，超出实际长度自动截到末尾
    var to: Int = 99

    /// 套用规则：只换指定区间，整体长度不变
    func apply(_ text: String) -> String {
        guard enabled else { return text }
        let chars = Array(text)
        guard !chars.isEmpty else { return text }
        let start = max(1, from)
        let end = min(chars.count, to)
        guard start <= end else { return text }
        var out = chars
        for i in (start - 1)...(end - 1) {
            out[i] = "*"
        }
        return String(out)
    }

    /// 规则的人话描述，给界面标题用
    var caption: String {
        guard enabled else { return "不加密" }
        let start = max(1, from)
        if to >= 99 { return "第 \(start) 位到末尾" }
        return "第 \(start) 位到第 \(max(start, to)) 位"
    }
}

/// 寄件人三项脱敏规则
struct SenderMaskRule: Codable, Equatable {
    var name = MaskRange(enabled: true, from: 2, to: 99)
    var mobile = MaskRange(enabled: true, from: 4, to: 7)
    /// 地址按面单上那一整行算位（省 + 市 + 区 + 详细地址），默认不遮
    var address = MaskRange(enabled: false, from: 7, to: 99)

    static let storeKey = "waybill.senderMaskRule.v1"

    static func load() -> SenderMaskRule {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let rule = try? JSONDecoder().decode(SenderMaskRule.self, from: data) else {
            return SenderMaskRule()
        }
        return rule
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: SenderMaskRule.storeKey)
    }
}
