import UIKit
import CoreImage
import Foundation

// MARK: - 寄件人信息脱敏（只作用于面单渲染/打印，App 内与取号接口仍是完整数据）

enum WaybillPrivacy {
    /// 开关存 UserDefaults，默认关闭
    static let senderEncryptKey = "waybill.senderEncrypt"

    static var senderEncryptEnabled: Bool {
        UserDefaults.standard.bool(forKey: senderEncryptKey)
    }

    /// 姓名只留姓，其余打 *：李秀美 -> 李**
    static func maskName(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "" }
        if t.count == 1 { return t + "*" }
        return String(t.prefix(1)) + String(repeating: "*", count: t.count - 1)
    }

    /// 手机号只留后四位：13812345678 -> ****5678
    static func maskMobile(_ mobile: String) -> String {
        let t = mobile.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "" }
        if t.count <= 4 { return String(repeating: "*", count: max(1, t.count)) }
        return "****" + String(t.suffix(4))
    }

    /// 地址保留省市区，详细地址只留前 6 个字：xx街道XX路88号 -> xx街道XX****
    static func maskedSenderAddress(_ s: SenderProfile) -> String {
        let region = [s.prov, s.city, s.county].filter { !$0.isEmpty }.joined(separator: " ")
        let detail = s.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let masked: String
        if detail.isEmpty {
            masked = ""
        } else if detail.count > 6 {
            masked = String(detail.prefix(6)) + "****"
        } else {
            masked = String(detail.prefix(1)) + "****"
        }
        if region.isEmpty { return masked }
        if masked.isEmpty { return region }
        return region + " " + masked
    }
}

// MARK: - 面单模板渲染（模板来自原 Windows 软件 report/*.fr3 解析出的 JSON，300dpi 坐标系）

struct WaybillFont: Decodable {
    let name: String?
    let size: Double?
    let bold: Bool?
}

struct WaybillElement: Decodable {
    let kind: String
    let name: String?
    let left: Double?
    let top: Double?
    let w: Double?
    let h: Double?
    let text: String?
    let datafield: String?
    let font: WaybillFont?
    let halign: String?
    let valign: String?
    let rotation: Double?
    let wordwrap: Bool?
    let field: String?
    let showtext: Bool?
    let zoom: Double?
    let barType: String?
    let shape: String?
    let framew: Double?
    let diagonal: Bool?

    enum CodingKeys: String, CodingKey {
        case kind = "type"
        case name, left, top, w, h, text, datafield, font, halign, valign, rotation, wordwrap
        case field, showtext, zoom, shape, framew, diagonal
        case barType = "bartype"
    }
}

struct WaybillTemplate: Decodable {
    let paperWMm: Double
    let paperHMm: Double
    let elements: [WaybillElement]

    enum CodingKeys: String, CodingKey {
        case paperWMm = "paper_w_mm"
        case paperHMm = "paper_h_mm"
        case elements
    }
}

enum WaybillRenderer {

    private static var cache: [String: WaybillTemplate] = [:]
    private static let ciContext = CIContext(options: nil)
    private static let dpi: CGFloat = 300
    private static let mmPerInch: CGFloat = 25.4

    static func loadTemplate(key: String) -> WaybillTemplate? {
        if let cached = cache[key] { return cached }
        let bundle = Bundle.main
        let url = bundle.url(forResource: key, withExtension: "json", subdirectory: "Templates")
            ?? bundle.url(forResource: key, withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url),
              let tpl = try? JSONDecoder().decode(WaybillTemplate.self, from: data) else { return nil }
        cache[key] = tpl
        return tpl
    }

    // MARK: 字段上下文

    static func context(for record: WaybillRecord) -> [String: String] {
        let now = Date()
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy.MM.dd"
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "en_US_POSIX")
        tf.dateFormat = "HH:mm:ss"

        // 寄件人信息加密：只影响面单上打印出来的内容
        let encrypt = WaybillPrivacy.senderEncryptEnabled
        let senderName = encrypt ? WaybillPrivacy.maskName(record.sender.name) : record.sender.name
        let senderMobile = encrypt ? WaybillPrivacy.maskMobile(record.sender.mobile) : record.sender.mobile
        let senderAddr = encrypt ? WaybillPrivacy.maskedSenderAddress(record.sender) : record.sender.fullAddress

