import Foundation
import PDFKit
import CoreGraphics

struct PDFConverter: Converter {
    let id = "pdf"

    func outputs(for input: URL) -> [OutputFormat] {
        guard fileKind(of: input) == .pdf else { return [] }
        return [OutputFormat("docx"), OutputFormat("pptx"), OutputFormat("xlsx"), OutputFormat("jpg"), OutputFormat("png"),
                OutputFormat("epub"), OutputFormat("txt"), OutputFormat("md"), OutputFormat("html"), OutputFormat("svg"),
                OutputFormat("pdfa", ext: "pdf", label: "PDF/A")]
    }

    func convert(_ input: URL, to format: OutputFormat, params: Params, ctx: JobContext) async throws -> [URL] {
        let doc = try PDFLayout.open(input)
        let title = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? input.deletingPathExtension().lastPathComponent
        switch format.id {
        case "jpg", "png":
            return [try renderPages(doc, input: input, ext: format.id, dpi: params.double("dpi", 300), quality: params.double("quality", 90) / 100, ctx: ctx)]
        case "txt":
            let out = ctx.outputURL(for: input, ext: "txt")
            var text = ""
            for i in 0..<doc.pageCount { text += (doc.page(at: i)?.string ?? "") + (i < doc.pageCount - 1 ? "\n\u{0C}\n" : "\n") }
            try text.write(to: out, atomically: true, encoding: .utf8)
            return [out]
        case "md":
            let out = ctx.outputURL(for: input, ext: "md")
            var d = Doc(title: title, blocks: PDFLayout.blocks(doc, ctx: ctx))
            if case .heading(_, let r)? = d.blocks.first, r.map(\.text).joined() == title {} else { d.blocks.insert(.heading(1, [Run(title)]), at: 0) }
            // Images go in a sibling folder referenced relatively.
            var imgDir: URL?
            var n = 0
            let md = MarkdownWriter.write(d) { data, ext in
                if imgDir == nil { imgDir = try? ctx.outputFolder(for: input, suffix: " images") }
                guard let dir = imgDir else { return nil }
                n += 1
                let name = "image\(n).\(ext)"
                try? data.write(to: dir.appendingPathComponent(name))
                return "\(dir.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dir.lastPathComponent)/\(name)"
            }
            try md.write(to: out, atomically: true, encoding: .utf8)
            return [out] + (imgDir.map { [$0] } ?? [])
        case "html":
            let out = ctx.outputURL(for: input, ext: "html")
            try HTMLWriter.page(Doc(title: title, blocks: PDFLayout.blocks(doc, ctx: ctx))).write(to: out, atomically: true, encoding: .utf8)
            return [out]
        case "docx":
            let out = ctx.outputURL(for: input, ext: "docx")
            var d = Doc(title: title, blocks: PDFLayout.blocks(doc, pageBreaks: true, ctx: ctx))
            d.author = doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? ""
            try DocxWriter.write(d, to: out)
            return [out]
        case "epub":
            let out = ctx.outputURL(for: input, ext: "epub")
            var d = Doc(title: title, blocks: PDFLayout.blocks(doc, ctx: ctx))
            d.author = doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? ""
            try EpubWriter.write(d, to: out)
            return [out]
        case "pptx":
            return [try toPPTX(doc, input: input, title: title, ctx: ctx)]
        case "xlsx":
            let out = ctx.outputURL(for: input, ext: "xlsx")
            var sheets: [Sheet] = []
            for i in 0..<doc.pageCount {
                ctx.progress(Double(i) / Double(doc.pageCount), "Page \(i + 1)")
                guard let page = doc.page(at: i) else { continue }
                let rows = PDFTables.extract(page)
                if !rows.isEmpty { sheets.append(Sheet(name: "Page \(i + 1)", rows: rows)) }
            }
            guard !sheets.isEmpty else { throw FileOpsError.failed("No text found to put in a spreadsheet (scanned PDF?)") }
            try XlsxWriter.write(sheets, to: out, boldHeader: false)
            return [out]
        case "svg":
            return [try toSVG(doc, input: input, ctx: ctx)]
        case "pdfa":
            return [try PDFA.convert(input, doc: doc, ctx: ctx)]
        default:
            throw FileOpsError.unsupported(format.id)
        }
    }

    /// One image per page: a single file for 1-page PDFs, else a folder.
    func renderPages(_ doc: PDFDocument, input: URL, ext: String, dpi: Double, quality: Double, ctx: JobContext) throws -> URL {
        let fmt = ImageFormat(rawValue: ext) ?? .png
        let single = doc.pageCount == 1
        let folder = single ? nil : try ctx.outputFolder(for: input, suffix: " pages")
        var last: URL?
        let base = input.deletingPathExtension().lastPathComponent
        for i in 0..<doc.pageCount {
            try ctx.checkCancelled()
            ctx.progress(Double(i) / Double(doc.pageCount), "Page \(i + 1)")
            guard let page = doc.page(at: i), let img = PDFLayout.render(page, dpi: dpi) else { continue }
            let url = folder.map { $0.appendingPathComponent(String(format: "%@ %03d.%@", base, i + 1, ext)) } ?? ctx.outputURL(for: input, ext: ext)
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, fmt.utType!.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality,
                                                   kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
            CGImageDestinationFinalize(dest)
            last = url
        }
        guard let result = folder ?? last else { throw FileOpsError.failed("No pages rendered") }
        return result
    }

