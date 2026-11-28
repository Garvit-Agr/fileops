import Foundation
import CoreGraphics
import ImageIO

/// Format-neutral document used when converting between PDF, Markdown, EPUB, DOCX and HTML.
public struct Run: Sendable, Equatable {
    public var text: String
    public var bold = false, italic = false, underline = false, mono = false
    public var size: Double? = nil
    public var link: String? = nil
    public init(_ text: String, bold: Bool = false, italic: Bool = false, underline: Bool = false, mono: Bool = false, size: Double? = nil, link: String? = nil) {
        self.text = text; self.bold = bold; self.italic = italic; self.underline = underline; self.mono = mono; self.size = size; self.link = link
    }
}

public enum Block: Sendable {
    case heading(Int, [Run])
    case paragraph([Run])
    case list(ordered: Bool, items: [[Run]])
    case quote([Run])
    case code(String)
    case image(Data, ext: String, width: Double, height: Double)   // size in points
    case table([[String]])
    case pageBreak
}

public struct Doc: Sendable {
    public var title: String
    public var author: String = ""
    public var blocks: [Block] = []
    public init(title: String, blocks: [Block] = []) { self.title = title; self.blocks = blocks }

    public var plainText: String {
        blocks.map { b -> String in
            switch b {
            case .heading(_, let r), .paragraph(let r), .quote(let r): return r.map(\.text).joined()
            case .list(let ordered, let items):
                return items.enumerated().map { (ordered ? "\($0.offset + 1). " : "• ") + $0.element.map(\.text).joined() }.joined(separator: "\n")
            case .code(let s): return s
            case .table(let rows): return rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
            case .image: return ""
            case .pageBreak: return "\u{0C}"
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
    }
}

func imageSize(_ data: Data) -> (Double, Double) {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
          let w = p[kCGImagePropertyPixelWidth as String] as? Double, let h = p[kCGImagePropertyPixelHeight as String] as? Double else { return (300, 200) }
    return (w * 0.75, h * 0.75)   // assume 96 dpi
}

// MARK: Markdown

public enum MarkdownWriter {
    public static func write(_ doc: Doc, imageDir: String? = nil, saveImage: ((Data, String) -> String?)? = nil) -> String {
        var out: [String] = []
        for b in doc.blocks {
            switch b {
            case .heading(let l, let r): out.append(String(repeating: "#", count: min(max(l, 1), 6)) + " " + inline(r))
            case .paragraph(let r): let s = inline(r); if !s.trimmingCharacters(in: .whitespaces).isEmpty { out.append(s) }
            case .quote(let r): out.append("> " + inline(r))
            case .list(let ordered, let items):
                out.append(items.enumerated().map { (ordered ? "\($0.offset + 1). " : "- ") + inline($0.element) }.joined(separator: "\n"))
            case .code(let s): out.append("```\n\(s)\n```")
            case .table(let rows):
                guard let head = rows.first else { continue }
                let cols = rows.map(\.count).max() ?? head.count
                func row(_ r: [String]) -> String { "| " + (0..<cols).map { $0 < r.count ? r[$0].replacingOccurrences(of: "|", with: "\\|") : "" }.joined(separator: " | ") + " |" }
                out.append(([row(head), "|" + String(repeating: " --- |", count: cols)] + rows.dropFirst().map(row)).joined(separator: "\n"))
            case .image(let data, let ext, _, _):
                if let path = saveImage?(data, ext) { out.append("![](\(path))") }
            case .pageBreak: out.append("---")
            }
        }
        return out.joined(separator: "\n\n") + "\n"
    }

    static func inline(_ runs: [Run]) -> String {
        runs.map { r -> String in
            var t = r.text
            if r.mono { return "`\(t)`" }
            let core = t.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty else { return t }
            let lead = String(t.prefix { $0 == " " }), trail = String(t.reversed().prefix { $0 == " " })
            t = core
            if r.bold && r.italic { t = "***\(t)***" } else if r.bold { t = "**\(t)**" } else if r.italic { t = "*\(t)*" }
            if let l = r.link { t = "[\(t)](\(l))" }
            return lead + t + trail
        }.joined()
    }
}

// MARK: HTML (also the XHTML body for EPUB)

public enum HTMLWriter {
    public static func body(_ doc: Doc, image: (Data, String) -> String?) -> String {
        var out = ""
        for b in doc.blocks {
            switch b {
            case .heading(let l, let r): let n = min(max(l, 1), 6); out += "<h\(n)>\(inline(r))</h\(n)>\n"
            case .paragraph(let r): out += "<p>\(inline(r))</p>\n"
            case .quote(let r): out += "<blockquote><p>\(inline(r))</p></blockquote>\n"
            case .list(let ordered, let items):
                let tag = ordered ? "ol" : "ul"
                out += "<\(tag)>\n" + items.map { "  <li>\(inline($0))</li>\n" }.joined() + "</\(tag)>\n"
            case .code(let s): out += "<pre><code>\(s.xml)</code></pre>\n"
            case .table(let rows):
                out += "<table>\n" + rows.enumerated().map { i, r in
                    let tag = i == 0 ? "th" : "td"
                    return "<tr>" + r.map { "<\(tag)>\($0.xml)</\(tag)>" }.joined() + "</tr>\n"
                }.joined() + "</table>\n"
            case .image(let data, let ext, let w, _):
                if let src = image(data, ext) { out += "<p><img src=\"\(src.xml)\" alt=\"\" style=\"max-width:100%;width:\(Int(w))px\"/></p>\n" }
            case .pageBreak: out += "<hr class=\"page\"/>\n"
            }
        }
        return out
    }

    static func inline(_ runs: [Run]) -> String {
        runs.map { r in
            var t = r.text.xml.replacingOccurrences(of: "\n", with: "<br/>")
            if r.mono { t = "<code>\(t)</code>" }
            if r.bold { t = "<strong>\(t)</strong>" }
            if r.italic { t = "<em>\(t)</em>" }
            if r.underline { t = "<u>\(t)</u>" }
            if let l = r.link { t = "<a href=\"\(l.xml)\">\(t)</a>" }
            return t
        }.joined()
    }

    static let css = """
    body{font-family:-apple-system,Helvetica,sans-serif;line-height:1.5;max-width:46em;margin:2em auto;padding:0 1em;color:#222}
    table{border-collapse:collapse}td,th{border:1px solid #bbb;padding:4px 8px}th{background:#f0f0f0}
    pre{background:#f6f6f6;padding:8px;overflow:auto}blockquote{border-left:3px solid #ccc;margin-left:0;padding-left:1em;color:#555}
    hr.page{border:0;border-top:1px dashed #ccc;margin:2em 0}
    """

    /// Self-contained HTML page (images inlined as data URIs).
    public static func page(_ doc: Doc) -> String {
        let b = body(doc) { data, ext in "data:image/\(ext == "jpg" ? "jpeg" : ext);base64,\(data.base64EncodedString())" }
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"/><title>\(doc.title.xml)</title><style>\(css)</style></head>
        <body>
        \(b)</body></html>
        """
    }
}

// MARK: EPUB 3 (with an EPUB 2 NCX for older readers)

public enum EpubWriter {
    public static func write(_ doc: Doc, to url: URL) throws {
        let zip = ZipWriter()
        zip.add("mimetype", Data("application/epub+zip".utf8), store: true)   // must be first and uncompressed
        zip.add("META-INF/container.xml", """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """)
        // Split into chapters at level-1/2 headings (or one chapter if none).
        var chapters: [(String, [Block])] = []
        for b in doc.blocks {
            if case .heading(let l, let r) = b, l <= 2 { chapters.append((r.map(\.text).joined(), [b])) }
            else if chapters.isEmpty { chapters.append((doc.title, [b])) }
            else { chapters[chapters.count - 1].1.append(b) }
        }
        if chapters.isEmpty { chapters = [(doc.title, [])] }
        var images: [(String, String)] = []   // (href, media type)
        var manifest = "", spine = "", navItems = "", ncxPoints = ""
        for (i, ch) in chapters.enumerated() {
            let name = String(format: "chapter%03d.xhtml", i + 1)
            var sub = Doc(title: ch.0); sub.blocks = ch.1
            let body = HTMLWriter.body(sub) { data, ext in
                let href = "images/img\(images.count + 1).\(ext)"
                zip.add("OEBPS/" + href, data, store: true)
                images.append((href, ext == "png" ? "image/png" : ext == "gif" ? "image/gif" : "image/jpeg"))
                return href
            }
            zip.add("OEBPS/\(name)", """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
            <head><meta charset="utf-8"/><title>\(ch.0.xml)</title><link rel="stylesheet" href="style.css" type="text/css"/></head>
            <body>
            \(body)</body></html>
            """)
            manifest += "    <item id=\"c\(i + 1)\" href=\"\(name)\" media-type=\"application/xhtml+xml\"/>\n"
            spine += "    <itemref idref=\"c\(i + 1)\"/>\n"
            navItems += "      <li><a href=\"\(name)\">\(ch.0.xml)</a></li>\n"
            ncxPoints += "    <navPoint id=\"n\(i + 1)\" playOrder=\"\(i + 1)\"><navLabel><text>\(ch.0.xml)</text></navLabel><content src=\"\(name)\"/></navPoint>\n"
        }
        for (i, img) in images.enumerated() { manifest += "    <item id=\"i\(i + 1)\" href=\"\(img.0)\" media-type=\"\(img.1)\"/>\n" }
        zip.add("OEBPS/style.css", HTMLWriter.css)
        zip.add("OEBPS/nav.xhtml", """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><meta charset="utf-8"/><title>Contents</title></head>
        <body><nav epub:type="toc" id="toc"><h1>Contents</h1><ol>
        \(navItems)    </ol></nav></body></html>
        """)
        let uid = "urn:uuid:\(UUID().uuidString.lowercased())"
        zip.add("OEBPS/toc.ncx", """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <head><meta name="dtb:uid" content="\(uid)"/></head>
          <docTitle><text>\(doc.title.xml)</text></docTitle>
          <navMap>
        \(ncxPoints)  </navMap>
        </ncx>
        """)
        let modified = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        zip.add("OEBPS/content.opf", """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="uid">\(uid)</dc:identifier>
            <dc:title>\(doc.title.xml)</dc:title>
            <dc:language>en</dc:language>
            \(doc.author.isEmpty ? "" : "<dc:creator>\(doc.author.xml)</dc:creator>")
            <meta property="dcterms:modified">\(modified)</meta>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="css" href="style.css" media-type="text/css"/>
        \(manifest)  </manifest>
          <spine toc="ncx">
        \(spine)  </spine>
        </package>
        """)
        try zip.write(to: url)
    }
}
