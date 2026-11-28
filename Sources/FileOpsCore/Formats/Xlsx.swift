import Foundation

public enum Cell: Sendable, Equatable {
    case empty
    case text(String)
    case number(Double)

    public var string: String {
        switch self {
        case .empty: return ""
        case .text(let s): return s
        case .number(let d): return Cell.format(d)
        }
    }
    /// Parses user text: numbers become numeric cells (so spreadsheets can sum them).
    public static func infer(_ s: String) -> Cell {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return .empty }
        let cleaned = t.replacingOccurrences(of: ",", with: "")
        if cleaned.range(of: #"^-?\d+(\.\d+)?([eE][-+]?\d+)?$"#, options: .regularExpression) != nil, let d = Double(cleaned),
           !(t.hasPrefix("0") && t.count > 1 && !t.hasPrefix("0.")) {   // keep leading-zero codes as text
            return .number(d)
        }
        return .text(s)
    }
    static func format(_ d: Double) -> String {
        if d == d.rounded() && abs(d) < 1e15 { return String(Int64(d)) }
        var s = String(format: "%.10g", d)
        if s.contains("e") { s = String(d) }
        return s
    }
}

public struct Sheet: Sendable {
    public var name: String
    public var rows: [[Cell]]
    public init(name: String, rows: [[Cell]]) { self.name = name; self.rows = rows }
    public var strings: [[String]] { rows.map { $0.map(\.string) } }
}

func columnName(_ i: Int) -> String {
    var n = i + 1, s = ""
    while n > 0 { let r = (n - 1) % 26; s = String(UnicodeScalar(65 + r)!) + s; n = (n - 1) / 26 }
    return s
}

func columnIndex(_ ref: String) -> Int {
    var n = 0
    for ch in ref.uppercased() where ch.isLetter { n = n * 26 + Int(ch.asciiValue! - 64) }
    return max(0, n - 1)
}