    func toPPTX(_ doc: PDFDocument, input: URL, title: String, ctx: JobContext) throws -> URL {
        guard let first = doc.page(at: 0) else { throw FileOpsError.failed("Empty PDF") }
        let b = first.bounds(for: .cropBox)
        let rot = first.rotation % 180 != 0
        var size = (Double(rot ? b.height : b.width), Double(rot ? b.width : b.height))
        // PowerPoint needs 1"–56" slides; scale tiny/huge pages into range.
        let scale = min(max(1, 720 / max(size.0, size.1)), 4000 / max(size.0, size.1))
        size = (size.0 * scale, size.1 * scale)
        var slides: [PptxWriter.Slide] = []
        for i in 0..<doc.pageCount {
            ctx.progress(Double(i) / Double(doc.pageCount), "Slide \(i + 1)")
            guard let page = doc.page(at: i), let img = PDFLayout.render(page, dpi: 200), let jpg = PDFLayout.jpegData(img, quality: 0.88) else { continue }
            var s = PptxWriter.Slide(image: jpg, imageExt: "jpg")
            s.notes = page.string ?? ""
            slides.append(s)
        }
        let out = ctx.outputURL(for: input, ext: "pptx")
        try PptxWriter.write(slides, size: size, to: out, title: title)
        return out
    }

    func toSVG(_ doc: PDFDocument, input: URL, ctx: JobContext) throws -> URL {
        let folder = doc.pageCount > 1 ? try ctx.outputFolder(for: input, suffix: " svg") : nil
        var last: URL?
        for i in 0..<doc.pageCount {
            ctx.progress(Double(i) / Double(doc.pageCount), "Page \(i + 1)")
            guard let page = doc.page(at: i) else { continue }
            let svg = PDFSVG.page(page)
            let url = folder?.appendingPathComponent(String(format: "%@ %03d.svg", input.deletingPathExtension().lastPathComponent, i + 1))
                ?? ctx.outputURL(for: input, ext: "svg")
            try svg.write(to: url, atomically: true, encoding: .utf8)
            last = url
        }
        guard let r = folder ?? last else { throw FileOpsError.failed("Empty PDF") }
        return r
    }
}

