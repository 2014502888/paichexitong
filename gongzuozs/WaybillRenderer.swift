import UIKit
import CoreImage
import Foundation

// MARK: - 寄件人信息脱敏（只作用于面单渲染/打印，App 内与取号接口仍是完整数据）

enum WaybillPrivacy {
    /// 总开关存 UserDefaults，默认关闭；关掉只打原文，规则仍留在本地，再打开还在
    static let senderEncryptKey = "waybill.senderEncrypt"

    static var senderEncryptEnabled: Bool {
        UserDefaults.standard.bool(forKey: senderEncryptKey)
    }

    static var maskRule: SenderMaskRule { SenderMaskRule.load() }

    static func apply(_ text: String, _ range: MaskRange) -> String { range.apply(text) }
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
    let barType: String?
    let shape: String?
    let framew: Double?
    let diagonal: Bool?
    /// 圆形徽标：黑底实心圆 + 白字，圆跟着字号一起变大（「收」用这个）
    let badge: Bool?

    enum CodingKeys: String, CodingKey {
        case kind = "type"
        case name, left, top, w, h, text, datafield, font, halign, valign, rotation, wordwrap
        case field, showtext, shape, framew, diagonal, badge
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

    /// 模板缓存：打印在后台队列、预览在主线程都会走到这，字典读写必须上锁
    private static var cache: [String: WaybillTemplate] = [:]
    private static let cacheLock = NSLock()
    private static let ciContext = CIContext(options: nil)
    private static let mmPerInch: CGFloat = 25.4
    /// 单行字段：姓名/电话/大头笔，超宽不能折行，只能缩字号 + 尾部省略
    private static let singleLineFields: Set<String> = ["SHXM", "FHXM", "SHDH", "FHDH", "DTB1", "DTB2"]

    static func loadTemplate(key: String) -> WaybillTemplate? {
        cacheLock.lock()
        if let cached = cache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        guard let url = BundleResource.url(key, "json"),
              let data = try? Data(contentsOf: url),
              let tpl = try? JSONDecoder().decode(WaybillTemplate.self, from: data) else { return nil }
        cacheLock.lock()
        cache[key] = tpl
        cacheLock.unlock()
        return tpl
    }

    // MARK: 字段上下文

    static func context(for record: WaybillRecord, index: Int = 1, total: Int = 1) -> [String: String] {
        let now = Date()
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy.MM.dd"
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "en_US_POSIX")
        tf.dateFormat = "HH:mm:ss"

        // 寄件人信息加密：只影响面单上打印出来的内容
        let encrypt = WaybillPrivacy.senderEncryptEnabled
        let rule = WaybillPrivacy.maskRule
        let senderName = encrypt ? WaybillPrivacy.apply(record.sender.name, rule.name) : record.sender.name
        let senderMobile = encrypt ? WaybillPrivacy.apply(record.sender.mobile, rule.mobile) : record.sender.mobile
        let senderAddr = encrypt ? WaybillPrivacy.apply(record.sender.fullAddress, rule.address)
            : record.sender.fullAddress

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
            "sku_name": WaybillPrintOptions.isPrintNeijian ? record.receiver.skuName : "",
            "YYS": "已验视",
            "order_sn": "",
            "Date": df.string(from: now),
            "Time": tf.string(from: now),
            "Line": "\(index)",
            "总页数": "\(total)"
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

    // MARK: 预览图（默认 300dpi；打印时传 renderDpi 203，直接按打印机原生分辨率出图）

    static func renderImage(_ record: WaybillRecord, index: Int = 1, total: Int = 1, renderDpi: CGFloat = 300) -> UIImage? {
        // 内件模板位置改过之后，本机旧偏移先迁一次，保证预览和打印用的是同一套位置
        WaybillLayoutStore.shared.migrateNeijianShiftIfNeeded()
        guard let tpl = loadTemplate(key: record.product.templateKey) else { return nil }
        let w = CGFloat(tpl.paperWMm) * renderDpi / mmPerInch
        let h = CGFloat(tpl.paperHMm) * renderDpi / mmPerInch
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let ctxMap = context(for: record, index: index, total: total)

        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { rendererCtx in
            let cg = rendererCtx.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
            UIColor.black.setStroke()

            for el in tpl.elements {
                drawElement(el, cg: cg, ctx: ctxMap, pageW: w, pageH: h, renderDpi: renderDpi)
            }

            // 用户加的自定义文字最后画，盖在最上层
            for item in WaybillCustomTextStore.shared.items {
                drawCustomText(item, cg: cg, renderDpi: renderDpi)
            }
        }
    }

