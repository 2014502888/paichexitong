//
//  XLSXTableReader.swift
//  读 Excel 2007+（.xlsx）里的第一个工作表，返回纯文本行列
//
//  xlsx 就是 zip 里几段 XML：
//    xl/workbook.xml            哪个表、对应哪个 rId
//    xl/_rels/workbook.xml.rels rId → 真正的 sheet 路径
//    xl/sharedStrings.xml       所有字符串，单元格用下标引用
//    xl/worksheets/sheetN.xml   单元格本身
//

import Foundation

enum XLSXReadError: Error {
    case noSheet
    case empty
}

enum XLSXTableReader {

    /// 读出第一个工作表，返回 [行][列] 文本（空单元格为 ""）
    static func read(_ data: Data) throws -> [[String]] {
        let files = try ZipReader.unzip(data)

        let sheetPath = resolveFirstSheet(files: files)
        guard let sheetBytes = files[sheetPath] ?? files["xl/worksheets/sheet1.xml"] else {
            throw XLSXReadError.noSheet
        }

        var shared: [String] = []
        if let s = files["xl/sharedStrings.xml"] {
            let p = SharedStringsParser()
            let parser = XMLParser(data: Data(s))
            parser.delegate = p
            parser.shouldProcessNamespaces = false
            parser.parse()
            shared = p.items
        }

        let sp = SheetParser(shared: shared)
        let parser = XMLParser(data: Data(sheetBytes))
        parser.delegate = sp
        parser.shouldProcessNamespaces = false
        _ = parser.parse()

        let rows = sp.matrix()
        guard !rows.isEmpty else { throw XLSXReadError.empty }
        return rows
    }

    // MARK: 找第一个表

    private static func resolveFirstSheet(files: [String: [UInt8]]) -> String {
        var rId = ""
        if let wb = files["xl/workbook.xml"] {
            let p = WorkbookParser()
            let parser = XMLParser(data: Data(wb))
            parser.delegate = p
            parser.shouldProcessNamespaces = false
            parser.parse()
            rId = p.firstSheetRId
        }

        if !rId.isEmpty, let rels = files["xl/_rels/workbook.xml.rels"] {
            let p = RelsParser(targetId: rId)
            let parser = XMLParser(data: Data(rels))
            parser.delegate = p
            parser.shouldProcessNamespaces = false
            parser.parse()
            if !p.target.isEmpty {
                var t = p.target
                if t.hasPrefix("/") { return String(t.dropFirst()) }
                if t.hasPrefix("xl/") { return t }
                return "xl/" + t
            }
        }
        return "xl/worksheets/sheet1.xml"
    }

    static func columnIndex(_ ref: String) -> Int {
        var n = 0
        for u in ref.uppercased().unicodeScalars {
            if u.value >= 65 && u.value <= 90 {
                n = n * 26 + (Int(u.value) - 64)
            } else {
                break
            }
        }
        return max(0, n - 1)
    }
}

// MARK: - workbook.xml：第一个 sheet 的 r:id

private final class WorkbookParser: NSObject, XMLParserDelegate {
    var firstSheetRId = ""
    private var got = false

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        guard !got, elementName == "sheet" else { return }
        var rid = attributeDict["r:id"] ?? ""
        if rid.isEmpty {
            for (k, v) in attributeDict where k.hasSuffix(":id") { rid = v }
        }
        if !rid.isEmpty {
            firstSheetRId = rid
            got = true
        }
    }
}

// MARK: - workbook.xml.rels：rId → Target

private final class RelsParser: NSObject, XMLParserDelegate {
    private let targetId: String
    var target = ""

    init(targetId: String) {
        self.targetId = targetId
        super.init()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        guard elementName == "Relationship",
              attributeDict["Id"] == targetId else { return }
        target = attributeDict["Target"] ?? ""
    }
}

// MARK: - sharedStrings.xml

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    var items: [String] = []

    private var inItem = false
    private var inText = false
    private var buf = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        if elementName == "si" {
            inItem = true
            buf = ""
        } else if elementName == "t", inItem {
            inText = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { buf += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "t" {
            inText = false
        } else if elementName == "si" {
            inItem = false
            items.append(buf)
        }
    }
}

// MARK: - 工作表

private final class SheetParser: NSObject, XMLParserDelegate {
    private let shared: [String]
    private var cells: [Int: [Int: String]] = [:]
    private var maxCol = 0
    private var maxRow = 0

    private var curRow = 0
    private var curCol = 0
    private var cellType = ""
    private var isCell = false
    private var inValue = false
    private var valueBuf = ""
    private var inlineBuf = ""
    private var inInlineText = false

    init(shared: [String]) {
        self.shared = shared
        super.init()
    }

    var rows: [Int: [Int: String]] { cells }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {

        switch elementName {
        case "row":
            let r = Int(attributeDict["r"] ?? "") ?? (curRow + 1)
            curRow = r
            maxRow = max(maxRow, r)

        case "c":
            let ref = attributeDict["r"] ?? ""
            curCol = ref.isEmpty ? 0 : XLSXTableReader.columnIndex(ref)
            cellType = attributeDict["t"] ?? ""
            isCell = true
            valueBuf = ""
            inlineBuf = ""
            maxCol = max(maxCol, curCol)

        case "v":
            if isCell { inValue = true; valueBuf = "" }

        case "t":
            if isCell && cellType == "inlineStr" { inInlineText = true }

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue { valueBuf += string }
        if inInlineText { inlineBuf += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {

        switch elementName {
        case "v":
            inValue = false

        case "t":
            inInlineText = false

        case "c":
            guard isCell else { break }
            isCell = false

            var text = ""
            switch cellType {
            case "s":
                if let idx = Int(valueBuf.trimmingCharacters(in: .whitespacesAndNewlines)),
                   idx >= 0, idx < shared.count {
                    text = shared[idx]
                }
            case "inlineStr":
                text = inlineBuf
            case "str", "b", "d", "e":
                text = valueBuf
            default:
                text = valueBuf
            }

            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                var row = cells[curRow] ?? [:]
                row[curCol] = trimmed
                cells[curRow] = row
            }

        default:
            break
        }
    }

    func matrix() -> [[String]] {
        guard maxRow > 0 else { return [] }
        var out: [[String]] = []
        out.reserveCapacity(maxRow)
        // 中间的空行要留着：行号得跟表格里一致（「编辑」里要告诉客户是第几行，
        // 丢一行就对不上）。只把尾巴上的空行裁掉
        for r in 1...maxRow {
            let rowMap = cells[r] ?? [:]
            var line = [String](repeating: "", count: maxCol + 1)
            for (c, v) in rowMap where c <= maxCol {
                line[c] = v
            }
            out.append(line)
        }
        while let last = out.last, last.allSatisfy({ $0.isEmpty }) {
            out.removeLast()
        }
        return out
    }
}
