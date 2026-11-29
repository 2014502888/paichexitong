//
//  WaybillTableImport.swift
//  表格导入打印：xlsx → 待打印行
//
//  只吃 .xlsx（客户 .xls 先用 Excel 另存一遍）
//  表头按列名认，不按位置，列顺序换了也不影响
//

import Foundation

enum TableImportError: LocalizedError {
    case notXLSX
    case emptyTable
    case noAddressColumn

    var errorDescription: String? {
        switch self {
        case .notXLSX:
            return "只能导入 .xlsx。这个是 .xls 老格式，请用 Excel 打开后「另存为 .xlsx」再导。"
        case .emptyTable:
            return "表格里没有读到数据行。"
        case .noAddressColumn:
            return "没找到「收件地址」这一列，请确认表头文字。"
        }
    }
}

// MARK: - 一行

struct ImportedWaybillRow: Identifiable, Codable, Equatable {
    var id = UUID()
    /// 在表格里是第几行（含表头，从 1 数），用来告诉客户"哪一行不全"
    var sheetRow = 0

    var orderNo = ""
    var waybillNo = ""
    var name = ""
    var mobile = ""
    var address = ""
    var company = ""
    var goods = ""
    var note = ""

    var prov = ""
    var city = ""
    var county = ""
    var detail = ""
    /// 按地址库算出来的分拣码（FJMB），打印时当大头笔用
    var fjCode = ""

    var productRaw = WaybillProduct.parcel.rawValue

    init() {}

    private enum CodingKeys: String, CodingKey {
        case id, sheetRow, orderNo, waybillNo, name, mobile, address, company, goods, note
        case prov, city, county, detail, fjCode, productRaw
    }

    /// 自己解：老版本存下来的记录里没有 fjCode，用自动合成的解码会直接抛 keyNotFound，
    /// 整个待打印列表就被清空了。这里一律 decodeIfPresent，缺哪个补默认值
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        sheetRow = (try? c.decode(Int.self, forKey: .sheetRow)) ?? 0
        orderNo = (try? c.decode(String.self, forKey: .orderNo)) ?? ""
        waybillNo = (try? c.decode(String.self, forKey: .waybillNo)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        mobile = (try? c.decode(String.self, forKey: .mobile)) ?? ""
        address = (try? c.decode(String.self, forKey: .address)) ?? ""
        company = (try? c.decode(String.self, forKey: .company)) ?? ""
        goods = (try? c.decode(String.self, forKey: .goods)) ?? ""
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        prov = (try? c.decode(String.self, forKey: .prov)) ?? ""
        city = (try? c.decode(String.self, forKey: .city)) ?? ""
        county = (try? c.decode(String.self, forKey: .county)) ?? ""
        detail = (try? c.decode(String.self, forKey: .detail)) ?? ""
        fjCode = (try? c.decode(String.self, forKey: .fjCode)) ?? ""
        productRaw = (try? c.decode(String.self, forKey: .productRaw)) ?? WaybillProduct.parcel.rawValue
    }

    var product: WaybillProduct {
        get { WaybillProduct(rawValue: productRaw) ?? .parcel }
        set { productRaw = newValue.rawValue }
    }

    var hasNumber: Bool { !waybillNo.trimmingCharacters(in: .whitespaces).isEmpty }

    /// 手机必须是完整 11 位；平台脱敏号「135********」不算，取不了号
    var hasValidMobile: Bool {
        let m = mobile.trimmingCharacters(in: .whitespacesAndNewlines)
        return m.range(of: "^1[3-9]\\d{9}$", options: .regularExpression) != nil
    }

    /// 地址是不是真的拆不出来。
    /// 口径跟 yzjddy 对齐：只要认得出省 + 市，加上一段详细地址，就能打出能派送的面单；
    /// 区县没认出来不算不全（分拣码用市级那一档照样出）。
    var addressIncomplete: Bool {
        prov.isEmpty || city.isEmpty || detail.isEmpty
    }

    /// 缺哪几项：编辑页和「不全」都用这个
    var missing: [String] {
        var m: [String] = []
        if prov.isEmpty { m.append("省") }
        if city.isEmpty { m.append("市") }
        if detail.isEmpty { m.append("详细地址") }
        if name.isEmpty { m.append("收件人") }
        // 已经有单号的直接打，不校验区县和手机
        if !hasNumber {
            if county.isEmpty { m.append("区县（取号要用）") }
            if !hasValidMobile { m.append("手机（要完整 11 位）") }
        }
        return m
    }

    var isIncomplete: Bool { !missing.isEmpty }

    /// 面单上的完整地址：省市区 + 详细 + 收件单位
    var printAddress: String {
        var s = prov + city + county + detail
        let c = company.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty && !s.contains(c) { s += c }
        return s
    }
}

// MARK: - 导入结果

struct TableImportSummary {
    var total = 0
    var withNo = 0
    var needNo = 0
    var incomplete = 0

    var text: String {
        "共 \(total) 行，已有号 \(withNo)，待取号 \(needNo)，\(incomplete) 行地址没拆全"
    }
}

// MARK: - 读表

enum WaybillTableImporter {

