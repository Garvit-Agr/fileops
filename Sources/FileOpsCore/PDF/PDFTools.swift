import Foundation
import PDFKit
import CoreGraphics

private func isPDF(_ url: URL) -> Bool { fileKind(of: url) == .pdf }

/// "1-3, 5, 8-" → zero-based page indexes (clamped, in the given order).
func parsePageList(_ s: String, count: Int) -> [Int] {
    var out: [Int] = []
    for part in s.split(separator: ",") {
        let p = part.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { continue }
        let ends = p.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if ends.count == 2 {
            let a = Int(ends[0]) ?? 1, b = ends[1].isEmpty ? count : (Int(ends[1]) ?? count)
            if a <= b { out += (a...b).map { $0 - 1 } } else { out += stride(from: a, through: b, by: -1).map { $0 - 1 } }
        } else if let n = Int(p) { out.append(n - 1) }
    }
    return out.filter { $0 >= 0 && $0 < count }
}

struct PDFMergeTool: FileTool {
    let id = "pdf.merge", title = "Merge PDFs", symbol = "doc.on.doc"
    let category = ToolCategory.pdf
    let multiInput = MultiInput.combined
    func accepts(_ url: URL) -> Bool { isPDF(url) || Images.isReadable(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        guard inputs.count >= 2 else { throw FileOpsError.failed("Select two or more files to merge") }
        let out = PDFDocument()
        for (i, url) in inputs.enumerated() {
            ctx.progress(Double(i) / Double(inputs.count), url.lastPathComponent)
            if isPDF(url) {
                let d = try PDFLayout.open(url)
                for p in 0..<d.pageCount { if let page = d.page(at: p)?.copy() as? PDFPage { out.insert(page, at: out.pageCount) } }
            } else if let img = NSImage(contentsOf: url), let page = PDFPage(image: img) {
                out.insert(page, at: out.pageCount)   // images become pages too
            }
        }
        let url = ctx.outputURL(named: inputs[0].deletingPathExtension().lastPathComponent + " merged", ext: "pdf", near: inputs[0])
        guard out.write(to: url) else { throw FileOpsError.failed("Couldn't write merged PDF") }
        return [url]
    }
}

struct PDFSplitTool: FileTool {
    let id = "pdf.split", title = "Split PDF", symbol = "square.split.1x2"
    let category = ToolCategory.pdf
    var params: [ParamSpec] {[
        .choice(key: "mode", label: "Split", options: [("each", "Every page"), ("every", "Every N pages"), ("ranges", "By ranges")], defaultValue: "each"),
        .number(key: "every", label: "Pages per file", min: 1, max: 500, step: 1, defaultValue: 2),
        .text(key: "ranges", label: "Ranges (one file each, ; separated)", placeholder: "1-3; 4-6; 7-"),
    ]}
    func accepts(_ url: URL) -> Bool { isPDF(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let input = inputs[0]
        let doc = try PDFLayout.open(input)
        let n = doc.pageCount
        var groups: [[Int]]
        switch params.string("mode", "each") {
        case "every":
            let k = max(1, params.int("every", 2))
            groups = stride(from: 0, to: n, by: k).map { Array($0..<min($0 + k, n)) }
        case "ranges":
            groups = params.string("ranges", "").split(separator: ";").map { parsePageList(String($0), count: n) }.filter { !$0.isEmpty }
        default:
            groups = (0..<n).map { [$0] }
        }
        guard !groups.isEmpty else { throw FileOpsError.failed("No pages selected") }
        let folder = try ctx.outputFolder(for: input, suffix: " split")
        let base = input.deletingPathExtension().lastPathComponent
        for (gi, g) in groups.enumerated() {
            ctx.progress(Double(gi) / Double(groups.count))
            let part = PDFDocument()
            for p in g { if let page = doc.page(at: p)?.copy() as? PDFPage { part.insert(page, at: part.pageCount) } }
            let label = g.count == 1 ? "p\(g[0] + 1)" : "p\(g.first! + 1)-\(g.last! + 1)"
            part.write(to: folder.appendingPathComponent("\(base) \(label).pdf"))
        }
        return [folder]
    }
}

/// Reorder, delete (by omission) and rotate pages.
struct PDFPagesTool: FileTool {
    let id = "pdf.pages", title = "Organize Pages", symbol = "rectangle.3.group"
    let category = ToolCategory.pdf
    let multiInput = MultiInput.single
    let editor = EditorKind.pdfPages
    var params: [ParamSpec] {[
        .text(key: "order", label: "Pages to keep, in order", placeholder: "3, 1-2, 5", defaultValue: ""),
        .text(key: "rotate", label: "Rotate (page:degrees, …)", placeholder: "2:90, 4:180", defaultValue: ""),
    ]}
    func accepts(_ url: URL) -> Bool { isPDF(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let doc = try PDFLayout.open(inputs[0])
        let orderText = params.string("order", "").trimmingCharacters(in: .whitespaces)
        let order = orderText.isEmpty ? Array(0..<doc.pageCount) : parsePageList(orderText, count: doc.pageCount)
        guard !order.isEmpty else { throw FileOpsError.failed("No pages left") }
        var rot: [Int: Int] = [:]
        for part in params.string("rotate", "").split(separator: ",") {
            let kv = part.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, let p = Int(kv[0]), let d = Int(kv[1]) { rot[p - 1] = d }
        }
        let out = PDFDocument()
        for i in order {
            guard let page = doc.page(at: i)?.copy() as? PDFPage else { continue }
            if let d = rot[i] { page.rotation = ((page.rotation + d) % 360 + 360) % 360 }
            out.insert(page, at: out.pageCount)
        }
        let url = ctx.outputURL(for: inputs[0], ext: "pdf", suffix: "-organized")
        guard out.write(to: url) else { throw FileOpsError.failed("Couldn't write PDF") }
        return [url]
    }
}

struct PDFCompressTool: FileTool {
    let id = "pdf.compress", title = "Compress PDF", symbol = "arrow.down.right.and.arrow.up.left"
    let category = ToolCategory.pdf
    var params: [ParamSpec] {[
        .choice(key: "mode", label: "Goal", options: [("optimize", "Optimise images, keep text"), ("percent", "Reduce by percentage"), ("target", "Target file size")], defaultValue: "optimize"),
        .number(key: "percent", label: "Make it smaller by", min: 10, max: 95, step: 5, defaultValue: 50, unit: "%"),
        .number(key: "target_mb", label: "Target size", min: 0.05, max: 1000, step: 0.05, defaultValue: 2, unit: "MB"),
        .toggle(key: "ocr", label: "Keep text searchable if pages must be flattened (OCR)", defaultValue: true),
    ]}
    func accepts(_ url: URL) -> Bool { isPDF(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let input = inputs[0]
        let doc = try PDFLayout.open(input)
        let original = fileSize(input)
        let out = ctx.outputURL(for: input, ext: "pdf", suffix: "-compressed")
        // Step 1: lossless-ish — PDFKit re-encodes images as JPEG, downsampled for screen.
        ctx.progress(0.1, "Optimising images")
        var opts: [PDFDocumentWriteOption: Any] = [:]
        if #available(macOS 13.4, *) { opts = [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true] }
        guard doc.write(to: out, withOptions: opts) else { throw FileOpsError.failed("Couldn't write PDF") }
        let mode = params.string("mode", "optimize")
        if mode == "optimize" { return [out] }
        let target = mode == "target" ? Int(params.double("target_mb", 2) * 1_000_000) : Int(Double(original) * (1 - params.double("percent", 50) / 100))
        if fileSize(out) <= target { return [out] }
        // Step 2: flatten pages to JPEG at falling resolution until it fits.
        let ocr = params.bool("ocr", true)
        var ocrCache: [Int: [(String, CGRect)]] = [:]
        for (step, setting) in [(150.0, 0.7), (120, 0.6), (96, 0.5), (72, 0.45), (60, 0.35)].enumerated() {
            ctx.progress(0.2 + Double(step) * 0.15, "Flattening at \(Int(setting.0)) dpi")
            var replace: [Int: (CGImage, [(String, CGRect)])] = [:]
            for i in 0..<doc.pageCount {
                try ctx.checkCancelled()
                guard let page = doc.page(at: i), let img = PDFLayout.render(page, dpi: setting.0),
                      let jpg = PDFLayout.jpegData(img, quality: setting.1),
                      let src = CGImageSourceCreateWithData(jpg as CFData, nil),
                      let small = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
                if ocr && ocrCache[i] == nil, let hi = PDFLayout.render(page, dpi: 200) {
                    let scale = CGFloat(setting.0 / 200)
                    ocrCache[i] = Detect.ocrLines(hi).map { ($0.0, $0.1.applying(CGAffineTransform(scaleX: scale, y: scale))) }
                }
                let words = (ocrCache[i] ?? []).map { (t, r) in (t, r.applying(CGAffineTransform(scaleX: CGFloat(small.width) / (CGFloat(img.width)), y: CGFloat(small.height) / CGFloat(img.height)))) }
                replace[i] = (small, words)
            }
            try? FileManager.default.removeItem(at: out)
            try PDFRewrite.redraw(doc, to: out, replace: replace)
            if fileSize(out) <= target { break }
        }
        return [out]
    }
}

struct PDFRedactTool: FileTool {
    let id = "pdf.redact", title = "Redact PDF", symbol = "rectangle.inset.filled"
    let category = ToolCategory.pdf
    let multiInput = MultiInput.single
    let editor = EditorKind.pdfRedact
    var params: [ParamSpec] {[
        .text(key: "terms", label: "Find and redact (comma separated)", placeholder: "Account, 1234 5678"),
        .text(key: "boxes", label: "Areas (page:x,y,w,h; … in points from top-left)", placeholder: "1:72,90,200,20"),
        .toggle(key: "ocr", label: "Keep the rest of redacted pages searchable (on-device OCR)", defaultValue: true),
    ]}
    func accepts(_ url: URL) -> Bool { isPDF(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let input = inputs[0]
        let doc = try PDFLayout.open(input)
        var marks: [Int: [CGRect]] = [:]     // page → rects in PDF space (bottom-left)
        for term in params.string("terms", "").split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !term.isEmpty {
            for sel in doc.findString(term, withOptions: [.caseInsensitive]) {
                for page in sel.pages {
                    let i = doc.index(for: page)
                    // Per-line boxes so multi-line matches don't black out whole paragraphs.
                    for line in sel.selectionsByLine() where line.pages.contains(page) {
                        marks[i, default: []].append(line.bounds(for: page).insetBy(dx: -1.5, dy: -1.5))
                    }
                }
            }
        }
        for part in params.string("boxes", "").split(separator: ";") {
            let kv = part.split(separator: ":", maxSplits: 1)
            guard kv.count == 2, let p = Int(kv[0].trimmingCharacters(in: .whitespaces)), p >= 1, p <= doc.pageCount,
                  let r = Params(["r": String(kv[1])]).rect("r"), let page = doc.page(at: p - 1) else { continue }
            let box = page.bounds(for: .cropBox)
            marks[p - 1, default: []].append(CGRect(x: box.minX + r.minX, y: box.maxY - r.maxY, width: r.width, height: r.height))
        }
        guard !marks.isEmpty else { throw FileOpsError.failed("Nothing to redact: no matches and no areas") }

        // Pages with marks are rasterised with the boxes burnt in, so the text underneath is gone.
        var replace: [Int: (CGImage, [(String, CGRect)])] = [:]
        let dpi = 300.0
        for (k, (i, rects)) in marks.sorted(by: { $0.key < $1.key }).enumerated() {
            ctx.progress(Double(k) / Double(marks.count), "Redacting page \(i + 1)")
            guard let page = doc.page(at: i), let img = PDFLayout.render(page, dpi: dpi) else { continue }
            let box = page.bounds(for: .cropBox)
            let s = CGFloat(dpi / 72)
            let pix = rects.map { r in
                CGRect(x: (r.minX - box.minX) * s, y: (box.maxY - r.maxY) * s, width: r.width * s, height: r.height * s)
            }
            let burnt = ImageRedactTool.redact(img, rects: pix, style: "black")
            let words = params.bool("ocr", true) ? Detect.ocrLines(burnt) : []
            replace[i] = (burnt, words)
        }
        let out = ctx.outputURL(for: input, ext: "pdf", suffix: "-redacted")
        // Fresh file: no annotations, form data, attachments, XMP or document info carried over.
        try PDFRewrite.redraw(doc, to: out, replace: replace)
        return [out]
    }
}
