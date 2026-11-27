import Foundation

/// 电商标快（8 开头）走邮政 AMP 新接口
/// 协议来源：PC 端「邮政寄递打单」yzjddy.exe 常量区 + Frida 抓包，2026-11-27 实测出号
/// - 地址：https://api.ems.com.cn/amp-prod-api/f/amp/api/open
/// - 整包 SM4-ECB 加密，密钥 base64 = dWpCTU5kOWkxU1BoTFpRUA==
/// - 明文 = JSON + 密钥的 base64 串，再 PKCS7 填充，外层 |$4| + base64
enum AmpWaybillService {

    static let endpoint = "https://api.ems.com.cn/amp-prod-api/f/amp/api/open"
    static let apiCode = "020003"
    static let authorization = "SQLfw5V74e9zT7Vz"
    static let keyBase64 = "dWpCTU5kOWkxU1BoTFpRUA=="
    static let userAgent = "Dalvik/2.1.0 (Linux; U; Android 8.1.0; NLS-MT90 Build/O11019)"

    private static var keyData: Data { Data(base64Encoded: keyBase64) ?? Data() }

    private static func escape(_ s: String) -> String {
        var out = s
        out = out.replacingOccurrences(of: "\\", with: "\\\\")
        out = out.replacingOccurrences(of: "\"", with: "\\\"")
        out = out.replacingOccurrences(of: "\n", with: "\\n")
        out = out.replacingOccurrences(of: "\r", with: "\\r")
        return out
    }

    /// 内层报文，字段顺序与 exe 模板逐字对齐（数组、驼峰、receiver 在前）
    static func makeJSON(bizProductNo: Int, serialNo: String, sender: SenderProfile, receiver: ReceiverEntry) -> String {
        let receiverJson = "{\"name\":\"\(escape(receiver.name))\","
            + "\"phone\":\"\(escape(receiver.mobile))\",\"mobile\":\"\(escape(receiver.mobile))\","
            + "\"prov\":\"\(escape(receiver.prov))\", \"city\":\"\(escape(receiver.city))\","
            + "\"county\":\"\(escape(receiver.county))\",\"address\":\"\(escape(receiver.address))\",\"postCode\":\"\"}"
        let senderJson = "{\"name\":\"\(escape(sender.name))\","
            + "\"phone\":\"\(escape(sender.mobile))\",\"mobile\":\"\(escape(sender.mobile))\","
            + "\"prov\":\"\(escape(sender.prov))\", \"city\":\"\(escape(sender.city))\","
            + "\"county\":\"\(escape(sender.county))\",\"address\":\"\(escape(sender.address))\",\"postCode\":\"\"}"
        return "[{\"bizProductNo\":\"\(bizProductNo)\",\"contentsAttribute\":\"3\","
            + "\"ecommerceUserId\":\"xyd\",\"logisticsOrderNo\":\"\(serialNo)\","
            + "\"receiver\":\(receiverJson),\"sender\":\(senderJson)}]"
    }

    static func encrypt(_ plain: String) -> String {
        let raw = Data((plain + keyBase64).utf8)
        let cipher = SM4.encryptECB(SM4.pkcs7Pad(raw), key: keyData)
        return "|$4|" + cipher.base64EncodedString()
    }

    static func take(bizProductNo: Int, sender: SenderProfile, receiver: ReceiverEntry) async throws -> WaybillTakeResult {
        guard SM4.selfTestPassed else {
            throw WaybillError.message("SM4 自检未通过，已中止取号")
        }
        guard sender.isValid else { throw WaybillError.message("请先完善寄件人信息") }
        guard receiver.isReadyToTake else { throw WaybillError.message("收件人姓名、手机、省市区、地址不能为空") }

        let serialNo = PostalWaybillService.makeSerialNo()
        let json = makeJSON(bizProductNo: bizProductNo, serialNo: serialNo, sender: sender, receiver: receiver)

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "Asia/Shanghai")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let timeStamp = fmt.string(from: Date())

        var parts: [String] = []
        parts.append("apiCode=" + PostalWaybillService.formEncode(apiCode))
        parts.append("senderNo=" + PostalWaybillService.formEncode(sender.senderNo))
        parts.append("authorization=" + PostalWaybillService.formEncode(authorization))
        parts.append("msgType=0")
        parts.append("version=" + PostalWaybillService.formEncode("V1.0.0"))
        parts.append("timeStamp=" + PostalWaybillService.formEncode(timeStamp))
        parts.append("logitcsInterface=" + PostalWaybillService.formEncode(encrypt(json)))
        let body = parts.joined(separator: "&")

        guard let url = URL(string: endpoint) else {
            throw WaybillError.message("电商标快取号地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html, */*", forHTTPHeaderField: "Accept")
        request.httpBody = Data(body.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw WaybillError.message("取号请求失败（HTTP 状态异常）")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WaybillError.message("返回内容无法解析")
        }
        let retCode = (root["retCode"] as? String) ?? ""
        let retMsg = (root["retMsg"] as? String) ?? ""
        guard retCode == "00000" else {
            throw WaybillError.message("取号失败：\(retCode) \(retMsg)")
        }

        // retBody 是被转义成字符串的 JSON，需要二次解析
        var bodyObj: [String: Any] = [:]
        if let text = root["retBody"] as? String,
           let inner = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: inner) as? [String: Any] {
            bodyObj = obj
        } else if let obj = root["retBody"] as? [String: Any] {
            bodyObj = obj
        }

        let waybill = (bodyObj["waybillNo"] as? String) ?? ""
        guard !waybill.isEmpty else {
            throw WaybillError.message("取号失败：未返回单号 \(retMsg)")
        }
        return WaybillTakeResult(
            waybillNo: waybill,
            routeCode: (bodyObj["routeCode"] as? String) ?? "",
            markDestinationCode: (bodyObj["markDestinationCode"] as? String) ?? "",
            packageCodeName: (bodyObj["packageCodeName"] as? String) ?? ""
        )
    }
}
