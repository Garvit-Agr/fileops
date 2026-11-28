import Foundation
import CoreText
import CoreGraphics
import AppKit

struct SheetConverter: Converter {
    let id = "sheet"
    static let inputs: Set<String> = ["xlsx", "xls", "ods", "csv", "tsv"]

    func outputs(for input: URL) -> [OutputFormat] {
        let e = input.pathExtension.lowercased()
        guard Self.inputs.contains(e) else { return [] }
        return ["xlsx", "ods", "csv", "tsv", "pdf", "html"].filter { $0 != e }.map { OutputFormat($0) }
    }

    static func read(_ url: URL) throws -> [Sheet] {
        let name = url.deletingPathExtension().lastPathComponent
        switch url.pathExtension.lowercased() {
        case "xlsx": return try XlsxReader.read(url)
        case "xls": return try XLS.read(url)
        case "ods": return try ODS.read(url)
        case "tsv": return [Sheet(name: name, rows: CSV.parse(try text(url), delimiter: "\t").map { $0.map(Cell.infer) })]
        default: return [Sheet(name: name, rows: CSV.parse(try text(url)).map { $0.map(Cell.infer) })]
        }
    }

    static func text(_ url: URL) throws -> String {
        let d = try Data(contentsOf: url)
        return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .windowsCP1252) ?? String(decoding: d, as: UTF8.self)
    }

    func convert(_ input: URL, to format: OutputFormat, params: Params, ctx: JobContext) async throws -> [URL] {
        ctx.progress(0.1, "Reading")
        let sheets = try Self.read(input).filter { !$0.rows.isEmpty }
        guard !sheets.isEmpty else { throw FileOpsError.failed("The spreadsheet is empty") }
        ctx.progress(0.5, "Writing")
        switch format.ext {
        case "xlsx":
            let out = ctx.outputURL(for: input, ext: "xlsx")
            try XlsxWriter.write(sheets, to: out, boldHeader: false); return [out]
        case "ods":
            let out = ctx.outputURL(for: input, ext: "ods")
            try ODS.write(sheets, to: out); return [out]
        case "csv", "tsv":
            let delim: Character = format.ext == "csv" ? "," : "\t"
            if sheets.count == 1 {
                let out = ctx.outputURL(for: input, ext: format.ext)
                try CSV.write(sheets[0].strings, delimiter: delim).write(to: out, atomically: true, encoding: .utf8)
                return [out]
            }
            let folder = try ctx.outputFolder(for: input, suffix: " sheets")   // CSV holds one sheet: one file each
            for s in sheets {
                let name = s.name.replacingOccurrences(of: "/", with: "-")
                try CSV.write(s.strings, delimiter: delim).write(to: folder.appendingPathComponent("\(name).\(format.ext)"), atomically: true, encoding: .utf8)
            }
            return [folder]
        case "pdf":
            let out = ctx.outputURL(for: input, ext: "pdf")
            try TablePDF.write(sheets, to: out); return [out]
        case "html":
            let out = ctx.outputURL(for: input, ext: "html")
            var d = Doc(title: input.deletingPathExtension().lastPathComponent)
            for s in sheets { if sheets.count > 1 { d.blocks.append(.heading(2, [Run(s.name)])) }; d.blocks.append(.table(s.strings)) }
            try HTMLWriter.page(d).write(to: out, atomically: true, encoding: .utf8)
            return [out]
        default: throw FileOpsError.unsupported(format.ext)
        }
    }
}

/// Paginated table rendering: column widths from content, landscape for wide sheets,
/// wrapped cells, header row repeated on every page.
enum TablePDF {
    static func write(_ sheets: [Sheet], to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL), let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw FileOpsError.failed("Can't create PDF")
        }
        let margin: CGFloat = 36
        for sheet in sheets {
            let rows = sheet.strings
            let cols = rows.map(\.count).max() ?? 0
            guard cols > 0 else { continue }
            var fontSize: CGFloat = 9
            func width(_ s: String, _ size: CGFloat) -> CGFloat {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size)]))
                return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
            var widths = (0..<cols).map { c in min(200, max(24, rows.prefix(500).map { c < $0.count ? width($0[c], fontSize) : 0 }.max() ?? 0) + 8) }
            var total = widths.reduce(0, +)
            let landscape = total > 595 - 2 * margin
            let page = landscape ? CGRect(x: 0, y: 0, width: 842, height: 595) : CGRect(x: 0, y: 0, width: 595, height: 842)
            let avail = page.width - 2 * margin
            if total > avail {
                let s = max(0.55, avail / total)
                fontSize = max(6, fontSize * s)
                widths = widths.map { $0 * avail / total }
                total = avail
            }
            var y: CGFloat = 0
            var pageOpen = false
            func cellHeight(_ text: String, _ w: CGFloat, bold: Bool) -> CGFloat {
                let attr = NSAttributedString(string: text, attributes: [.font: bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize)])
                let fs = CTFramesetterCreateWithAttributedString(attr)
                let size = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil, CGSize(width: w - 6, height: 2000), nil)
                return min(ceil(size.height) + 6, 300)
            }
            func drawRow(_ row: [String], bold: Bool) {
                let h = (0..<cols).map { c in cellHeight(c < row.count ? row[c] : "", widths[c], bold: bold) }.max() ?? 14
                var x = margin
                for c in 0..<cols {
                    let rect = CGRect(x: x, y: page.height - margin - y - h, width: widths[c], height: h)
                    if bold { pdf.setFillColor(CGColor(gray: 0.93, alpha: 1)); pdf.fill(rect) }
                    pdf.setStrokeColor(CGColor(gray: 0.7, alpha: 1)); pdf.setLineWidth(0.4); pdf.stroke(rect)
                    let text = c < row.count ? row[c] : ""
                    if !text.isEmpty {
                        let attr = NSAttributedString(string: text, attributes: [.font: bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize),
                                                                                  .foregroundColor: NSColor.black])
                        let fs = CTFramesetterCreateWithAttributedString(attr)
                        let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: rect.insetBy(dx: 3, dy: 3), transform: nil), nil)
                        CTFrameDraw(frame, pdf)
                    }
                    x += widths[c]
                }
                y += h
            }
            func newPage() {
                if pageOpen { pdf.endPDFPage() }
                var mb = page
                pdf.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &mb, count: MemoryLayout<CGRect>.size)] as CFDictionary)
                pageOpen = true
                y = 0
                let title = CTLineCreateWithAttributedString(NSAttributedString(string: sheet.name, attributes: [.font: NSFont.boldSystemFont(ofSize: 11)]))
                pdf.textPosition = CGPoint(x: margin, y: page.height - margin + 8)
                CTLineDraw(title, pdf)
                if let header = rows.first { drawRow(header, bold: true) }
            }
            newPage()
            for row in rows.dropFirst() {
                let h = (0..<cols).map { c in cellHeight(c < row.count ? row[c] : "", widths[c], bold: false) }.max() ?? 14
                if y + h > page.height - 2 * margin { newPage() }
                drawRow(row, bold: false)
            }
            if pageOpen { pdf.endPDFPage() }
        }
        pdf.closePDF()
    }
}
