import Foundation
import PDFKit

enum PDFMeta {
    static let keys: [(PDFDocumentAttribute, String)] = [
        (.titleAttribute, "Title"), (.authorAttribute, "Author"), (.subjectAttribute, "Subject"),
        (.keywordsAttribute, "Keywords"), (.creatorAttribute, "Creator"), (.producerAttribute, "Producer"),
        (.creationDateAttribute, "CreationDate"), (.modificationDateAttribute, "ModDate"),
    ]

    static func read(_ url: URL) -> [MetaField] {
        guard let doc = PDFDocument(url: url) else { return [] }
        var out = [MetaField(key: "info:pages", group: "Document", name: "Pages", value: "\(doc.pageCount)", editable: false)]
        let attrs = doc.documentAttributes ?? [:]
        for (k, name) in keys {
            guard let v = attrs[k] else { continue }
            let s = (v as? [String])?.joined(separator: ", ") ?? (v as? Date).map { ISO8601DateFormatter().string(from: $0) } ?? "\(v)"
            out.append(MetaField(key: "pdf:\(name)", group: "Info", name: name, value: s, editable: !name.hasSuffix("Date")))
        }
        if hasXMP(url) { out.append(MetaField(key: "info:xmp", group: "Document", name: "XMP metadata", value: "present", editable: false)) }
        return out
    }

    static func hasXMP(_ url: URL) -> Bool {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return d.range(of: Data("<x:xmpmeta".utf8)) != nil || d.range(of: Data("/Type /Metadata".utf8)) != nil
            || d.range(of: Data("/Type/Metadata".utf8)) != nil
    }

    static func write(_ url: URL, changes: [String: String?], strip: Bool, ctx: JobContext) throws -> URL {
        let doc = try PDFLayout.open(url)
        let out = ctx.outputURL(for: url, ext: "pdf", suffix: strip ? "-clean" : "-edited")
        if strip {
            // Rebuild from scratch: info dictionary, XMP, annotations, form data and attachments are all left behind.
            try PDFRewrite.redraw(doc, to: out, info: [kCGPDFContextCreator as String: ""])
            return out
        }
        var attrs = doc.documentAttributes ?? [:]
        for (key, value) in changes where key.hasPrefix("pdf:") {
            guard let k = keys.first(where: { "pdf:\($0.1)" == key })?.0 else { continue }
            if let value, !value.isEmpty {
                attrs[k] = k == .keywordsAttribute ? value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } : value
            } else { attrs.removeValue(forKey: k) }
        }
        doc.documentAttributes = attrs
        guard doc.write(to: out) else { throw FileOpsError.failed("Couldn't write PDF") }
        return out
    }
}
