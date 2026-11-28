import Foundation

/// Metadata in OOXML (docProps/core.xml, app.xml, custom.xml) and ODF (meta.xml) packages,
/// rewritten by copying every other ZIP entry untouched.
enum OfficeMeta {
    static let ooxml: Set<String> = ["docx", "xlsx", "pptx", "docm", "xlsm", "pptm"]
    static let odf: Set<String> = ["odt", "ods", "odp"]

    static func supports(_ url: URL) -> Bool {
        let e = url.pathExtension.lowercased()
        return ooxml.contains(e) || odf.contains(e)
    }

    static func read(_ url: URL) throws -> [MetaField] {
        let zip = try ZipReader(url: url)
        var out: [MetaField] = []
        let isODF = odf.contains(url.pathExtension.lowercased())
        let parts = isODF ? [("meta.xml", "Document")] : [("docProps/core.xml", "Core"), ("docProps/app.xml", "App"), ("docProps/custom.xml", "Custom")]
        for (part, group) in parts {
            guard let root = zip.read(part).flatMap(XNode.parse) else { continue }
            let holder = isODF ? (root.first("meta") ?? root) : root
            for c in holder.children where c.name != "#text" {
                if group == "Custom" {
                    let name = c.attr("name") ?? c.name
                    out.append(MetaField(key: "custom:\(name)", group: group, name: name, value: c.allText.collapsed, editable: false))
                    continue
                }
                if c.children.contains(where: { $0.name != "#text" }) && !isODF { continue }   // e.g. HeadingPairs vectors
                let editable = group == "Core" || (isODF && ["title", "subject", "description", "creator", "initial-creator", "keyword"].contains(c.name))
                out.append(MetaField(key: "\(isODF ? "odf" : group.lowercased()):\(c.qname)", group: group, name: c.qname,
                                     value: c.allText.collapsed, editable: editable))
            }
        }
        return out
    }

    static func write(_ url: URL, changes: [String: String?], strip: Bool, ctx: JobContext) throws -> URL {
        let zip = try ZipReader(url: url)
        let ext = url.pathExtension.lowercased()
        let isODF = odf.contains(ext)
        let out = ctx.outputURL(for: url, ext: ext, suffix: strip ? "-clean" : "-edited")
        var replacements: [String: Data] = [:]
        if isODF {
            replacements["meta.xml"] = Data(odfMeta(zip.read("meta.xml"), changes: changes, strip: strip).utf8)
        } else {
            replacements["docProps/core.xml"] = Data(coreXML(zip.read("docProps/core.xml"), changes: changes, strip: strip).utf8)
            if strip {
                replacements["docProps/app.xml"] = Data(OOXML.app().utf8)
                if zip.read("docProps/custom.xml") != nil {
                    replacements["docProps/custom.xml"] = Data("""
                    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                    <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/custom-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"/>
                    """.utf8)
                }
                // Word keeps author names for comments/revisions here.
                if zip.read("word/people.xml") != nil {
                    replacements["word/people.xml"] = Data("""
                    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                    <w15:people xmlns:w15="http://schemas.microsoft.com/office/word/2012/wordml"/>
                    """.utf8)
                }
            }
        }
        let w = ZipWriter()
        for e in zip.entries {
            guard let data = replacements[e.name] ?? zip.read(e) else { continue }
            w.add(e.name, data, store: e.name == "mimetype")
        }
        try w.write(to: out)
        return out
    }

    static func coreXML(_ old: Data?, changes: [String: String?], strip: Bool) -> String {
        var values: [String: String] = [:]
        if !strip, let root = old.flatMap(XNode.parse) {
            for c in root.children where c.name != "#text" { values[c.qname] = c.allText.collapsed }
        }
        for (k, v) in changes where k.hasPrefix("core:") {
            let q = String(k.dropFirst(5))
            if let v, !v.isEmpty { values[q] = v } else { values.removeValue(forKey: q) }
        }
        var body = ""
        for (q, v) in values.sorted(by: { $0.key < $1.key }) {
            let typed = q.hasPrefix("dcterms:") ? " xsi:type=\"dcterms:W3CDTF\"" : ""
            body += "<\(q)\(typed)>\(v.xml)</\(q)>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" \
        xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" \
        xmlns:dcmitype="http://purl.org/dc/dcmitype/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">\(body)</cp:coreProperties>
        """
    }

    static func odfMeta(_ old: Data?, changes: [String: String?], strip: Bool) -> String {
        var values: [(String, String)] = []
        if !strip, let root = old.flatMap(XNode.parse), let meta = root.first("meta") {
            for c in meta.children where c.name != "#text" && !c.children.contains(where: { $0.name != "#text" }) {
                values.append((c.qname, c.allText.collapsed))
            }
        }
        for (k, v) in changes where k.hasPrefix("odf:") {
            let q = String(k.dropFirst(4))
            values.removeAll { $0.0 == q }
            if let v, !v.isEmpty { values.append((q, v)) }
        }
        let body = values.map { "<\($0.0)>\($0.1.xml)</\($0.0)>" }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-meta xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:meta="urn:oasis:names:tc:opendocument:xmlns:meta:1.0" \
        xmlns:dc="http://purl.org/dc/elements/1.1/" office:version="1.2"><office:meta>\(body)</office:meta></office:document-meta>
        """
    }
}
