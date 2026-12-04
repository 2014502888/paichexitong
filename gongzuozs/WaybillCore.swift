import Foundation
import CryptoKit
import Combine

// MARK: - 单号生成：数据模型、持久化、邮政取号（EIS / AMP 两套接口）

enum WaybillProduct: String, CaseIterable, Codable, Identifiable {
    case parcel      // 快递包裹，单号 9 开头，base_product_no = 2
    case standard    // 标准快递，单号 1 开头，base_product_no = 1
    case ecommerce   // 电商标快，单号 8 开头，走 AMP 新接口（SM4 加密）

    var id: String { rawValue }

    var title: String {
        switch self {
        case .parcel: return "快递包裹"
        case .standard: return "标准快递"
        case .ecommerce: return "电商标快"
        }
    }

    var detail: String {
        switch self {
        case .parcel: return "快递包裹 9 开头"
        case .standard: return "标准快递 1 开头"
        case .ecommerce: return "电商标快 8 开头"
        }
    }

    var templateKey: String {
        switch self {
        case .parcel: return "YZKB_130_TY"
        case .standard: return "EMS_130_TY"
        case .ecommerce: return "DSBK_130_TY"
        }
    }

    /// 旧 EIS 接口的 base_product_no；电商标快走 AMP，这条为 nil
    var baseProductNo: String? {
        switch self {
        case .parcel: return "2"
        case .standard: return "1"
        case .ecommerce: return nil
        }
    }

    /// AMP 新接口的 bizProductNo，实测 10 = 电商标快
    var ampBizProductNo: Int? {
        switch self {
        case .ecommerce: return 10
        case .parcel, .standard: return nil
        }
    }

    var autoTakeEnabled: Bool { baseProductNo != nil || ampBizProductNo != nil }
}

struct SenderProfile: Codable, Equatable {
    static let defaultSenderNo = "1100079970565"
    static let defaultKey = "c410ff1d7d019db31a16147acbf599b9"
    static let defaultEndpoint = "http://211.156.195.180/eis-itf-webext/interface"
    /// 电商标快（8 开头）走 AMP 加密接口，这三个是它的默认参数
    static let defaultAmpEndpoint = "https://api.ems.com.cn/amp-prod-api/f/amp/api/open"
    static let defaultAmpAuthorization = "SQLfw5V74e9zT7Vz"
    static let defaultAmpKeyBase64 = "dWpCTU5kOWkxU1BoTFpRUA=="
    /// 电商标快的协议客户代码单独存，跟 1/9 开头分开，改一边不影响另一边
    static let defaultAmpSenderNo = "1100079970565"

    var name: String = ""
    var mobile: String = ""
    var prov: String = ""
    var city: String = ""
    var county: String = ""
    var address: String = ""
    var senderNo: String = SenderProfile.defaultSenderNo
    var ampSenderNo: String = SenderProfile.defaultAmpSenderNo
    var key: String = SenderProfile.defaultKey
    var endpoint: String = SenderProfile.defaultEndpoint
    var ampEndpoint: String = SenderProfile.defaultAmpEndpoint
    var ampAuthorization: String = SenderProfile.defaultAmpAuthorization
    var ampKeyBase64: String = SenderProfile.defaultAmpKeyBase64

    init() {}

    private enum CodingKeys: String, CodingKey {
        case name, mobile, prov, city, county, address, senderNo, key, endpoint
        case ampSenderNo, ampEndpoint, ampAuthorization, ampKeyBase64
    }