    static func load(url: URL, product: WaybillProduct) throws -> (rows: [ImportedWaybillRow], summary: TableImportSummary) {

        guard url.pathExtension.lowercased() == "xlsx" else {
            throw TableImportError.notXLSX
        }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let matrix = try XLSXTableReader.read(data)
        guard matrix.count >= 2 else {
            // 只有表头也算空
            throw TableImportError.emptyTable
        }

        let map = detectColumns(header: matrix[0])
        guard map.address >= 0 else { throw TableImportError.noAddressColumn }

        var rows: [ImportedWaybillRow] = []
        let index = RouteCodeIndex.shared

        for (i, line) in matrix.enumerated() where i > 0 {
            func cell(_ idx: Int) -> String {
                guard idx >= 0 && idx < line.count else { return "" }
                return line[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            }

            var r = ImportedWaybillRow()
            r.sheetRow = i + 1
            r.orderNo = cell(map.orderNo)
            r.waybillNo = cell(map.waybillNo)
            r.name = cell(map.name)
            r.mobile = cell(map.mobile)
            r.address = cell(map.address)
            r.company = cell(map.company)
            r.goods = cell(map.goods)
            r.note = cell(map.note)
            r.product = product

            // 已经有现成单号的行，按号段反推产品类型：9 包裹 / 1 标准 / 8 电商标快。
            // 不然导入时选了「快递包裹」，表里 8 开头的号会被当成包裹去印
            if r.waybillNo.count >= 10, let first = r.waybillNo.first {
                switch first {
                case "9": r.product = .parcel
                case "1": r.product = .standard
                case "8": r.product = .ecommerce
                default: break
                }
            }

            // 整行全空就跳过
            if r.orderNo.isEmpty, r.waybillNo.isEmpty, r.name.isEmpty,
               r.mobile.isEmpty, r.address.isEmpty {
                continue
            }

            // 地址识别走 yzjddy 那套「包含匹配」，只到市也能认出来
            let area = index.resolve(r.address)
            r.prov = area.prov
            r.city = area.city
            r.county = area.county
            r.detail = area.detail

            // 地址里压根没写省市区、只写了详细地址时，detail 会等于原文；这算不全
            rows.append(r)
        }

        guard !rows.isEmpty else { throw TableImportError.emptyTable }

        var s = TableImportSummary()
        s.total = rows.count
        s.withNo = rows.filter { $0.hasNumber }.count
        s.needNo = s.total - s.withNo
        // 这里只数地址没拆全的；手机不全但有号的照样能打，不算进来
        s.incomplete = rows.filter { $0.addressIncomplete }.count
        return (rows, s)
    }

    // MARK: 表头识别

    private struct ColumnMap {
        var orderNo = -1
        var waybillNo = -1
        var name = -1
        var mobile = -1
        var address = -1
        var company = -1
        var goods = -1
        var note = -1
    }

    /// 先按列名认；认不出来退回固定顺序（订单号/快递单号/姓名/手机/地址/单位/物品/备注）
    private static func detectColumns(header: [String]) -> ColumnMap {
        var m = ColumnMap()
        for (i, raw) in header.enumerated() {
            let h = raw.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "\n", with: "")

            if h.isEmpty { continue }

            if h.contains("订单") { if m.orderNo < 0 { m.orderNo = i }; continue }
            if h.contains("单号") { if m.waybillNo < 0 { m.waybillNo = i }; continue }
            if h.contains("手机") || h.contains("电话") { if m.mobile < 0 { m.mobile = i }; continue }
            if h.contains("地址") { if m.address < 0 { m.address = i }; continue }
            if h.contains("单位") || h.contains("公司") { if m.company < 0 { m.company = i }; continue }
            if h.contains("内件") || h.contains("物品") || h.contains("商品") || h.contains("品名") { if m.goods < 0 { m.goods = i }; continue }
            if h.contains("备注") { if m.note < 0 { m.note = i }; continue }
            if h.contains("姓名") || h.contains("收件人") { if m.name < 0 { m.name = i }; continue }
        }

        if m.address < 0 {
            m = ColumnMap(orderNo: 0, waybillNo: 1, name: 2, mobile: 3,
                          address: 4, company: 5, goods: 6, note: 7)
        }
        return m
    }
}

// MARK: - 区县建议

enum AreaSuggester {

    /// 根据"省 + 市 + 详细地址"给区县建议：
    /// 地址里出现区县名就直接命中；否则把该市区县全列出来，名称里出现在地址中的排前面
    static func suggest(prov: String, city: String, detail: String, limit: Int = 6) -> [String] {
        let parser = WaybillAreaParser.shared
        let all = parser.countyNames(province: prov, city: city)
        guard !all.isEmpty else { return [] }

        let d = detail.replacingOccurrences(of: " ", with: "")
        var hit: [String] = []
        var rest: [String] = []

        for c in all {
            let bare = c.replacingOccurrences(of: "区", with: "")
                .replacingOccurrences(of: "县", with: "")
            if d.contains(c) || (bare.count >= 2 && d.contains(bare)) {
                hit.append(c)
            } else {
                rest.append(c)
            }
        }
        return Array((hit + rest).prefix(limit))
    }
}