    /// 画一条自定义文字：位置按毫米定位，字号按 pt，横排。
    private static func drawCustomText(_ item: WaybillCustomText, cg: CGContext, renderDpi: CGFloat) {
        let text = item.text
        if text.isEmpty { return }
        if item.xMm < 0 || item.yMm < 0 || item.xMm > 76 || item.yMm > 130 { return }

        let s = renderDpi / 300.0
        let unitPerMM = CGFloat(300.0 / 25.4)
        let px = max(6, CGFloat(item.fontSize) * renderDpi / 72)
        let weight: UIFont.Weight = item.bold ? .bold : .regular
        let font = UIFont.systemFont(ofSize: px, weight: weight)
        let para = NSMutableParagraphStyle()
        para.alignment = .left
        para.lineBreakMode = .byCharWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: UIColor.black, .paragraphStyle: para
        ]

        let x = CGFloat(item.xMm) * unitPerMM * s
        let y = CGFloat(item.yMm) * unitPerMM * s
        // 横向给满纸宽，纵向按字号估一行多一点；超出纸面会被裁掉，跟打印一致
        let boxW = 76.0 * unitPerMM * s
        let boxH = px * 1.8
        cg.saveGState()
        cg.textMatrix = .identity
        (text as NSString).draw(with: CGRect(x: x, y: y, width: boxW, height: boxH),
                                options: [.usesLineFragmentOrigin, .usesFontLeading],
                                attributes: attrs, context: nil)
        cg.restoreGState()
    }

