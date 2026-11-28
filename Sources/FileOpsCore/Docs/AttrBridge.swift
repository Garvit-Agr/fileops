import Foundation
import AppKit

/// Bridges AppKit's document importers/exporters (RTF, RTFD, DOC, DOCX, ODT, WordML, HTML, text)
/// and the Doc model, plus PDF output with TextKit pagination.
public enum AttrBridge {
    static let nativeRead: [String: NSAttributedString.DocumentType] = [
        "rtf": .rtf, "rtfd": .rtfd, "doc": .docFormat, "docx": .officeOpenXML, "odt": .openDocument,
        "wordml": .wordML, "txt": .plain, "text": .plain,
    ]

    /// Reads any AppKit-supported text document. HTML goes through here only as a fallback, with
    /// remote references removed so nothing is fetched.
    public static func read(_ url: URL) async throws -> NSAttributedString {
        let ext = url.pathExtension.lowercased()
        if ext == "textclipping" {
            return NSAttributedString(string: try TextClipping.read(url))
        }
        if ext == "html" || ext == "htm" {
            let html = try String(contentsOf: url, encoding: .utf8)
            return try await readHTML(html)
        }
        guard let type = nativeRead[ext] else { throw FileOpsError.unsupported(ext) }
        if ext == "rtfd" {
            return try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil)
        }
        let data = try Data(contentsOf: url)
        var opts: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: type]
        if type == .plain { opts[.characterEncoding] = String.Encoding.utf8.rawValue }
        return try NSAttributedString(data: data, options: opts, documentAttributes: nil)
    }

    @MainActor static func readHTMLMain(_ html: String) throws -> NSAttributedString {
        var safe = html.replacingOccurrences(of: #"(?is)<(script|iframe|object|embed|link)\b.*?(</\1>|/?>)"#, with: "", options: .regularExpression)
        safe = safe.replacingOccurrences(of: #"(?i)\s(src|href|background|srcset|poster)\s*=\s*("|')\s*(https?:|//)[^"']*\2"#, with: "", options: .regularExpression)
        safe = safe.replacingOccurrences(of: #"(?i)url\(\s*['"]?(https?:|//)[^)]*\)"#, with: "none", options: .regularExpression)
        return try NSAttributedString(data: Data(safe.utf8), options: [.documentType: NSAttributedString.DocumentType.html,
                                                                        .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
    }
    static func readHTML(_ html: String) async throws -> NSAttributedString {
        try await MainActor.run { Unchecked(try readHTMLMain(html)) }.value
    }

    static let nativeWrite: [String: NSAttributedString.DocumentType] = [
        "rtf": .rtf, "docx": .officeOpenXML, "odt": .openDocument, "doc": .docFormat, "html": .html, "txt": .plain,
    ]

    public static func write(_ attr: NSAttributedString, to url: URL, ext: String, title: String) throws {
        if ext == "pdf" { try writePDF(attr, to: url); return }
        guard let type = nativeWrite[ext] else { throw FileOpsError.unsupported(ext) }
        var attrs: [NSAttributedString.DocumentAttributeKey: Any] = [.documentType: type, .title: title]
        if type == .plain || type == .html { attrs[.characterEncoding] = String.Encoding.utf8.rawValue }
        if type == .html { attrs[.excludedElements] = ["XML", "DOCTYPE"] }
        let data = try attr.data(from: NSRange(location: 0, length: attr.length), documentAttributes: attrs)
        try data.write(to: url)
    }

    /// A4 pages, 2 cm margins, drawn by TextKit so attachments (images) and tables render too.
    public static func writePDF(_ attr: NSAttributedString, to url: URL) throws {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 57
        let size = CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin)
        let storage = NSTextStorage(attributedString: attr.length == 0 ? NSAttributedString(string: " ") : attr)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var containers: [NSTextContainer] = []
        repeat {
            let c = NSTextContainer(size: size)
            c.lineFragmentPadding = 0
            layout.addTextContainer(c)
            containers.append(c)
            layout.ensureLayout(for: c)
        } while layout.glyphRange(for: containers.last!).upperBound < layout.numberOfGlyphs && containers.count < 5000

        var box = page
        guard let consumer = CGDataConsumer(url: url as CFURL), let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw FileOpsError.failed("Can't create PDF")
        }
        for c in containers {
            let range = layout.glyphRange(for: c)
            if range.length == 0 && containers.count > 1 { continue }
            pdf.beginPDFPage(nil)
            pdf.saveGState()
            // TextKit draws in a flipped space.
            pdf.translateBy(x: 0, y: page.height)
            pdf.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: true)
            let origin = CGPoint(x: margin, y: margin)
            layout.drawBackground(forGlyphRange: range, at: origin)
            layout.drawGlyphs(forGlyphRange: range, at: origin)
            NSGraphicsContext.restoreGraphicsState()
            pdf.restoreGState()
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }

    // MARK: Doc ↔ NSAttributedString

    public static func attributed(_ doc: Doc) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 12)
        func font(_ r: Run, base: NSFont) -> NSFont {
            var f = r.mono ? NSFont.monospacedSystemFont(ofSize: base.pointSize - 1, weight: .regular) : base
            if let s = r.size { f = NSFont(descriptor: f.fontDescriptor, size: CGFloat(s)) ?? f }
            var traits: NSFontDescriptor.SymbolicTraits = []
            if r.bold { traits.insert(.bold) }
            if r.italic { traits.insert(.italic) }
            if !traits.isEmpty { f = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(traits)), size: f.pointSize) ?? f }
            return f
        }
        func para(_ runs: [Run], base: NSFont, style: NSParagraphStyle? = nil, prefix: String = "") {
            let ps = style ?? { let p = NSMutableParagraphStyle(); p.paragraphSpacing = 6; return p }()
            if !prefix.isEmpty { out.append(NSAttributedString(string: prefix, attributes: [.font: base, .paragraphStyle: ps])) }
            for r in runs {
                var a: [NSAttributedString.Key: Any] = [.font: font(r, base: base), .paragraphStyle: ps]
                if r.underline { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if let l = r.link, let u = URL(string: l) { a[.link] = u }
                out.append(NSAttributedString(string: r.text, attributes: a))
            }
            out.append(NSAttributedString(string: "\n", attributes: [.font: base, .paragraphStyle: ps]))
        }
        for b in doc.blocks {
            switch b {
            case .heading(let l, let r):
                let p = NSMutableParagraphStyle(); p.paragraphSpacingBefore = 10; p.paragraphSpacing = 4
                p.headerLevel = l
                para(r.map { var x = $0; x.bold = true; return x }, base: NSFont.systemFont(ofSize: [24, 19, 16, 14, 13, 12][min(max(l, 1), 6) - 1]), style: p)
            case .paragraph(let r): para(r, base: body)
            case .quote(let r):
                let p = NSMutableParagraphStyle(); p.headIndent = 24; p.firstLineHeadIndent = 24; p.paragraphSpacing = 6
                para(r.map { var x = $0; x.italic = true; return x }, base: body, style: p)
            case .code(let s):
                let p = NSMutableParagraphStyle(); p.paragraphSpacing = 6
                para([Run(s, mono: true)], base: body, style: p)
            case .list(let ordered, let items):
                let list = NSTextList(markerFormat: ordered ? .decimal : .disc, options: 0)
                let p = NSMutableParagraphStyle(); p.textLists = [list]; p.headIndent = 28; p.firstLineHeadIndent = 10; p.paragraphSpacing = 3
                p.tabStops = [NSTextTab(textAlignment: .left, location: 28)]
                for (i, it) in items.enumerated() {
                    para(it, base: body, style: p, prefix: list.marker(forItemNumber: i + 1) + "\t")
                }
            case .table(let rows):
                let table = NSTextTable()
                table.numberOfColumns = rows.map(\.count).max() ?? 1
                table.setContentWidth(100, type: .percentageValueType)
                for (ri, row) in rows.enumerated() {
                    for c in 0..<table.numberOfColumns {
                        let block = NSTextTableBlock(table: table, startingRow: ri, rowSpan: 1, startingColumn: c, columnSpan: 1)
                        block.setWidth(0.5, type: .absoluteValueType, for: .border)
                        block.setBorderColor(.gray)
                        block.setWidth(3, type: .absoluteValueType, for: .padding)
                        let p = NSMutableParagraphStyle(); p.textBlocks = [block]
                        let text = c < row.count ? row[c] : ""
                        out.append(NSAttributedString(string: text + "\n", attributes: [.font: ri == 0 ? NSFont.boldSystemFont(ofSize: 11) : NSFont.systemFont(ofSize: 11), .paragraphStyle: p]))
                    }
                }
            case .image(let data, let ext, let w, let h):
                let wrapper = FileWrapper(regularFileWithContents: data)
                wrapper.preferredFilename = "image.\(ext)"
                let att = NSTextAttachment(fileWrapper: wrapper)
                let maxW = 480.0
                let scale = min(1, maxW / max(w, 1))
                att.bounds = CGRect(x: 0, y: 0, width: w * scale, height: h * scale)
                if let img = NSImage(data: data) { att.image = img }
                out.append(NSAttributedString(attachment: att))
                out.append(NSAttributedString(string: "\n"))
            case .pageBreak:
                out.append(NSAttributedString(string: "\u{0C}"))
            }
        }
        return out
    }

    /// Attributed text → Doc: headings by size/bold, lists from NSTextList, runs by font traits, images from attachments.
    public static func doc(_ attr: NSAttributedString, title: String) -> Doc {
        var doc = Doc(title: title)
        let s = attr.string as NSString
        // Body size: most common font size by character count.
        var hist: [Int: Int] = [:]
        attr.enumerateAttribute(.font, in: NSRange(location: 0, length: attr.length)) { v, r, _ in
            if let f = v as? NSFont { hist[Int(f.pointSize.rounded()), default: 0] += r.length }
        }
        let body = CGFloat(hist.max { $0.value < $1.value }?.key ?? 12)
        var listItems: [[Run]] = [], listOrdered = false
        var tableRows: [[String]] = [], tableRow: [String] = [], currentTable: NSTextTable?, currentRow = -1
        func flushList() { if !listItems.isEmpty { doc.blocks.append(.list(ordered: listOrdered, items: listItems)); listItems = [] } }
        func flushTable() {
            if !tableRow.isEmpty { tableRows.append(tableRow); tableRow = [] }
            if !tableRows.isEmpty { doc.blocks.append(.table(tableRows)); tableRows = [] }
            currentTable = nil; currentRow = -1
        }
        s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: .byParagraphs) { _, range, _, _ in
            guard range.length > 0 else { flushList(); return }
            let ps = attr.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            // Table cells.
            if let block = ps?.textBlocks.first as? NSTextTableBlock {
                flushList()
                if block.table !== currentTable { flushTable(); currentTable = block.table }
                if block.startingRow != currentRow { if !tableRow.isEmpty { tableRows.append(tableRow) }; tableRow = []; currentRow = block.startingRow }
                tableRow.append(s.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines))
                return
            } else if currentTable != nil { flushTable() }
            var runs: [Run] = []
            var images: [Block] = []
            attr.enumerateAttributes(in: range) { a, r, _ in
                if let att = a[.attachment] as? NSTextAttachment {
                    if let data = att.fileWrapper?.regularFileContents ?? att.image?.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
                        let name = att.fileWrapper?.preferredFilename?.lowercased() ?? "image.png"
                        let ext = name.hasSuffix(".jpg") || name.hasSuffix(".jpeg") ? "jpg" : name.hasSuffix(".gif") ? "gif" : "png"
                        let (w, h) = att.bounds.width > 0 ? (Double(att.bounds.width), Double(att.bounds.height)) : imageSize(data)
                        images.append(.image(data, ext: ext, width: w, height: h))
                    }
                    return
                }
                let text = s.substring(with: r).replacingOccurrences(of: "\u{FFFC}", with: "")
                guard !text.isEmpty else { return }
                let f = a[.font] as? NSFont
                let traits = f?.fontDescriptor.symbolicTraits ?? []
                let link = (a[.link] as? URL)?.absoluteString ?? (a[.link] as? String)
                var run = Run(text, bold: traits.contains(.bold), italic: traits.contains(.italic),
                              underline: (a[.underlineStyle] as? Int ?? 0) != 0 && link == nil, mono: traits.contains(.monoSpace), link: link)
                if let f, abs(f.pointSize - body) > 0.5 { run.size = Double(f.pointSize) }
                if var last = runs.last, last.bold == run.bold, last.italic == run.italic, last.mono == run.mono, last.link == run.link, last.size == run.size {
                    last.text += run.text; runs[runs.count - 1] = last
                } else { runs.append(run) }
            }
            let plain = runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if let list = ps?.textLists.first {
                // Strip the visible marker AppKit puts at the start of list items.
                if var first = runs.first {
                    first.text = first.text.replacingOccurrences(of: #"^\s*\t?[^\t]*\t"#, with: "", options: .regularExpression)
                    runs[0] = first
                }
                let ordered = ![NSTextList.MarkerFormat.disc, .circle, .square, .hyphen, .box, .check, .diamond].contains(list.markerFormat)
                if !listItems.isEmpty && ordered != listOrdered { flushList() }
                listOrdered = ordered
                listItems.append(runs.map { var r = $0; r.size = nil; return r })
                return
            }
            flushList()
            doc.blocks += images
            guard !plain.isEmpty else { return }
            let maxSize = runs.compactMap(\.size).max() ?? Double(body)
            let allBold = runs.allSatisfy { $0.bold || $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            if let level = ps?.headerLevel, level > 0 {
                doc.blocks.append(.heading(level, [Run(plain)]))
            } else if maxSize >= Double(body) * 1.3 && plain.count < 150 {
                let level = maxSize >= Double(body) * 1.9 ? 1 : maxSize >= Double(body) * 1.5 ? 2 : 3
                doc.blocks.append(.heading(level, [Run(plain)]))
            } else if allBold && plain.count < 80 && !plain.hasSuffix(".") {
                doc.blocks.append(.heading(4, [Run(plain)]))
            } else {
                doc.blocks.append(.paragraph(runs.map { var r = $0; r.size = nil; return r }))
            }
        }
        flushList(); flushTable()
        return doc
    }
}

enum TextClipping {
    static func read(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let uti = plist["UTI-Data"] as? [String: Any] {
            for key in ["public.utf8-plain-text", "public.plain-text", "public.utf16-plain-text"] {
                if let s = uti[key] as? String { return s }
                if let d = uti[key] as? Data, let s = String(data: d, encoding: key.contains("utf16") ? .utf16 : .utf8) { return s }
            }
            if let rtf = uti["public.rtf"] as? Data, let a = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
                return a.string
            }
        }
        throw FileOpsError.failed("Couldn't read text clipping")
    }
}

/// Carries an immutable NSAttributedString across an actor hop (the type isn't marked Sendable).
struct Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
