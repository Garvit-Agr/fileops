import Foundation
import AppKit

/// Text documents: DOCX, DOC, ODT, RTF, RTFD, WordML, TXT, Markdown, HTML, EPUB, Pages (read), text clippings.
struct DocConverter: Converter {
    let id = "doc"
    static let inputs: Set<String> = ["docx", "doc", "odt", "rtf", "rtfd", "wordml", "txt", "text", "md", "markdown",
                                      "html", "htm", "epub", "pages", "textclipping"]
    static let outputs = ["docx", "pdf", "md", "txt", "html", "epub", "rtf", "odt"]

    func outputs(for input: URL) -> [OutputFormat] {
        let e = input.pathExtension.lowercased()
        guard Self.inputs.contains(e) else { return [] }
        let same = e == "markdown" ? "md" : e == "htm" ? "html" : e == "text" ? "txt" : e
        return Self.outputs.filter { $0 != same }.map { OutputFormat($0) }
    }

    enum Source { case attr(NSAttributedString), doc(Doc) }

    static func load(_ url: URL) async throws -> Source {
        let e = url.pathExtension.lowercased()
        let title = url.deletingPathExtension().lastPathComponent
        switch e {
        case "md", "markdown":
            return .doc(MarkdownReader.parse(try String(contentsOf: url, encoding: .utf8), title: title))
        case "epub": return .doc(try EpubReader.read(url))
        case "pages": return .doc(try PagesReader.read(url))
        case "html", "htm":
            let raw = try Data(contentsOf: url)
            let html = String(data: raw, encoding: .utf8) ?? String(decoding: raw, as: UTF8.self)
            let dir = url.deletingLastPathComponent()
            if let d = HTMLReader.parse(html, title: title, image: { src in
                // Local images next to the page only.
                guard !src.contains("://") else { return nil }
                return try? Data(contentsOf: dir.appendingPathComponent(src.removingPercentEncoding ?? src))
            }), !d.blocks.isEmpty { return .doc(d) }
            return .attr(try await AttrBridge.read(url))
        default:
            return .attr(try await AttrBridge.read(url))
        }
    }

    func convert(_ input: URL, to format: OutputFormat, params: Params, ctx: JobContext) async throws -> [URL] {
        ctx.progress(0.1, "Reading")
        let title = input.deletingPathExtension().lastPathComponent
        let src = try await Self.load(input)
        let out = ctx.outputURL(for: input, ext: format.ext)
        ctx.progress(0.5, "Writing \(format.label)")
        var doc: Doc {
            switch src {
            case .doc(let d): return d
            case .attr(let a): return AttrBridge.doc(a, title: title)
            }
        }
        var attr: NSAttributedString {
            switch src {
            case .doc(let d): return AttrBridge.attributed(d)
            case .attr(let a): return a
            }
        }
        switch format.ext {
        case "docx":
            if case .doc(let d) = src { try DocxWriter.write(d, to: out) }
            else if case .attr(let a) = src, hasAttachments(a) { try DocxWriter.write(doc, to: out) }   // AppKit's DOCX writer drops images
            else { try AttrBridge.write(attr, to: out, ext: "docx", title: title) }
        case "odt", "rtf":
            try AttrBridge.write(attr, to: out, ext: format.ext, title: title)
        case "pdf":
            let a = Unchecked(attr)
            try await MainActor.run { try AttrBridge.writePDF(a.value, to: out) }
        case "html":
            try HTMLWriter.page(doc).write(to: out, atomically: true, encoding: .utf8)
        case "md":
            var n = 0
            var imgDir: URL?
            let md = MarkdownWriter.write(doc) { data, ext in
                if imgDir == nil { imgDir = try? ctx.outputFolder(for: input, suffix: " images") }
                guard let dir = imgDir else { return nil }
                n += 1
                try? data.write(to: dir.appendingPathComponent("image\(n).\(ext)"))
                return "\(dir.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "images")/image\(n).\(ext)"
            }
            try md.write(to: out, atomically: true, encoding: .utf8)
            return [out] + (imgDir.map { [$0] } ?? [])
        case "txt":
            let text: String
            if case .attr(let a) = src { text = a.string.replacingOccurrences(of: "\u{FFFC}", with: "") } else { text = doc.plainText }
            try text.write(to: out, atomically: true, encoding: .utf8)
        case "epub":
            try EpubWriter.write(doc, to: out)
        default:
            throw FileOpsError.unsupported(format.ext)
        }
        return [out]
    }

    func hasAttachments(_ a: NSAttributedString) -> Bool {
        var found = false
        a.enumerateAttribute(.attachment, in: NSRange(location: 0, length: a.length)) { v, _, stop in if v != nil { found = true; stop.pointee = true } }
        return found
    }
}