    private static func drawElement(_ el: WaybillElement, cg: CGContext, ctx: [String: String], pageW: CGFloat, pageH: CGFloat, renderDpi: CGFloat) {
        // 模板坐标是 300dpi 网格（898×1536）。低分辨率出图时坐标必须同比缩，
        // 否则元素按原坐标画在更小的画布上，会整体往右下溢出被裁掉。
        // 字号已经按 renderDpi 换算，框跟着缩同一比例，两者才对得上。
        let s = renderDpi / 300.0
        // 设置页「面单排版」的微调只作用在动过的元素上，没动过的完全照模板原样。
        // 偏移是毫米，1 毫米固定等于 11.8158 个模板单位（模板 898 单位 = 76mm），
        // 所以同一份微调对三个模板通用，也不受 renderDpi 影响。
        let ovr = WaybillLayoutStore.shared.override(for: el.name)
        /// 竖排单号是否反方向排
        let flipped = ovr?.flip ?? false
        let mmToUnit = CGFloat(300.0 / 25.4)
        let x = (CGFloat(el.left ?? 0) + CGFloat(ovr?.dxMm ?? 0) * mmToUnit) * s
        let y = (CGFloat(el.top ?? 0) + CGFloat(ovr?.dyMm ?? 0) * mmToUnit) * s
        let w = CGFloat(el.w ?? 0) * s
        let h = CGFloat(el.h ?? 0) * s
        if x >= pageW || y >= pageH { return }
        if el.kind != "line" && (w <= 0 || h <= 0) { return }

        switch el.kind {
        case "text":
            let text = ovr?.text ?? resolveText(el, ctx: ctx)
            if text.isEmpty { return }
            let baseSize = CGFloat(ovr?.fontSize ?? el.font?.size ?? 12)
            let px0 = baseSize * renderDpi / 72

            // 圆形徽标（「收」）：先铺一个黑实心圆，再用白字压在上面。
            // 圆的直径按字号算，所以字号调多大，圆就跟着多大，不会被原来那个小框卡住。
            if el.badge == true {
                let r = max(8, px0 * 0.62)
                let cx = x + w / 2
                let cy = y + h / 2
                cg.setFillColor(UIColor.black.cgColor)
                cg.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
                let bfont = UIFont.systemFont(ofSize: px0, weight: .regular)
                let battrs: [NSAttributedString.Key: Any] = [
                    .font: bfont, .foregroundColor: UIColor.white
                ]
                let ts = (text as NSString).size(withAttributes: [.font: bfont])
                (text as NSString).draw(at: CGPoint(x: cx - ts.width / 2, y: cy - ts.height / 2),
                                        withAttributes: battrs)
                return
            }

            let isBold = ovr?.bold ?? (el.font?.bold ?? false)
            let weight: UIFont.Weight = isBold ? .bold : .regular
            var font = UIFont.systemFont(ofSize: px0, weight: weight)
            let para = NSMutableParagraphStyle()
            if el.halign == "haCenter" { para.alignment = .center }
            else if el.halign == "haRight" { para.alignment = .right }
            let singleLine = Self.singleLineFields.contains(el.datafield ?? "")
            para.lineBreakMode = singleLine ? .byTruncatingTail : .byCharWrapping
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: UIColor.black, .paragraphStyle: para
            ]

            if singleLine {
                let tw = ceil((text as NSString).size(withAttributes: [.font: font]).width)
                if tw > w, tw > 0 {
                    font = UIFont.systemFont(ofSize: max(6, px0 * w / tw), weight: weight)
                    attrs[.font] = font
                }
            } else {
                // 多行字段（收/寄地址、内件）按总高兜底：排出来超过框高就按比例缩字号，
                // 长地址不会被硬裁掉半行。竖排 270° 的宽高是互换的，不参与这套算法
                if (el.rotation ?? 0) != 270 {
                    var fitFont = font
                    for _ in 0..<3 {
                        let probe: [NSAttributedString.Key: Any] = [.font: fitFont, .paragraphStyle: para]
                        let bound = (text as NSString).boundingRect(
                            with: CGSize(width: max(w, 1), height: .greatestFiniteMagnitude),
                            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: probe, context: nil)
                        // 只超出 2% 以内不缩，避免 12pt 单号这类刚好贴边的元素被无意义缩小
                        if bound.height <= h * 1.02 || fitFont.pointSize <= 6 { break }
                        fitFont = UIFont.systemFont(ofSize: max(6, fitFont.pointSize * h / bound.height), weight: weight)
                    }
                    if fitFont.pointSize != font.pointSize {
                        font = fitFont
                        attrs[.font] = font
                    }
                }
            }
            let rect = CGRect(x: x, y: y, width: max(w, 1), height: max(h, 1))

            if (el.rotation ?? 0) == 270 {
                // 竖排文本：整块顺时针转 90°，字符保持横向，从上往下排（邮政竖排单号就这个效果）
                // 翻转时逆时针转，数字反过来排，从纸的左边看也是正序
                cg.saveGState()
                cg.translateBy(x: x + w / 2, y: y + h / 2)
                cg.rotate(by: flipped ? -.pi / 2 : .pi / 2)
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
            // 条码是纯黑白模块，贴图用最近邻：插值会把黑条边缘糊成灰，热敏二值化后宽窄不均
            cg.interpolationQuality = .none
            if (el.rotation ?? 0) == 270 {
                // 竖排条码：同样整块顺时针转 90°，按框的实际比例铺满
                cg.saveGState()
                cg.translateBy(x: rect.midX, y: rect.midY)
                cg.rotate(by: .pi / 2)
                image.draw(in: CGRect(x: -rect.height / 2, y: -rect.width / 2,
                                      width: max(rect.height, 1), height: max(rect.width, 1)))
                cg.restoreGState()
            } else {
                // 条码按框铺满：横向按框宽、纵向按框高。
                // 条码只认横向的模块宽度，纵向拉多高都不影响识别；
                // 用等比缩放（min）会留白，看着短一截，所以两个方向各拉各的。
                image.draw(in: rect)
            }
            cg.interpolationQuality = .default

        case "line":
            cg.setStrokeColor(UIColor.black.cgColor)
            // 线宽按 dpi 折成设备像素、最少 1 dot，300dpi 出图仍是 1px，观感不变。
            // 真正的问题不是线宽，是线心落点：203dpi 下 y 会缩成小数（如 201.918），
            // 1 dot 的黑被劈在两个像素行上（58% / 42%），只剩浅灰，热敏驱动二值化就丢。
            // 之前那版坐标没缩放的错版反而看得见，正因为 y=298.4 落在行 298 的 90%，
            // 一烧就是实的。所以这里把线心吸附到像素格中心（整数 + 0.5），
            // 1 dot 完整落在单行里，100% 实黑，而且粗细还是原来那一条。
            cg.setLineWidth(max(1, (1.0 * s).rounded()))
            if w >= h {
                let cy = floor(y + h / 2) + 0.5
                cg.move(to: CGPoint(x: x, y: cy))
                cg.addLine(to: CGPoint(x: x + w, y: cy))
            } else {
                let cx = floor(x + w / 2) + 0.5
                cg.move(to: CGPoint(x: cx, y: y))
                cg.addLine(to: CGPoint(x: cx, y: y + h))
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
        let upscale = max(1, floor(min(6, targetWidth / max(output.extent.width, 1))))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: upscale, y: upscale))
        guard let cg = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: PDF（76×130mm 单页，可直接打印）

    static func renderPDF(_ record: WaybillRecord, index: Int = 1, total: Int = 1) -> Data? {
        guard let tpl = loadTemplate(key: record.product.templateKey),
              let image = renderImage(record, index: index, total: total) else { return nil }
        let page = CGRect(x: 0, y: 0,
                          width: CGFloat(tpl.paperWMm) * 72 / mmPerInch,
                          height: CGFloat(tpl.paperHMm) * 72 / mmPerInch)
        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            ctx.beginPage()
            image.draw(in: page)
        }
    }
}