    /// 自定义解码：老数据没有 amp* 三个键，缺键时回落到默认值，不能整体解崩
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        mobile = try c.decodeIfPresent(String.self, forKey: .mobile) ?? ""
        prov = try c.decodeIfPresent(String.self, forKey: .prov) ?? ""
        city = try c.decodeIfPresent(String.self, forKey: .city) ?? ""
        county = try c.decodeIfPresent(String.self, forKey: .county) ?? ""
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
        senderNo = try c.decodeIfPresent(String.self, forKey: .senderNo) ?? SenderProfile.defaultSenderNo
        ampSenderNo = try c.decodeIfPresent(String.self, forKey: .ampSenderNo) ?? SenderProfile.defaultAmpSenderNo
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? SenderProfile.defaultKey
        endpoint = try c.decodeIfPresent(String.self, forKey: .endpoint) ?? SenderProfile.defaultEndpoint
        ampEndpoint = try c.decodeIfPresent(String.self, forKey: .ampEndpoint) ?? SenderProfile.defaultAmpEndpoint
        ampAuthorization = try c.decodeIfPresent(String.self, forKey: .ampAuthorization)
            ?? SenderProfile.defaultAmpAuthorization
        ampKeyBase64 = try c.decodeIfPresent(String.self, forKey: .ampKeyBase64)
            ?? SenderProfile.defaultAmpKeyBase64
    }

    var fullAddress: String {
        var parts: [String] = []
        for p in [prov, city, county] where !p.isEmpty { parts.append(p) }
        var tail = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // 详细地址已含省市区时不重复拼接
        if tail.hasPrefix(prov) || tail.hasPrefix(city) {
            return tail
        }
        if !tail.isEmpty { parts.append(tail) }
        // 省市区和详细地址直接连起来，中间不留空格，面单一行能多放两个字
        return parts.joined()
    }

    var isValid: Bool {
        // 区县必填：邮政按省/市/区县算分拣码，缺区县精度只到市级
        !name.isEmpty && !mobile.isEmpty && !prov.isEmpty && !city.isEmpty && !county.isEmpty
            && !address.isEmpty && !senderNo.isEmpty
    }
}

struct ReceiverEntry: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String = ""
    var mobile: String = ""
    /// 虚拟号分机尾数（如 17269040234 的 2657），取号只传主号，面单显示「主号转尾数」
    var phoneExt: String? = nil
    var prov: String = ""
    var city: String = ""
    var county: String = ""
    var address: String = ""
    var skuName: String = ""
    var product: WaybillProduct = .parcel
    var waybillNo: String = ""
    var routeCode: String = ""
    var markDest: String = ""
    /// 成功取到单号的时间（已生成行显示用），旧数据没有就是 nil
    var createdAt: Date? = nil

    var fullAddress: String {
        var parts: [String] = []
        for p in [prov, city, county] where !p.isEmpty { parts.append(p) }
        let tail = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if tail.hasPrefix(prov) || tail.hasPrefix(city) {
            return tail
        }
        if !tail.isEmpty { parts.append(tail) }
        // 省市区和详细地址直接连起来，中间不留空格，面单一行能多放两个字
        return parts.joined()
    }

    /// 面单/导出显示用：有分机尾数时拼成「主号转尾数」
    var displayMobile: String {
        if let ext = phoneExt?.trimmingCharacters(in: .whitespacesAndNewlines), !ext.isEmpty {
            return mobile + "转" + ext
        }
        return mobile
    }

    /// 手机必须是完整的 11 位（1 开头）。平台给的脱敏号「135********」
    /// 只有前 3 位，不算有手机：取号接口不认，取号也会失败
    var hasValidMobile: Bool {
        let m = mobile.trimmingCharacters(in: .whitespacesAndNewlines)
        return m.range(of: "^1[3-9]\\d{9}$", options: .regularExpression) != nil
    }

    /// 取号必填：姓名、手机、省市区（三项都要）、详细地址。
    /// 生成按钮置灰、批量勾选、接口校验三处共用这一个判断
    var isReadyToTake: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasValidMobile
            && !prov.isEmpty && !city.isEmpty && !county.isEmpty
            && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct WaybillRecord: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var product: WaybillProduct = .parcel
    var waybillNo: String = ""
    var routeCode: String = ""
    var markDest: String = ""
    var receiver: ReceiverEntry = ReceiverEntry()
    var sender: SenderProfile = SenderProfile()
}

struct WaybillTakeResult {
    let waybillNo: String
    let routeCode: String
    let markDestinationCode: String
    let packageCodeName: String
}

enum WaybillError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

// MARK: - 本地存储（UserDefaults + Codable，体积很小）

final class WaybillStore: ObservableObject {
    static let shared = WaybillStore()

    @Published var sender: SenderProfile {
        didSet { saveSender() }
    }
    /// 收件人列表：未取号的在「待生成」，取到单号的进「已生成」，一份数据两个区共用
    @Published var receivers: [ReceiverEntry] {
        didSet { saveReceivers() }
    }

