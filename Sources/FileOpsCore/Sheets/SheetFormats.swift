import Foundation

// MARK: CSV / TSV

public enum CSV {
    public static func parse(_ text: String, delimiter: Character? = nil) -> [[String]] {
        let s = text.replacingOccurrences(of: "\u{FEFF}", with: "")
        let delim = delimiter ?? guessDelimiter(s)
        var rows: [[String]] = [], row: [String] = [], field = ""
        var inQuotes = false
        var it = s.makeIterator()
        var pending: Character?
        func next() -> Character? { if let p = pending { pending = nil; return p }; return it.next() }
        while let c = next() {
            if inQuotes {
                if c == "\"" {
                    if let n = next() { if n == "\"" { field.append("\"") } else { inQuotes = false; pending = n } } else { inQuotes = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty { inQuotes = true }
            else if c == delim { row.append(field); field = "" }
            else if c == "\n" || c == "\r\n" { row.append(field); rows.append(row); row = []; field = "" }
            else if c == "\r" { continue }
            else { field.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    static func guessDelimiter(_ s: String) -> Character {
        let first = s.prefix { $0 != "\n" }
        let counts: [(Character, Int)] = [",", ";", "\t", "|"].map { d in (d, first.filter { $0 == d }.count) }
        return counts.max { $0.1 < $1.1 }.flatMap { $0.1 > 0 ? $0.0 : nil } ?? ","
    }

    public static func write(_ rows: [[String]], delimiter: Character) -> String {
        rows.map { row in
            row.map { f in
                f.contains(delimiter) || f.contains("\"") || f.contains("\n") || f.contains("\r")
                    ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
            }.joined(separator: String(delimiter))
        }.joined(separator: "\r\n") + "\r\n"
    }
}

// MARK: ODS (OpenDocument spreadsheet)

public enum ODS {
    public static func read(_ url: URL) throws -> [Sheet] {
        let zip = try ZipReader(url: url)
        guard let content = zip.read("content.xml").flatMap(XNode.parse) else { throw FileOpsError.failed("Not an ODS file") }
        return content.descendants("table").filter { $0.qname == "table:table" }.map { t in
            var rows: [[Cell]] = []
            for r in t.descendants("table-row") {
                var row: [Cell] = []
                for c in r.children where c.name == "table-cell" || c.name == "covered-table-cell" {
                    let repeatN = min(Int(c.attr("number-columns-repeated") ?? "1") ?? 1, 1024)
                    let type = c.attr("value-type") ?? ""
                    let text = c.all("p").map(\.allText).joined(separator: "\n")
                    let cell: Cell
                    switch type {
                    case "float", "percentage", "currency": cell = Double(c.attr("value") ?? "").map(Cell.number) ?? .text(text)
                    case "date": cell = .text(c.attr("date-value") ?? text)
                    case "boolean": cell = .text((c.attr("boolean-value") ?? text).uppercased())
                    default: cell = text.isEmpty ? .empty : .text(text)
                    }
                    if cell == .empty && repeatN > 1 { row += [Cell](repeating: .empty, count: min(repeatN, 64)); continue }
                    row += [Cell](repeating: cell, count: repeatN)
                }
                while let l = row.last, l == .empty { row.removeLast() }
                let rr = min(Int(r.attr("number-rows-repeated") ?? "1") ?? 1, row.isEmpty ? 1 : 10_000)
                for _ in 0..<rr { rows.append(row) }
            }
            while let l = rows.last, l.isEmpty { rows.removeLast() }
            return Sheet(name: t.attr("name") ?? "Sheet", rows: rows)
        }
    }

    public static func write(_ sheets: [Sheet], to url: URL) throws {
        let zip = ZipWriter()
        zip.add("mimetype", Data("application/vnd.oasis.opendocument.spreadsheet".utf8), store: true)
        zip.add("META-INF/manifest.xml", """
        <?xml version="1.0" encoding="UTF-8"?>
        <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">
         <manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.spreadsheet"/>
         <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
        </manifest:manifest>
        """)
        var body = ""
        for sh in sheets {
            body += "<table:table table:name=\"\(sh.name.xml)\">\n"
            for row in sh.rows {
                body += "<table:table-row>"
                for c in row {
                    switch c {
                    case .empty: body += "<table:table-cell/>"
                    case .number(let d): body += "<table:table-cell office:value-type=\"float\" office:value=\"\(Cell.format(d))\"><text:p>\(Cell.format(d))</text:p></table:table-cell>"
                    case .text(let s): body += "<table:table-cell office:value-type=\"string\"><text:p>\(s.xml)</text:p></table:table-cell>"
                    }
                }
                body += "</table:table-row>\n"
            }
            body += "</table:table>\n"
        }
        zip.add("content.xml", """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" \
        xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2">
        <office:body><office:spreadsheet>
        \(body)</office:spreadsheet></office:body></office:document-content>
        """)
        try zip.write(to: url)
    }
}

// MARK: XLS (BIFF8, read-only)

public enum XLS {
    public static func read(_ url: URL) throws -> [Sheet] {
        let ole = try OLE2(url: url)
        guard let wb = ole.stream("Workbook") ?? ole.stream("Book") else { throw FileOpsError.failed("No workbook stream (not an Excel 97–2003 file?)") }
        let d = Data(wb)
        var sheetsByOffset: [(offset: Int, name: String)] = []
        var sst: [String] = []
        var sheets: [Sheet] = []
        var current: Int? = nil
        var grid: [[Cell]] = []
        var pendingFormula: (Int, Int)?
        func set(_ r: Int, _ c: Int, _ v: Cell) {
            guard r < 1_048_576, c < 16_384 else { return }
            while grid.count <= r { grid.append([]) }
            while grid[r].count <= c { grid[r].append(.empty) }
            grid[r][c] = v
        }
        var p = 0
        while p + 4 <= d.count {
            let type = d.u16(p), len = d.u16(p + 2)
            let start = p + 4
            guard start + len <= d.count else { break }
            var rec = d.subdata(in: start..<(start + len))
            p = start + len
            switch type {
            case 0x0085:  // BOUNDSHEET
                let pos = Int(rec.u32(0))
                let (name, _) = xlString(rec, at: 6, lenBytes: 1)
                if rec[5] == 0 { sheetsByOffset.append((pos, name)) }
            case 0x00FC:  // SST (+ CONTINUE records)
                var parts = [rec]
                while p + 4 <= d.count, d.u16(p) == 0x003C {
                    let l = d.u16(p + 2); parts.append(d.subdata(in: (p + 4)..<(p + 4 + l))); p += 4 + l
                }
                sst = parseSST(parts)
            case 0x0809:  // BOF
                if let i = sheetsByOffset.firstIndex(where: { $0.offset == start - 4 }) { current = i; grid = [] }
            case 0x000A:  // EOF
                if let i = current { sheets.append(Sheet(name: sheetsByOffset[i].name, rows: grid)); current = nil }
            case 0x00FD where current != nil && len >= 10:
                let idx = Int(rec.u32(6)); set(rec.u16(0), rec.u16(2), idx < sst.count ? .text(sst[idx]) : .empty)
            case 0x0203 where current != nil && len >= 14:
                set(rec.u16(0), rec.u16(2), .number(double(rec, 6)))
            case 0x027E where current != nil && len >= 10:
                set(rec.u16(0), rec.u16(2), .number(rk(rec.u32(6))))
            case 0x00BD where current != nil:
                let row = rec.u16(0), first = rec.u16(2)
                let n = (len - 6) / 6
                for k in 0..<n { set(row, first + k, .number(rk(rec.u32(4 + k * 6 + 2)))) }
            case 0x0204 where current != nil:
                set(rec.u16(0), rec.u16(2), .text(xlString(rec, at: 6, lenBytes: 2).0))
            case 0x0006 where current != nil && len >= 14:   // FORMULA: cached result
                let r = rec.u16(0), c = rec.u16(2)
                if rec.u16(12) == 0xFFFF {
                    switch rec[6] {
                    case 0: pendingFormula = (r, c)                         // string follows in STRING
                    case 1: set(r, c, .text(rec[8] != 0 ? "TRUE" : "FALSE"))
                    default: break
                    }
                } else { set(r, c, .number(double(rec, 6))) }
            case 0x0207 where current != nil:
                if let (r, c) = pendingFormula { set(r, c, .text(xlString(rec, at: 0, lenBytes: 2).0)); pendingFormula = nil }
            case 0x0205 where current != nil && len >= 8:
                if rec[7] == 0 { set(rec.u16(0), rec.u16(2), .text(rec[6] != 0 ? "TRUE" : "FALSE")) }
            default: break
            }
            rec = Data()
        }
        guard !sheets.isEmpty else { throw FileOpsError.failed("No sheets found in the workbook") }
        return sheets
    }

    static func double(_ d: Data, _ o: Int) -> Double {
        var bits: UInt64 = 0
        for k in 0..<8 { bits |= UInt64(d[d.startIndex + o + k]) << (8 * UInt64(k)) }
        return Double(bitPattern: bits)
    }

    static func rk(_ v: UInt32) -> Double {
        var x: Double = (v & 2) != 0 ? Double(Int32(bitPattern: v) >> 2) : Double(bitPattern: UInt64(v & 0xFFFF_FFFC) << 32)
        if (v & 1) != 0 { x /= 100 }
        return x
    }

    /// XLUnicodeString with 1- or 2-byte length prefix. Returns (string, bytes consumed).
    static func xlString(_ d: Data, at o: Int, lenBytes: Int) -> (String, Int) {
        guard o + lenBytes + 1 <= d.count else { return ("", 0) }
        let cch = lenBytes == 1 ? Int(d[d.startIndex + o]) : d.u16(o)
        let flags = d[d.startIndex + o + lenBytes]
        let start = o + lenBytes + 1
        if flags & 1 != 0 {
            let end = min(d.count, start + cch * 2)
            let units = stride(from: start, to: end - 1, by: 2).map { UInt16(d.u16($0)) }
            return (String(decoding: units, as: UTF16.self), end - o)
        }
        let end = min(d.count, start + cch)
        return (String(decoding: d[(d.startIndex + start)..<(d.startIndex + end)].map { UInt16($0) }, as: UTF16.self), end - o)
    }

    /// Shared string table across SST + CONTINUE records (strings may break across records).
    static func parseSST(_ parts: [Data]) -> [String] {
        guard let first = parts.first, first.count >= 8 else { return [] }
        let unique = Int(first.u32(4))
        var out: [String] = []
        out.reserveCapacity(unique)
        var part = 0
        var buf = first
        var p = 8
        func ensure(_ n: Int) -> Bool {
            while p + n > buf.count {
                if p < buf.count { return false }   // straddles in a way we don't handle
                part += 1
                guard part < parts.count else { return false }
                buf = parts[part]; p = 0
            }
            return true
        }
        while out.count < unique {
            guard ensure(3) else { break }
            let cch = buf.u16(p)
            var flags = buf[buf.startIndex + p + 2]
            p += 3
            var runs = 0, ext = 0
            if flags & 8 != 0 { guard ensure(2) else { break }; runs = buf.u16(p); p += 2 }
            if flags & 4 != 0 { guard ensure(4) else { break }; ext = Int(buf.u32(p)); p += 4 }
            var units: [UInt16] = []
            var remaining = cch
            while remaining > 0 {
                if p >= buf.count {
                    part += 1
                    guard part < parts.count else { break }
                    buf = parts[part]; p = 0
                    flags = buf[buf.startIndex]; p = 1   // continuation restarts with an option byte
                }
                let wide = flags & 1 != 0
                let avail = wide ? (buf.count - p) / 2 : buf.count - p
                let take = min(remaining, avail)
                if take <= 0 { break }
                for k in 0..<take {
                    units.append(wide ? UInt16(buf.u16(p + k * 2)) : UInt16(buf[buf.startIndex + p + k]))
                }
                p += wide ? take * 2 : take
                remaining -= take
            }
            out.append(String(decoding: units, as: UTF16.self))
            // Skip formatting runs and extended data, possibly across records.
            var skip = runs * 4 + ext
            while skip > 0 {
                let can = min(skip, buf.count - p)
                p += can; skip -= can
                if skip > 0 { part += 1; guard part < parts.count else { break }; buf = parts[part]; p = 0 }
            }
        }
        return out
    }
}
