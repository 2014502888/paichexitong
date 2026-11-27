import Foundation

// MARK: - 单号导出 XLSX
// 复用外网/内网查询那套：手写 OpenXML（SpreadsheetML）+ 自打 ZIP（store 模式），无第三方依赖

enum WaybillXLSXExporter {

    static let columns: [String] = [
        "单号", "面单类型", "收件人", "收件手机", "虚拟号尾数",
        "收件省", "收件市", "收件区", "收件地址", "商品",
        "寄件人", "寄件手机", "寄件地址", "大头笔", "目的地", "取号时间"
    ]

    /// 列宽（单位：字符宽），与 columns 一一对应
    private static let widths: [Double] = [
        17, 12, 10, 14, 10,
        10, 10, 10, 42, 22,
        10, 14, 38, 16, 12, 20
    ]

    /// 靠左显示的列下标（地址类），其余居中
    private static let leftAligned: Set<Int> = [8, 12]

    static func defaultFileName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return "单号导出_\(f.string(from: Date()))"
    }

    static func export(rows: [[String]]) -> Data {
        var all: [[String]] = [columns]
        all.append(contentsOf: rows)

        let files: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data(contentTypesXML.utf8)),
            ("_rels/.rels", Data(rootRelsXML.utf8)),
            ("xl/workbook.xml", Data(workbookXML.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(workbookRelsXML.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheetXML(rows: all).utf8)),
            ("xl/styles.xml", Data(stylesXML.utf8))
        ]
        return WaiwangSimpleZip.archive(files: files)
    }

    static func sheetXML(rows: [[String]]) -> String {
        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <cols>
        """
        for (i, w) in widths.enumerated() {
            xml += "<col min=\"\(i + 1)\" max=\"\(i + 1)\" width=\"\(w)\" customWidth=\"1\"/>"
        }
        xml += "</cols><sheetData>"

        for (rowIndex, row) in rows.enumerated() {
            let r = rowIndex + 1
            xml += "<row r=\"\(r)\">"
            for (colIndex, cell) in row.enumerated() {
                let ref = "\(WaiwangXLSXExporter.columnLetter(colIndex))\(r)"
                let s = leftAligned.contains(colIndex) ? "2" : "1"
                xml += "<c r=\"\(ref)\" s=\"\(s)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(WaiwangXLSXExporter.escapeXML(cell))</t></is></c>"
            }
            xml += "</row>"
        }

        xml += "</sheetData>"
        let lastCol = WaiwangXLSXExporter.columnLetter(columns.count - 1)
        xml += "<autoFilter ref=\"A1:\(lastCol)1\"/>"
        xml += "</worksheet>"
        return xml
    }

    private static let contentTypesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
    <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
    <Default Extension="xml" ContentType="application/xml"/>
    <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
    <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
    <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
    </Types>
    """

    private static let rootRelsXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
    </Relationships>
    """

    private static let workbookXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="单号" sheetId="1" r:id="rId1"/></sheets></workbook>
    """

    private static let workbookRelsXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
    <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
    </Relationships>
    """

    // 样式：s=1 居中，s=2 靠左
    private static let stylesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
    <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
    <fills count="1"><fill><patternFill patternType="none"/></fill></fills>
    <borders count="1"><border/></borders>
    <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
    <cellXfs count="3">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment horizontal="left" vertical="center"/></xf>
    </cellXfs>
    </styleSheet>
    """
}