    private let senderKey = "waybill.sender.v1"
    private let receiversKey = "waybill.receivers.v1"
    /// 批量取号期间挂起自动保存：不然每改一条都要把整份列表编码写一次盘
    var saveSuspended = false

    private init() {
        let defaults = UserDefaults.standard
        var cleanedDefaultArea = false
        if let data = defaults.data(forKey: senderKey),
           let decoded = try? JSONDecoder().decode(SenderProfile.self, from: data) {
            var s = decoded
            // 老版本把省/市默认写死成福建省泉州市。姓名、手机、区县、详细地址都没填时，
            // 这两个只是历史默认值，不算用户设置，清掉显示成未设置
            if s.name.isEmpty, s.mobile.isEmpty, s.address.isEmpty, s.county.isEmpty,
               s.prov == "福建省", s.city == "泉州市" {
                s.prov = ""
                s.city = ""
                cleanedDefaultArea = true
            }
            sender = s
        } else {
            sender = SenderProfile()
        }
        if let data = defaults.data(forKey: receiversKey),
           let decoded = try? JSONDecoder().decode([ReceiverEntry].self, from: data) {
            receivers = decoded
        } else {
            receivers = []
        }
        if cleanedDefaultArea { saveSender() }
    }

    private func saveSender() {
        guard let data = try? JSONEncoder().encode(sender) else { return }
        UserDefaults.standard.set(data, forKey: senderKey)
    }

    private func saveReceivers() {
        guard !saveSuspended else { return }
        guard let data = try? JSONEncoder().encode(receivers) else { return }
        UserDefaults.standard.set(data, forKey: receiversKey)
    }

    /// 批量结束后手工落一次盘，配合 saveSuspended 用；顺带把挂起开关复位，防止异常中断后一直不存盘
    func flushReceivers() {
        saveSuspended = false
        guard let data = try? JSONEncoder().encode(receivers) else { return }
        UserDefaults.standard.set(data, forKey: receiversKey)
    }
}

// MARK: - 邮政取号（EIS 旧接口，HTTP 明文，签名 = base64(hex(SHA256(json+key)))）

enum PostalWaybillService {

