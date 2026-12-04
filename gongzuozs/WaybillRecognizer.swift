import Foundation

// MARK: - 收件人文本识别：「姓名[尾数] / 手机号 / 省市区地址」粘贴自动拆字段

enum WaybillRecognizer {

    private static let extPattern = "\\[(\\d{3,6})\\]|[（(](\\d{3,6})[)）]"
    private static let namePattern = "^[\\u4e00-\\u9fa5·]{2,10}$"
    private static let phonePattern = "1[3-9]\\d{9}"
    /// 单号行：行首 13 位数字（首位 1/8/9），后面不能紧跟数字（防止 14 位被截成 13 位）
    private static let mailPattern = "^([189]\\d{12})(?!\\d)"

    private struct MailHit {
        var num: String
        var remark: String
    }

    /// 一段 = 一条收件人的原始行；start 是这段第一行在全文里的行号，用来给单号找归属
    private struct Segment {
        var lines: [String]
        var start: Int
        var mail: MailHit?
    }

    private enum LineKind {
        case mail(MailHit)
        case address
        case name
        case other
    }

    /// 支持多段：空行分段；没有空行时按「姓名[尾数]」行作为新段起点。
    /// 单号行（13 位，1/8/9 开头）不单独成段：挂到它后面最近的收件人，后面没有就挂前一条；
    /// 行尾剩下的文字当内件备注。
    static func parseBlocks(_ raw: String) -> [ReceiverEntry] {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }

        var segments: [Segment] = []
        var current: [String] = []
        var currentStart = 0
        /// 当前段里已经有姓名行，再遇到姓名行才算下一条收件人；
        /// 地址写在姓名前面时不会把地址单独切成一条
        var currentHasName = false
        /// 单号行单独记下来，等分段结束后再按位置分配
        var mailLines: [(index: Int, hit: MailHit)] = []

        func flushCurrent() {
            guard !current.isEmpty else { return }
            segments.append(Segment(lines: current, start: currentStart, mail: nil))
            current = []
            currentHasName = false
        }

        for (i, line) in lines.enumerated() {
            if line.isEmpty {
                flushCurrent()
                continue
            }
            switch kind(line) {
            case .mail(let mail):
                mailLines.append((i, mail))
            case .name:
                if currentHasName { flushCurrent() }
                if current.isEmpty { currentStart = i }
                current.append(line)
                currentHasName = true
            default:
                if current.isEmpty { currentStart = i }
                current.append(line)
            }
        }
        flushCurrent()

        // 单号归属：优先挂到它后面最近的一条收件人；后面没有就挂前一条；一条都没有才单独成条
        for item in mailLines {
            if let idx = segments.firstIndex(where: { $0.start > item.index }) {
                if segments[idx].mail == nil { segments[idx].mail = item.hit }
            } else if let last = segments.indices.last {
                if segments[last].mail == nil { segments[last].mail = item.hit }
            } else {
                segments.append(Segment(lines: [], start: item.index, mail: item.hit))
            }
        }

        return segments.compactMap { parseOne($0.lines, mail: $0.mail) }
    }

    // MARK: - 行分类（单号 → 省市区地址 → 姓名；手机号行会自然落到 other，不参与切段）

    private static func kind(_ line: String) -> LineKind {
        if let mail = mailHit(line) { return .mail(mail) }
        let clean = removeMarks(line, mobile: "")
        if isAreaLine(clean) { return .address }
        if clean.range(of: namePattern, options: .regularExpression) != nil { return .name }
        return .other
    }

    /// 13 位单号行：行首数字段就是完整单号，后面不是数字；剩余文字当内件备注
    private static func mailHit(_ line: String) -> MailHit? {
        let ns = line as NSString
        guard let regex = try? NSRegularExpression(pattern: mailPattern),
              let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let num = ns.substring(with: m.range(at: 1))
        let remark = ns.substring(from: m.range.location + m.range.length)
            .trimmingCharacters(in: .whitespaces)
        return MailHit(num: num, remark: remark)
    }

    /// 能拆出省/市/区县才算地址行，避免把「9841598115284外箱破损…」这种长行当地址
    private static func isAreaLine(_ text: String) -> Bool {
        let m = WaybillAreaParser.shared.parse(text)
        return !m.prov.isEmpty || !m.city.isEmpty || !m.county.isEmpty
    }

    private static func parseOne(_ lines0: [String], mail: MailHit?) -> ReceiverEntry? {
        let lines = lines0
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var entry = ReceiverEntry()
        entry.waybillNo = mail?.num ?? ""

        guard !lines.isEmpty else {
            // 只有单号的一条：单号算已生成，姓名/电话/地址留给用户点进去补
            return entry.waybillNo.isEmpty ? nil : entry
        }

        let block = lines.joined(separator: "\n")
        let ns = block as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        // 虚拟号尾数：第一个 [2657] / （2657） / (2657)
        var phoneExt: String?
        if let regex = try? NSRegularExpression(pattern: extPattern) {
            for match in regex.matches(in: block, range: fullRange) {
                for index in 1..<match.numberOfRanges {
                    let range = match.range(at: index)
                    if range.location != NSNotFound {
                        phoneExt = ns.substring(with: range)
                        break
                    }
                }
                if phoneExt != nil { break }
            }
        }

        // 手机号：第一个 11 位号
        var mobile = ""
        if let regex = try? NSRegularExpression(pattern: phonePattern),
           let match = regex.firstMatch(in: block, range: fullRange) {
            mobile = ns.substring(with: match.range)
        }

        // 姓名：第一行去掉 [尾数] 和手机号后是 2–10 个汉字
        var name = ""
        for line in lines {
            let clean = removeMarks(line, mobile: mobile)
            if clean.range(of: namePattern, options: .regularExpression) != nil {
                name = clean
                break
            }
        }

        // 地址：优先取能拆出省市区的行（多行都能拆时取最长的），都拆不出再退回最长行
        var addressLine = ""
        var area = AreaMatch()
        for line in lines {
            let clean = removeMarks(line, mobile: mobile)
            guard isAreaLine(clean) else { continue }
            if clean.count > addressLine.count {
                addressLine = clean
                area = WaybillAreaParser.shared.parse(clean)
            }
        }
        if addressLine.isEmpty {
            for line in lines {
                let clean = removeMarks(line, mobile: mobile)
                if clean.count > addressLine.count { addressLine = clean }
            }
            area = WaybillAreaParser.shared.parse(addressLine)
        }

        entry.name = name
        entry.mobile = mobile
        entry.phoneExt = phoneExt
        entry.prov = area.prov
        entry.city = area.city
        entry.county = area.county
        entry.address = area.detail
        // 内件：单号行后面的备注；已经有内件内容就不覆盖
        if entry.skuName.isEmpty, let remark = mail?.remark, !remark.isEmpty {
            entry.skuName = remark
        }
        return entry
    }

    private static func removeMarks(_ line: String, mobile: String) -> String {
        var text = line
        if let regex = try? NSRegularExpression(pattern: extPattern) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        if !mobile.isEmpty {
            text = text.replacingOccurrences(of: mobile, with: "")
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
