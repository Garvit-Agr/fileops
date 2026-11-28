import Foundation
import PDFKit
import CoreGraphics

/// PDF → PDF/A-2b. Quartz re-writes the pages (fonts embedded, no encryption, no annotations or
/// JavaScript), then an incremental update adds what PDF/A needs: XMP metadata with the PDF/A
/// identification, an sRGB output intent, matching document info and a file ID.
/// Not validated by an external checker (see the parity notes).
enum PDFA {
    static func convert(_ input: URL, doc: PDFDocument, ctx: JobContext) throws -> URL {
        let title = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String) ?? input.deletingPathExtension().lastPathComponent
        let author = doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? ""
        let tmp = ctx.tempURL(ext: "pdf")
        try PDFRewrite.redraw(doc, to: tmp, info: [kCGPDFContextTitle as String: title]) { i, _ in ctx.progress(Double(i) / Double(doc.pageCount) * 0.9) }
        var data = try Data(contentsOf: tmp)
        try appendPDFAUpdate(&data, title: title, author: author)
        let out = ctx.outputURL(for: input, ext: "pdf", suffix: "-PDFA")
        try data.write(to: out)
        return out
    }

    static func appendPDFAUpdate(_ data: inout Data, title: String, author: String) throws {
        let text = String(decoding: data, as: UTF8.self).isEmpty ? "" : String(data: data, encoding: .isoLatin1) ?? ""
        // Trailer of the last section.
        guard let trailerR = text.range(of: "trailer", options: .backwards),
              let startR = text.range(of: "startxref", options: .backwards) else {
            throw FileOpsError.failed("PDF/A: unexpected PDF structure (no classic trailer)")
        }
        let trailer = String(text[trailerR.upperBound..<startR.lowerBound])
        let prevXref = text[startR.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first.map(String.init) ?? "0"
        func ref(_ key: String) -> Int? {
            guard let r = trailer.range(of: #"/\#(key)\s+(\d+)\s+0\s+R"#, options: .regularExpression) else { return nil }
            return Int(trailer[r].split(whereSeparator: \.isWhitespace)[1])
        }
        guard let root = ref("Root"), let sizeR = trailer.range(of: #"/Size\s+(\d+)"#, options: .regularExpression),
              let size = Int(trailer[sizeR].split(whereSeparator: \.isWhitespace)[1]) else {
            throw FileOpsError.failed("PDF/A: trailer has no /Root or /Size")
        }
        // The catalog's current dictionary.
        guard let objR = text.range(of: "\(root) 0 obj", options: .backwards),
              let endR = text.range(of: "endobj", range: objR.upperBound..<text.endIndex) else {
            throw FileOpsError.failed("PDF/A: catalog not found")
        }
        var catalog = String(text[objR.upperBound..<endR.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        catalog = catalog.replacingOccurrences(of: #"/Metadata\s+\d+\s+0\s+R"#, with: "", options: .regularExpression)
        catalog = catalog.replacingOccurrences(of: #"/OutputIntents\s*\[[^\]]*\]"#, with: "", options: .regularExpression)
        guard catalog.hasSuffix(">>") else { throw FileOpsError.failed("PDF/A: catalog is not a plain dictionary") }

        let metaNum = size, iccNum = size + 1, intentNum = size + 2, infoNum = size + 3
        catalog.removeLast(2)
        catalog += " /Metadata \(metaNum) 0 R /OutputIntents [\(intentNum) 0 R] /MarkInfo << /Marked false >> >>"

        let now = Date()
        let pdfDate = pdfDateString(now), xmpDate = ISO8601DateFormatter().string(from: now)
        let producer = "FileOps"
        let xmp = """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/" xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:pdf="http://ns.adobe.com/pdf/1.3/">
           <pdfaid:part>2</pdfaid:part>
           <pdfaid:conformance>B</pdfaid:conformance>
           <dc:format>application/pdf</dc:format>
           <dc:title><rdf:Alt><rdf:li xml:lang="x-default">\(title.xml)</rdf:li></rdf:Alt></dc:title>
        \(author.isEmpty ? "" : "   <dc:creator><rdf:Seq><rdf:li>\(author.xml)</rdf:li></rdf:Seq></dc:creator>\n")\
           <xmp:CreateDate>\(xmpDate)</xmp:CreateDate>
           <xmp:ModifyDate>\(xmpDate)</xmp:ModifyDate>
           <xmp:MetadataDate>\(xmpDate)</xmp:MetadataDate>
           <pdf:Producer>\(producer)</pdf:Producer>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        let xmpData = Data(xmp.utf8)
        guard let icc = CGColorSpace(name: CGColorSpace.sRGB)?.copyICCData() as Data? else { throw FileOpsError.failed("PDF/A: no sRGB profile") }

        var objects: [(Int, Data)] = []
        func obj(_ n: Int, _ body: Data) { objects.append((n, body)) }
        var meta = Data("\(metaNum) 0 obj\n<< /Type /Metadata /Subtype /XML /Length \(xmpData.count) >>\nstream\n".utf8)
        meta.append(xmpData); meta.append(Data("\nendstream\nendobj\n".utf8))
        obj(metaNum, meta)
        var iccObj = Data("\(iccNum) 0 obj\n<< /N 3 /Length \(icc.count) >>\nstream\n".utf8)
        iccObj.append(icc); iccObj.append(Data("\nendstream\nendobj\n".utf8))
        obj(iccNum, iccObj)
        obj(intentNum, Data("\(intentNum) 0 obj\n<< /Type /OutputIntent /S /GTS_PDFA1 /OutputConditionIdentifier (sRGB IEC61966-2.1) /Info (sRGB IEC61966-2.1) /DestOutputProfile \(iccNum) 0 R >>\nendobj\n".utf8))
        let authorEntry = author.isEmpty ? "" : " /Author \(pdfString(author))"
        obj(infoNum, Data("\(infoNum) 0 obj\n<< /Title \(pdfString(title))\(authorEntry) /Producer (\(producer)) /CreationDate (\(pdfDate)) /ModDate (\(pdfDate)) >>\nendobj\n".utf8))
        obj(root, Data("\(root) 0 obj\n\(catalog)\nendobj\n".utf8))

        if data.last != 0x0A { data.append(0x0A) }
        var offsets: [Int: Int] = [:]
        for (n, body) in objects { offsets[n] = data.count; data.append(body) }
        let xrefAt = data.count
        var xref = "xref\n0 1\n0000000000 65535 f \n"
        for n in offsets.keys.sorted() { xref += "\(n) 1\n" + String(format: "%010d 00000 n \n", offsets[n]!) }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        xref += "trailer\n<< /Size \(infoNum + 1) /Root \(root) 0 R /Info \(infoNum) 0 R /Prev \(prevXref) /ID [<\(id)> <\(id)>] >>\nstartxref\n\(xrefAt)\n%%EOF\n"
        data.append(Data(xref.utf8))
    }

    static func pdfDateString(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "'D:'yyyyMMddHHmmss'Z'"
        return f.string(from: d)
    }

    /// PDF text string: literal for ASCII, UTF-16BE hex otherwise.
    static func pdfString(_ s: String) -> String {
        if s.allSatisfy({ $0.isASCII }) {
            return "(" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)") + ")"
        }
        return "<FEFF" + s.utf16.map { String(format: "%04X", $0) }.joined() + ">"
    }
}

/// Re-draws PDF pages into a brand-new PDF with Quartz. Drops annotations, forms, JavaScript,
/// attachments, XMP and document info (except what `info` sets).
enum PDFRewrite {
    static func redraw(_ doc: PDFDocument, to url: URL, info: [String: Any] = [:], pages: [Int]? = nil,
                       replace: [Int: (CGImage, [(String, CGRect)])] = [:], progress: (Int, Int) -> Void = { _, _ in }) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        var aux = info
        if aux[kCGPDFContextCreator as String] == nil { aux[kCGPDFContextCreator as String] = "FileOps" }
        guard let consumer = CGDataConsumer(url: url as CFURL), let pdf = CGContext(consumer: consumer, mediaBox: &box, aux as CFDictionary) else {
            throw FileOpsError.failed("Can't create PDF")
        }
        let indexes = pages ?? Array(0..<doc.pageCount)
        for (k, i) in indexes.enumerated() {
            progress(k, indexes.count)
            guard let page = doc.page(at: i) else { continue }
            let crop = page.bounds(for: .cropBox)
            let rotated = page.rotation % 180 != 0
            var media = CGRect(x: 0, y: 0, width: rotated ? crop.height : crop.width, height: rotated ? crop.width : crop.height)
            pdf.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            if let (img, words) = replace[i] {
                pdf.interpolationQuality = .high
                pdf.draw(img, in: media)
                // Invisible OCR text keeps the page searchable/selectable.
                pdf.setTextDrawingMode(.invisible)
                let sx = media.width / CGFloat(img.width), sy = media.height / CGFloat(img.height)
                for (text, r) in words {
                    let rect = CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy)
                    let size = max(1, rect.height * 0.85)
                    let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
                    let attr = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
                    let line = CTLineCreateWithAttributedString(attr)
                    let natural = CTLineGetTypographicBounds(line, nil, nil, nil)
                    pdf.saveGState()
                    pdf.textMatrix = .identity
                    pdf.translateBy(x: rect.minX, y: rect.minY + rect.height * 0.15)
                    if natural > 0 { pdf.scaleBy(x: rect.width / CGFloat(natural), y: 1) }
                    pdf.textPosition = .zero
                    CTLineDraw(line, pdf)
                    pdf.restoreGState()
                }
                pdf.setTextDrawingMode(.fill)
            } else if let cg = page.pageRef {
                // Map the crop box (with rotation) onto the new page.
                let t = cg.getDrawingTransform(.cropBox, rect: media, rotate: 0, preserveAspectRatio: true)
                pdf.saveGState()
                pdf.concatenate(t)
                pdf.clip(to: crop)
                pdf.drawPDFPage(cg)
                pdf.restoreGState()
            }
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }
}