        return [
            "receiver_name": record.receiver.name,
            "receiver_mobile": record.receiver.displayMobile,
            "receiver_full_addr": record.receiver.fullAddress,
            "receiver_unit": "",
            "sender_name": senderName,
            "sender_mobile": senderMobile,
            "sender_full_addr": senderAddr,
            "sender_unit": "",
            "waybill_no": record.waybillNo,
            "route_code": record.routeCode,
            "mark_dest": record.markDest,
            "sku_name": record.receiver.skuName,
            "YYS": "已验视",
            "order_sn": "",
            "Date": df.string(from: now),
            "Time": tf.string(from: now),
            "Line": "1",
            "总页数": "1"
        ]
    }

    private static func fieldKey(_ datafield: String?) -> String? {
        switch datafield ?? "" {
        case "SHXM": return "receiver_name"
        case "SHDH": return "receiver_mobile"
        case "SHDZ": return "receiver_full_addr"
        case "SHDW": return "receiver_unit"
        case "FHXM": return "sender_name"
        case "FHDH": return "sender_mobile"
        case "FHDZ": return "sender_full_addr"
        case "FHDW": return "sender_unit"
        case "YDH": return "waybill_no"
        case "DTB1": return "route_code"
        case "DTB2": return "mark_dest"
        case "NJMC": return "sku_name"
        case "YYS": return "YYS"
        case "DDH": return "order_sn"
        default: return nil
        }
    }

    private static func resolveText(_ el: WaybillElement, ctx: [String: String]) -> String {
        if let df = el.datafield, !df.isEmpty {
            if let key = fieldKey(df) { return ctx[key] ?? "" }
            return ""
        }
        var t = el.text ?? ""
        t = t.replacingOccurrences(of: "[Date]", with: ctx["Date"] ?? "")
        t = t.replacingOccurrences(of: "[Time]", with: ctx["Time"] ?? "")
        t = t.replacingOccurrences(of: "[Line]", with: ctx["Line"] ?? "1")
        t = t.replacingOccurrences(of: "[总页数]", with: ctx["总页数"] ?? "1")
        return t
    }

    // MARK: 预览图（300dpi 位图）

    static func renderImage(_ record: WaybillRecord) -> UIImage? {
        guard let tpl = loadTemplate(key: record.product.templateKey) else { return nil }
        let w = CGFloat(tpl.paperWMm) * dpi / mmPerInch
        let h = CGFloat(tpl.paperHMm) * dpi / mmPerInch
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let ctxMap = context(for: record)

        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { rendererCtx in
            let cg = rendererCtx.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
            UIColor.black.setStroke()

            // 电话紧跟姓名：先量姓名实际渲染宽度，算出电话起点（姓名长则电话后移）
            var followX: [String: CGFloat] = [:]
            for el in tpl.elements where el.kind == "text" {
                guard let df = el.datafield, df == "SHXM" || df == "FHXM" else { continue }
                followX[df] = CGFloat(el.left ?? 0) + textWidth(el, ctx: ctxMap) + 16
            }

            for el in tpl.elements {
                var xo: CGFloat?
                if el.datafield == "SHDH" { xo = followX["SHXM"] }
                if el.datafield == "FHDH" { xo = followX["FHXM"] }
                drawElement(el, cg: cg, ctx: ctxMap, pageW: w, pageH: h, xOverride: xo)
            }
        }
    }

    /// 量一段文本在模板字号下的实际宽度（像素），用于电话跟随姓名
    private static func textWidth(_ el: WaybillElement, ctx: [String: String]) -> CGFloat {
        let text = resolveText(el, ctx: ctx)
        if text.isEmpty { return 0 }
        let px = CGFloat(el.font?.size ?? 12) * dpi / 72
        let weight: UIFont.Weight = (el.font?.bold ?? false) ? .bold : .regular
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: px, weight: weight)]
        return ceil((text as NSString).size(withAttributes: attrs).width)
    }

    private static func drawElement(_ el: WaybillElement, cg: CGContext, ctx: [String: String], pageW: CGFloat, pageH: CGFloat, xOverride: CGFloat? = nil) {
        var x = CGFloat(el.left ?? 0)
        if let xo = xOverride { x = xo }
        let y = CGFloat(el.top ?? 0)
        var w = CGFloat(el.w ?? 0)
        let h = CGFloat(el.h ?? 0)
        // 电话可向右铺到页边，不因模板的固定宽度而挤成省略号
        if el.datafield == "SHDH" {
            w = max(w, pageW - 43 - x)
        }
        if el.datafield == "FHDH" {
            // 寄件区右边有竖分隔线和竖条码，右界收在 690
            w = max(w, 690 - x)
        }
        if x >= pageW || y >= pageH { return }
        if el.kind != "line" && (w <= 0 || h <= 0) { return }

        switch el.kind {
        case "text":
            let text = resolveText(el, ctx: ctx)
            if text.isEmpty { return }
            var sizePt = CGFloat(el.font?.size ?? 12)
            if el.datafield == "SHDZ" && text.count > 70 { sizePt *= 0.75 }
            let px0 = sizePt * dpi / 72
            let weight: UIFont.Weight = (el.font?.bold ?? false) ? .bold : .regular
            var font = UIFont.systemFont(ofSize: px0, weight: weight)
            // 电话与姓名同字号，只有可用宽度确实放不下时才缩
            if el.datafield == "SHDH" || el.datafield == "FHDH" || el.datafield == "DTB1" || el.datafield == "DTB2" {
                let tw = ceil((text as NSString).size(withAttributes: [.font: font]).width)
                if tw > w, tw > 0 {
                    font = UIFont.systemFont(ofSize: max(6, px0 * w / tw), weight: weight)
                }
            }
            let para = NSMutableParagraphStyle()
            if el.halign == "haCenter" { para.alignment = .center }
            else if el.halign == "haRight" { para.alignment = .right }
            para.lineBreakMode = .byCharWrapping
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: UIColor.black, .paragraphStyle: para
            ]
            let rect = CGRect(x: x, y: y, width: max(w, 1), height: max(h, 1))

            if (el.rotation ?? 0) == 270 {
                // 竖排文本：整块顺时针转 90°，字符保持横向，从上往下排（邮政竖排单号就这个效果）
                cg.saveGState()
                cg.translateBy(x: x + w / 2, y: y + h / 2)
                cg.rotate(by: .pi / 2)
                (text as NSString).draw(
                    with: CGRect(x: -h / 2, y: -w / 2, width: max(h, 1), height: max(w, 1)),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: attrs, context: nil)
                cg.restoreGState()
                return
            }

            var drawY = y
            if el.valign == "vaCenter" {
                let bounding = (text as NSString).boundingRect(
                    with: CGSize(width: max(w, 1), height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: attrs, context: nil)
                if bounding.height < h {
                    drawY = y + (h - bounding.height) / 2
                }
            }
            (text as NSString).draw(
                with: CGRect(x: x, y: drawY, width: max(w, 1), height: max(h, 1)),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs, context: nil)

        case "barcode":
            guard let field = el.field, let key = fieldKey(field), let value = ctx[key], !value.isEmpty else { return }
            guard let image = barcodeImage(value, targetWidth: max(w, h)) else { return }
            let rect = CGRect(x: x, y: y, width: max(w, 1), height: max(h, 1))
            if (el.rotation ?? 0) == 270 {
                // 竖排条码：同样整块顺时针转 90°，按框的实际比例铺满
                cg.saveGState()
                cg.translateBy(x: rect.midX, y: rect.midY)
                cg.rotate(by: .pi / 2)
                image.draw(in: CGRect(x: -rect.height / 2, y: -rect.width / 2,
                                      width: max(rect.height, 1), height: max(rect.width, 1)))
                cg.restoreGState()
            } else {
                // 按元素区域填满，不再限制 1.5 倍，否则条码又窄又矮
                let scale = min(rect.width / image.size.width, rect.height / image.size.height)
                let nw = max(1, image.size.width * scale)
                let nh = max(1, image.size.height * scale)
                image.draw(in: CGRect(x: x + (rect.width - nw) / 2, y: y + (rect.height - nh) / 2, width: nw, height: nh))
            }

        case "line":
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setLineWidth(1)
            if w >= h {
                cg.move(to: CGPoint(x: x, y: y + h / 2))
                cg.addLine(to: CGPoint(x: x + w, y: y + h / 2))
            } else {
                cg.move(to: CGPoint(x: x + w / 2, y: y))
                cg.addLine(to: CGPoint(x: x + w / 2, y: y + h))
            }
            cg.strokePath()

        case "shape":
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setLineWidth(CGFloat(el.framew ?? 1))
            let rect = CGRect(x: x, y: y, width: max(w, 1), height: max(h, 1))
            if el.shape == "skEllipse" {
                cg.strokeEllipse(in: rect)
            } else {
                cg.stroke(rect)
            }

        default:
            break // picture 元素（logo 等）暂不绘制
        }
    }

    // MARK: 条码（Code 128）

    private static func barcodeImage(_ value: String, targetWidth: CGFloat) -> UIImage? {
        guard let filter = CIFilter(name: "CICode128BarcodeGenerator") else { return nil }
        filter.setValue(Data(value.utf8), forKey: "inputMessage")
        filter.setValue(4.0, forKey: "inputQuietSpace")
        guard let output = filter.outputImage else { return nil }
        // 先按目标宽度放大位图再绘制，放大时不糊
        let upscale = max(1, min(6, targetWidth / max(output.extent.width, 1)))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: upscale, y: upscale))
        guard let cg = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private static func rotateImage(_ image: UIImage, degrees: CGFloat) -> UIImage {
        let radians = degrees * .pi / 180
        let rotatedSize = CGRect(origin: .zero, size: image.size)
            .applying(CGAffineTransform(rotationAngle: radians)).size
        let size = CGSize(width: abs(rotatedSize.width), height: abs(rotatedSize.height))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).image { c in
            let cg = c.cgContext
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.rotate(by: radians)
            image.draw(in: CGRect(x: -image.size.width / 2, y: -image.size.height / 2,
                                  width: image.size.width, height: image.size.height))
        }
    }

    // MARK: PDF（76×130mm 单页，可直接打印）

    static func renderPDF(_ record: WaybillRecord) -> Data? {
        guard let tpl = loadTemplate(key: record.product.templateKey),
              let image = renderImage(record) else { return nil }
        let page = CGRect(x: 0, y: 0,
                          width: CGFloat(tpl.paperWMm) * 72 / mmPerInch,
                          height: CGFloat(tpl.paperHMm) * 72 / mmPerInch)
        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            ctx.beginPage()
            image.draw(in: page)
        }
    }
}