/// PDF page → SVG: vector paths from the content stream, text as real <text>, images cropped from a render.
enum PDFSVG {
    static func page(_ page: PDFPage) -> String {
        let box = page.bounds(for: .cropBox)
        let W = box.width, H = box.height
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="\(n(W))pt" height="\(n(H))pt" viewBox="0 0 \(n(W)) \(n(H))">
        <rect width="100%" height="100%" fill="white"/>

        """
        let scan = page.pageRef.map { ContentScanner.scan($0) }
        // Images (cropped from a 2× render so anything clipped/masked still looks right).
        if let scan, !scan.images.isEmpty, let render = PDFLayout.render(page, dpi: 144) {
            for r in scan.images where r.width > 2 && r.height > 2 {
                let crop = CGRect(x: (r.minX - box.minX) * 2, y: (box.maxY - r.maxY) * 2, width: r.width * 2, height: r.height * 2).integral
                if let piece = render.cropping(to: crop), let png = PDFLayout.pngData(piece) {
                    s += "<image x=\"\(n(r.minX - box.minX))\" y=\"\(n(box.maxY - r.maxY))\" width=\"\(n(r.width))\" height=\"\(n(r.height))\" xlink:href=\"data:image/png;base64,\(png.base64EncodedString())\"/>\n"
                }
            }
        }
        // Paths, flipped into SVG's top-left space.
        if let scan {
            s += "<g transform=\"matrix(1 0 0 -1 \(n(-box.minX)) \(n(box.maxY)))\">\n"
            for p in scan.paths {
                let d = svgPath(p.path)
                guard !d.isEmpty else { continue }
                let fill = p.fill.map(rgb) ?? "none"
                let stroke = p.stroke.map { " stroke=\"\(rgb($0))\" stroke-width=\"\(n(max(0.1, p.lineWidth)))\"" } ?? ""
                s += "<path d=\"\(d)\" fill=\"\(fill)\"\(p.evenOdd ? " fill-rule=\"evenodd\"" : "")\(stroke)/>\n"
            }
            s += "</g>\n"
        }
        // Text: rows on one baseline are split into cells so columns keep their positions.
        var rows: [[TextLine]] = []
        for l in PDFLayout.lines(page, withChars: true) {
            if let last = rows.last?.last, abs(last.bounds.minY - l.bounds.minY) < 2 { rows[rows.count - 1].append(l) } else { rows.append([l]) }
        }
        for row in rows {
            guard let l = row.first else { continue }
            let baseline = box.maxY - (l.bounds.minY + l.bounds.height * 0.22)
            let weight = l.bold ? " font-weight=\"bold\"" : ""
            let style = l.italic ? " font-style=\"italic\"" : ""
            let cells = PDFTables.cells(row, page: page)
            for c in (cells.isEmpty ? row.map { (x: $0.bounds.minX, text: $0.text) } : cells) {
                s += "<text x=\"\(n(c.x - box.minX))\" y=\"\(n(baseline))\" font-family=\"Helvetica, Arial, sans-serif\" font-size=\"\(n(l.size))\"\(weight)\(style)>\(c.text.xml)</text>\n"
            }
        }
        return s + "</svg>\n"
    }

    static func n(_ v: CGFloat) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".00", with: "") }
    static func n(_ v: Double) -> String { n(CGFloat(v)) }
    static func rgb(_ c: (Double, Double, Double)) -> String {
        "rgb(\(Int(min(max(c.0, 0), 1) * 255)),\(Int(min(max(c.1, 0), 1) * 255)),\(Int(min(max(c.2, 0), 1) * 255)))"
    }
    static func svgPath(_ p: CGPath) -> String {
        var d = ""
        p.applyWithBlock { e in
            let pts = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: d += "M\(n(pts[0].x)) \(n(pts[0].y))"
            case .addLineToPoint: d += "L\(n(pts[0].x)) \(n(pts[0].y))"
            case .addQuadCurveToPoint: d += "Q\(n(pts[0].x)) \(n(pts[0].y)) \(n(pts[1].x)) \(n(pts[1].y))"
            case .addCurveToPoint: d += "C\(n(pts[0].x)) \(n(pts[0].y)) \(n(pts[1].x)) \(n(pts[1].y)) \(n(pts[2].x)) \(n(pts[2].y))"
            case .closeSubpath: d += "Z"
            @unknown default: break
            }
        }
        return d
    }
}

/// Finds table-like structure on a page: cells split at wide gaps, columns aligned by x position.
enum PDFTables {
    /// A row (lines on one baseline) split into cells at gaps wider than about one em.
    /// Uses geometry only: glyph boxes sorted by x, then each cell's text is read back with a rect selection.
    static func cells(_ row: [TextLine], page: PDFPage) -> [(x: CGFloat, text: String)] {
        guard let first = row.first else { return [] }
        let size = first.size
        let boxes = row.flatMap(\.charBoxes).filter { $0.width < size * 1.5 }.sorted { $0.minX < $1.minX }
        guard !boxes.isEmpty else { return row.map { ($0.bounds.minX, $0.text) } }
        let threshold = max(size * 0.9, 6)
        var spans: [(CGFloat, CGFloat)] = []
        for b in boxes {
            if let last = spans.last, b.minX - last.1 <= threshold { spans[spans.count - 1].1 = max(last.1, b.maxX) }
            else { spans.append((b.minX, b.maxX)) }
        }
        let band = row.map(\.bounds).reduce(first.bounds) { $0.union($1) }
        return spans.compactMap { span in
            let rect = CGRect(x: span.0 - 0.5, y: band.minY + band.height * 0.2, width: span.1 - span.0 + 1, height: band.height * 0.6)
            let t = (page.selection(for: rect)?.string ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : (span.0, t)
        }
    }

    static func extract(_ page: PDFPage) -> [[Cell]] {
        let lines = PDFLayout.lines(page, withChars: true)
        guard !lines.isEmpty else { return [] }
        // 1. Split each line into cells wherever the gap between characters is wide.
        var grouped: [[TextLine]] = []
        for l in lines {
            if let last = grouped.last?.last, abs(last.bounds.minY - l.bounds.minY) < 2 { grouped[grouped.count - 1].append(l) }
            else { grouped.append([l]) }
        }
        let rows = grouped.map { cells($0, page: page) }
        // 2. Merge lines sharing a baseline (PDFKit may split a row into several "lines").
        // 3. Column anchors: cluster all cell x-starts.
        let xs = rows.flatMap { $0.map(\.x) }.sorted()
        var anchors: [CGFloat] = []
        for x in xs where anchors.last.map({ x - $0 > 12 }) ?? true { anchors.append(x) }
        func col(_ x: CGFloat) -> Int { anchors.enumerated().min { abs($0.element - x) < abs($1.element - x) }?.offset ?? 0 }
        return rows.map { cells in
            var row = [Cell](repeating: .empty, count: anchors.count)
            for c in cells {
                let i = col(c.x)
                row[i] = row[i] == .empty ? Cell.infer(c.text) : .text(row[i].string + " " + c.text)
            }
            while let last = row.last, last == .empty { row.removeLast() }
            return row
        }
    }
}
