import Foundation

// MARK: - 收件人文本识别：「姓名[尾数] / 手机号 / 省市区地址」粘贴自动拆字段

enum WaybillRecognizer {

    private static let extPattern = "\\[(\\d{3,6})\\]|[（(](\\d{3,6})[)）]"
    private static let namePattern = "^[\\u4e00-\\u9fa5·]{2,10}$"
    private static let phonePattern = "1[3-9]\\d{9}"

    /// 支持多段：空行分段；没有空行时按「姓名[尾数]」行作为新段起点
    static func parseBlocks(_ raw: String) -> [ReceiverEntry] {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }

        var blocks: [String] = []
        var current: [String] = []
        for line in lines {
            if line.isEmpty {
                if !current.isEmpty {
                    blocks.append(current.joined(separator: "\n"))
                    current = []
                }
                continue
            }
            if isNameLine(line) && !current.isEmpty {
                blocks.append(current.joined(separator: "\n"))
                current = []
            }
            current.append(line)
        }
        if !current.isEmpty {
            blocks.append(current.joined(separator: "\n"))
        }
        return blocks.compactMap { parseOne($0) }
    }

    static func parseOne(_ block: String) -> ReceiverEntry? {
        let lines = block.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }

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

        // 地址：去掉标记后最长的一行
        var addressLine = ""
        for line in lines {
            let clean = removeMarks(line, mobile: mobile)
            if clean.count > addressLine.count { addressLine = clean }
        }

        let area = WaybillAreaParser.shared.parse(addressLine)
        var entry = ReceiverEntry()
        entry.name = name
        entry.mobile = mobile
        entry.phoneExt = phoneExt
        entry.prov = area.prov
        entry.city = area.city
        entry.county = area.county
        entry.address = area.detail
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

    private static func isNameLine(_ line: String) -> Bool {
        let clean = removeMarks(line, mobile: "")
        return clean.range(of: namePattern, options: .regularExpression) != nil
    }
}