public enum XlsxWriter {
    public static func write(_ sheets: [Sheet], to url: URL, boldHeader: Bool = true) throws {
        let zip = ZipWriter()
        var wbSheets = "", wbRels = "", overrides = ""
        for (i, sh) in sheets.enumerated() {
            let n = i + 1
            var xml = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>

            """
            for (r, row) in sh.rows.enumerated() {
                xml += "<row r=\"\(r + 1)\">"
                for (c, cell) in row.enumerated() {
                    let ref = "\(columnName(c))\(r + 1)"
                    let style = (boldHeader && r == 0) ? " s=\"1\"" : ""
                    switch cell {
                    case .empty: continue
                    case .number(let d): xml += "<c r=\"\(ref)\"\(style)><v>\(Cell.format(d))</v></c>"
                    case .text(let s): xml += "<c r=\"\(ref)\"\(style) t=\"inlineStr\"><is><t xml:space=\"preserve\">\(s.xml)</t></is></c>"
                    }
                }
                xml += "</row>\n"
            }
            xml += "</sheetData></worksheet>"
            zip.add("xl/worksheets/sheet\(n).xml", xml)
            // Sheet names: max 31 chars, no []:*?/\
            var name = String(sh.name.filter { !"[]:*?/\\".contains($0) }.prefix(31))
            if name.isEmpty { name = "Sheet\(n)" }
            wbSheets += "<sheet name=\"\(name.xml)\" sheetId=\"\(n)\" r:id=\"rId\(n)\"/>"
            wbRels += "<Relationship Id=\"rId\(n)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(n).xml\"/>\n"
            overrides += "<Override PartName=\"/xl/worksheets/sheet\(n).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>\n"
        }
        let styleRel = sheets.count + 1
        zip.add("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
        <Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
        \(overrides)</Types>
        """)
        zip.add("_rels/.rels", OOXML.packageRels(main: "xl/workbook.xml"))
        zip.add("docProps/core.xml", OOXML.core(title: url.deletingPathExtension().lastPathComponent, author: ""))
        zip.add("docProps/app.xml", OOXML.app())
        zip.add("xl/workbook.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheets>\(wbSheets)</sheets></workbook>
        """)
        zip.add("xl/_rels/workbook.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        \(wbRels)<Relationship Id="rId\(styleRel)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """)
        zip.add("xl/styles.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts>
        <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>
        <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
        <cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs>
        <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
        </styleSheet>
        """)
        try zip.write(to: url)
    }
}

public enum XlsxReader {
    public static func read(_ url: URL) throws -> [Sheet] {
        let zip = try ZipReader(url: url)
        guard let wbData = zip.read("xl/workbook.xml"), let wb = XNode.parse(wbData) else { throw FileOpsError.failed("Not an XLSX workbook") }
        var targets: [String: String] = [:]
        if let rd = zip.read("xl/_rels/workbook.xml.rels"), let rels = XNode.parse(rd) {
            for r in rels.all("Relationship") { if let id = r.attr("Id"), let t = r.attr("Target") { targets[id] = t } }
        }
        var shared: [String] = []
        if let sd = zip.read("xl/sharedStrings.xml"), let sst = XNode.parse(sd) {
            shared = sst.all("si").map { si in si.descendants("t").map(\.allText).joined() }
        }
        let dateStyles = dateStyleIndexes(zip)
        var sheets: [Sheet] = []
        for s in wb.descendants("sheet") {
            guard let rid = s.attr("id"), var target = targets[rid] else { continue }
            if target.hasPrefix("/") { target.removeFirst() } else { target = "xl/" + target }
            guard let data = zip.read(target), let root = XNode.parse(data) else { continue }
            var grid: [[Cell]] = []
            for row in root.descendants("row") {
                let r = (Int(row.attr("r") ?? "") ?? grid.count + 1) - 1
                while grid.count <= r { grid.append([]) }
                var col = 0
                for c in row.all("c") {
                    if let ref = c.attr("r") { col = columnIndex(ref) }
                    let type = c.attr("t") ?? "n"
                    let v = c.child("v")?.allText ?? ""
                    let cell: Cell
                    switch type {
                    case "s": cell = Int(v).flatMap { $0 < shared.count ? .text(shared[$0]) : nil } ?? .empty
                    case "inlineStr": cell = .text(c.descendants("t").map(\.allText).joined())
                    case "str", "e": cell = v.isEmpty ? .empty : .text(v)
                    case "b": cell = .text(v == "1" ? "TRUE" : "FALSE")
                    default:
                        if let d = Double(v) {
                            if let st = c.attr("s").flatMap(Int.init), dateStyles.contains(st) { cell = .text(excelDate(d)) }
                            else { cell = .number(d) }
                        } else { cell = .empty }
                    }
                    while grid[r].count <= col { grid[r].append(.empty) }
                    grid[r][col] = cell
                    col += 1
                }
            }
            sheets.append(Sheet(name: s.attr("name") ?? "Sheet\(sheets.count + 1)", rows: grid))
        }
        return sheets
    }

    /// cellXfs indexes whose number format is a date/time.
    static func dateStyleIndexes(_ zip: ZipReader) -> Set<Int> {
        guard let d = zip.read("xl/styles.xml"), let st = XNode.parse(d) else { return [] }
        var custom: [Int: String] = [:]
        for f in st.descendants("numFmt") { if let id = f.attr("numFmtId").flatMap(Int.init) { custom[id] = f.attr("formatCode") ?? "" } }
        guard let xfs = st.first("cellXfs") else { return [] }
        var out = Set<Int>()
        for (i, xf) in xfs.all("xf").enumerated() {
            let id = Int(xf.attr("numFmtId") ?? "0") ?? 0
            if (14...22).contains(id) || (45...47).contains(id) { out.insert(i); continue }
            if let code = custom[id]?.lowercased().replacingOccurrences(of: #"\[[^\]]*\]|"[^"]*""#, with: "", options: .regularExpression),
               code.contains("y") || code.contains("d") || (code.contains("m") && code.contains("h")) { out.insert(i) }
        }
        return out
    }

    static func excelDate(_ serial: Double) -> String {
        // Excel's day 0 is 1899-12-30 (accounting for its 1900 leap-year bug).
        let date = Date(timeIntervalSince1970: (serial - 25569) * 86400)
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = serial == serial.rounded() ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }
}