    static func makeSerialNo() -> String {
        let now = Date()
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "Asia/Shanghai")
        fmt.dateFormat = "yyyyMMddHHmmss"
        let ms = Int((now.timeIntervalSince1970 - floor(now.timeIntervalSince1970)) * 1000)
        let seq = Int.random(in: 0...99999)
        return "JJYZ" + fmt.string(from: now) + String(format: "%03d", ms) + String(format: "%05d", seq)
    }

    static func makeLogisticsInterface(serialNo: String, sender: SenderProfile, receiver: ReceiverEntry, productNo: String) -> String {
        let createdFmt = DateFormatter()
        createdFmt.locale = Locale(identifier: "en_US_POSIX")
        createdFmt.timeZone = TimeZone(identifier: "Asia/Shanghai")
        createdFmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let created = createdFmt.string(from: Date())

        func esc(_ s: String) -> String {
            var out = s
            out = out.replacingOccurrences(of: "\\", with: "\\\\")
            out = out.replacingOccurrences(of: "\"", with: "\\\"")
            out = out.replacingOccurrences(of: "\n", with: "\\n")
            out = out.replacingOccurrences(of: "\r", with: "\\r")
            return out
        }
        let senderJson = "{\"name\":\"\(esc(sender.name))\",\"mobile\":\"\(esc(sender.mobile))\",\"prov\":\"\(esc(sender.prov))\",\"city\":\"\(esc(sender.city))\",\"county\":\"\(esc(sender.county))\",\"address\":\"\(esc(sender.address))\"}"
        let receiverJson = "{\"name\":\"\(esc(receiver.name))\",\"mobile\":\"\(esc(receiver.mobile))\",\"prov\":\"\(esc(receiver.prov))\",\"city\":\"\(esc(receiver.city))\",\"county\":\"\(esc(receiver.county))\",\"address\":\"\(esc(receiver.address))\"}"

        return "{\"OrderNormal\":{\"created_time\":\"\(created)\",\"ecommerce_user_id\":\"XYD\",\"sender_no\":\"\",\"logistics_order_no\":\"\(serialNo)\",\"one_bill_flag\":\"0\",\"base_product_no\":\"\(productNo)\",\"sender\":\(senderJson),\"receiver\":\(receiverJson)}}"
    }

    static func makeSignature(json: String, key: String) -> String {
        let digest = SHA256.hash(data: Data((json + key).utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let b64 = Data(hex.utf8).base64EncodedString()
        var lines: [String] = []
        var idx = b64.startIndex
        while idx < b64.endIndex {
            let end = b64.index(idx, offsetBy: 76, limitedBy: b64.endIndex) ?? b64.endIndex
            lines.append(String(b64[idx..<end]))
            idx = end
        }
        return lines.joined(separator: "\r\n")
    }

    static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        // 与原客户端 urllib.parse.urlencode 一致：空格编码成 +
        let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return encoded.replacingOccurrences(of: "%20", with: "+")
    }

    static func take(product: WaybillProduct, sender: SenderProfile, receiver: ReceiverEntry) async throws -> WaybillTakeResult {
        guard sender.isValid else { throw WaybillError.message("请先在设置页补全寄件人：姓名、手机、省、市、区县、详细地址缺一不可") }
        guard receiver.isReadyToTake else { throw WaybillError.message("收件人姓名、手机、省市区、地址不能为空") }

        // 电商标快（8 开头）走 AMP 加密接口，其余走 EIS 明文接口
        if let bizProductNo = product.ampBizProductNo {
            return try await AmpWaybillService.take(
                bizProductNo: bizProductNo, sender: sender, receiver: receiver)
        }
        guard let productNo = product.baseProductNo else {
            throw WaybillError.message("该产品暂不支持自动取号")
        }

        let serialNo = makeSerialNo()
        let json = makeLogisticsInterface(serialNo: serialNo, sender: sender, receiver: receiver, productNo: productNo)
        let signature = makeSignature(json: json, key: sender.key)

        var bodyParts: [String] = []
        bodyParts.append("apiCode=" + formEncode("oms_ordercreate_waybillno"))
        bodyParts.append("senderNo=" + formEncode(sender.senderNo))
        bodyParts.append("serialNo=" + formEncode(serialNo))
        bodyParts.append("signature=" + formEncode(signature))
        bodyParts.append("msgType=0")
        bodyParts.append("logistics_interface=" + formEncode(json))
        let body = bodyParts.joined(separator: "&")

        guard let url = URL(string: sender.endpoint) else {
            throw WaybillError.message("取号地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/3.0 (compatible; Indy Library)", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(body.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw WaybillError.message("取号请求失败（HTTP 状态异常）")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WaybillError.message("返回内容无法解析")
        }
        let code = (root["code"] as? String) ?? ""
        let message = (root["message"] as? String) ?? ""
        let bodyObj = (root["body"] as? [String: Any]) ?? [:]
        let waybill = (bodyObj["waybill_no"] as? String) ?? ""

        if waybill.isEmpty || !(code == "S00" || code.hasPrefix("S0") || code.isEmpty) {
            throw WaybillError.message("取号失败：\(code) \(message)")
        }
        return WaybillTakeResult(
            waybillNo: waybill,
            routeCode: (bodyObj["routeCode"] as? String) ?? "",
            markDestinationCode: (bodyObj["markDestinationCode"] as? String) ?? "",
            packageCodeName: (bodyObj["packageCodeName"] as? String) ?? ""
        )
    }
}

// MARK: - 打印选项（全局）

/// 内件是否打印：编辑页和「面单排版 → 内件」共用同一个开关，改一处两处同步。
/// 渲染器和打印任务在后台线程读，直接走 UserDefaults，避免跨线程读 @Published。
final class WaybillPrintOptions: ObservableObject {

    static let shared = WaybillPrintOptions()

    private static let neijianKey = "waybill.neijian.print"

    @Published var printNeijian: Bool {
        didSet { UserDefaults.standard.set(printNeijian, forKey: Self.neijianKey) }
    }

    private init() {
        if UserDefaults.standard.object(forKey: Self.neijianKey) == nil {
            printNeijian = true
            UserDefaults.standard.set(true, forKey: Self.neijianKey)
        } else {
            printNeijian = UserDefaults.standard.bool(forKey: Self.neijianKey)
        }
    }

    /// 默认打印；关掉后所有面单都不印内件（打印请求的 nj 也传空）
    static var isPrintNeijian: Bool {
        if UserDefaults.standard.object(forKey: neijianKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: neijianKey)
    }
}
