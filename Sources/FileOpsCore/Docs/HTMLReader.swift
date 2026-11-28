import Foundation

/// XHTML/HTML → Doc using the XML DOM (no WebKit, nothing loaded from the network).
/// Non-well-formed HTML is tidied with a few regexes first; if it still won't parse, the caller
/// falls back to AppKit's importer with remote references stripped.
public enum HTMLReader {
    public static func parse(_ html: String, title: String, image: ((String) -> Data?)? = nil) -> Doc? {
        guard let root = XNode.parse(tidy(html)) else { return nil }
        var doc = Doc(title: root.first("title")?.allText.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? title)
        guard let body = root.first("body") ?? Optional(root) else { return doc }
        walk(body, into: &doc.blocks, image: image)
        return doc
    }

    static func walk(_ n: XNode, into blocks: inout [Block], image: ((String) -> Data?)?) {
        for c in n.children {
            switch c.name.lowercased() {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                blocks.append(.heading(Int(String(c.name.last!)) ?? 1, runs(c)))
            case "p":
                // Images inside paragraphs become their own blocks.
                for img in c.descendants("img") { if let b = imageBlock(img, image) { blocks.append(b) } }
                let r = runs(c); if !r.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(.paragraph(r)) }
            case "ul", "ol":
                blocks.append(.list(ordered: c.name.lowercased() == "ol", items: c.all("li").map { runs($0) }))
            case "blockquote": blocks.append(.quote(runs(c)))
            case "pre": blocks.append(.code(c.allText))
            case "table":
                let rows = c.descendants("tr").map { tr in tr.children.filter { ["td", "th"].contains($0.name.lowercased()) }.map { $0.allText.collapsed } }
                if !rows.isEmpty { blocks.append(.table(rows)) }
            case "img": if let b = imageBlock(c, image) { blocks.append(b) }
            case "hr": blocks.append(.pageBreak)
            case "br", "script", "style", "head", "nav": continue
            case "#text":
                let t = c.text.collapsed; if !t.isEmpty { blocks.append(.paragraph([Run(t)])) }
            default:
                walk(c, into: &blocks, image: image)   // div, section, article, body…
            }
        }
    }

    static func imageBlock(_ img: XNode, _ loader: ((String) -> Data?)?) -> Block? {
        guard let src = img.attr("src"), !src.lowercased().hasPrefix("http"), let data = loader?(src) else { return nil }
        let ext = src.lowercased().hasSuffix(".png") ? "png" : src.lowercased().hasSuffix(".gif") ? "gif" : "jpg"
        let (w, h) = imageSize(data)
        return .image(data, ext: ext, width: w, height: h)
    }

    static func runs(_ n: XNode, bold: Bool = false, italic: Bool = false, mono: Bool = false, link: String? = nil) -> [Run] {
        var out: [Run] = []
        if !n.text.isEmpty { out.append(Run(n.text.collapsedKeepingEdges, bold: bold, italic: italic, mono: mono, link: link)) }
        for c in n.children {
            let name = c.name.lowercased()
            if name == "#text" { out.append(Run(c.text.collapsedKeepingEdges, bold: bold, italic: italic, mono: mono, link: link)); continue }
            if name == "br" { out.append(Run("\n")); continue }
            if name == "img" { continue }
            out += runs(c, bold: bold || ["b", "strong"].contains(name) || name.hasPrefix("h"),
                        italic: italic || ["i", "em"].contains(name), mono: mono || ["code", "tt", "kbd"].contains(name),
                        link: name == "a" ? (c.attr("href") ?? link) : link)
        }
        // Merge neighbours with the same style.
        var merged: [Run] = []
        for r in out where !r.text.isEmpty {
            if var last = merged.last, last.bold == r.bold, last.italic == r.italic, last.mono == r.mono, last.link == r.link {
                last.text += r.text; merged[merged.count - 1] = last
            } else { merged.append(r) }
        }
        if var f = merged.first { f.text = String(f.text.drop { $0 == " " }); merged[0] = f }
        if var l = merged.last { while l.text.hasSuffix(" ") { l.text.removeLast() }; merged[merged.count - 1] = l }
        return merged
    }

    /// Makes common HTML parseable as XML: void tags closed, entities mapped, scripts removed.
    static func tidy(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: #"(?is)<!DOCTYPE[^>]*>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<(script|style|iframe|object|embed)\b.*?</\1>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<!--.*?-->"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<(br|hr|img|meta|link|input|col|area|base|source|wbr)\b([^>]*?)/?>"#, with: "<$1$2/>", options: .regularExpression)
        for (e, r) in ["&nbsp;": "&#160;", "&mdash;": "&#8212;", "&ndash;": "&#8211;", "&hellip;": "&#8230;", "&rsquo;": "&#8217;",
                       "&lsquo;": "&#8216;", "&ldquo;": "&#8220;", "&rdquo;": "&#8221;", "&copy;": "&#169;", "&bull;": "&#8226;",
                       "&middot;": "&#183;", "&times;": "&#215;", "&euro;": "&#8364;", "&pound;": "&#163;", "&eacute;": "&#233;"] {
            s = s.replacingOccurrences(of: e, with: r)
        }
        // Bare ampersands.
        s = s.replacingOccurrences(of: #"&(?![a-zA-Z]+;|#\d+;|#x[0-9a-fA-F]+;)"#, with: "&amp;", options: .regularExpression)
        // Unquoted attributes are rare in exports; boolean attributes get a value.
        s = s.replacingOccurrences(of: #"(?i)\s(checked|disabled|selected|hidden|async|defer)(?=[\s>/])"#, with: " $1=\"$1\"", options: .regularExpression)
        if !s.lowercased().contains("<html") { s = "<html><body>\(s)</body></html>" }
        return s
    }
}

/// EPUB → Doc: reads the OPF spine in order and parses each XHTML chapter.
public enum EpubReader {
    public static func read(_ url: URL) throws -> Doc {
        let zip = try ZipReader(url: url)
        guard let container = zip.read("META-INF/container.xml").flatMap(XNode.parse),
              let opfPath = container.first("rootfile")?.attr("full-path"),
              let opf = zip.read(opfPath).flatMap(XNode.parse) else { throw FileOpsError.failed("Not a valid EPUB") }
        let base = (opfPath as NSString).deletingLastPathComponent
        func resolve(_ href: String, from dir: String) -> String {
            let raw = href.removingPercentEncoding ?? href
            let joined = dir.isEmpty ? raw : dir + "/" + raw
            var parts: [String] = []
            for p in joined.split(separator: "/") { if p == ".." { _ = parts.popLast() } else if p != "." { parts.append(String(p)) } }
            return parts.joined(separator: "/")
        }
        var manifest: [String: String] = [:]
        for item in opf.descendants("item") { if let id = item.attr("id"), let href = item.attr("href") { manifest[id] = href } }
        var doc = Doc(title: opf.first("title")?.allText.collapsed.nonEmpty ?? url.deletingPathExtension().lastPathComponent)
        doc.author = opf.first("creator")?.allText.collapsed ?? ""
        for ref in opf.descendants("itemref") {
            guard let id = ref.attr("idref"), let href = manifest[id] else { continue }
            let path = resolve(href, from: base)
            guard let data = zip.read(path) else { continue }
            let dir = (path as NSString).deletingLastPathComponent
            if let chapter = HTMLReader.parse(String(decoding: data, as: UTF8.self), title: doc.title, image: { src in zip.read(resolve(src, from: dir)) }) {
                doc.blocks += chapter.blocks
            }
        }
        return doc
    }
}

extension String {
    var collapsed: String { replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
    var collapsedKeepingEdges: String { replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression) }
    var nonEmpty: String? { isEmpty ? nil : self }
}
