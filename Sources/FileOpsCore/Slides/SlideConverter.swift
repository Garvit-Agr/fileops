import Foundation
import CoreGraphics
import CoreText
import AppKit

/// Legacy PowerPoint 97–2003 (.ppt): text per slide from the "PowerPoint Document" stream.
/// Layout, shapes and pictures are not recovered: slides are rendered as title + bullet text.
enum PPTReader {
    struct Deck { var size: CGSize; var slides: [[String]] }

    static func read(_ url: URL) throws -> Deck {
        let ole = try OLE2(url: url)
        guard let doc = ole.stream("PowerPoint Document") else { throw FileOpsError.failed("Not a PowerPoint 97–2003 file") }
        let d = Data(doc)
        var size = CGSize(width: 720, height: 540)
        var fromSlides: [[String]] = []
        var fromList: [[String]] = []

        func texts(in range: Range<Int>) -> [String] {
            var out: [String] = []
            var p = range.lowerBound
            while p + 8 <= range.upperBound {
                let ver = d.u16(p) & 0xF, type = d.u16(p + 2), len = Int(d.u32(p + 4))
                let body = (p + 8)..<min(range.upperBound, p + 8 + len)
                if ver == 0xF { out += texts(in: body) }
                else if type == 0x0FA0 {
                    let units = stride(from: body.lowerBound, to: body.upperBound - 1, by: 2).map { UInt16(d.u16($0)) }
                    out.append(String(decoding: units, as: UTF16.self))
                } else if type == 0x0FA8 {
                    out.append(String(decoding: d[body].map { UInt16($0) }, as: UTF16.self))
                }
                p = body.upperBound
            }
            return out
        }

        var p = 0
        while p + 8 <= d.count {
            let ver = d.u16(p) & 0xF, type = d.u16(p + 2), len = Int(d.u32(p + 4))
            let body = (p + 8)..<min(d.count, p + 8 + len)
            switch type {
            case 0x03E8:   // Document container: DocumentAtom (slide size) + SlideListWithText
                var q = body.lowerBound
                while q + 8 <= body.upperBound {
                    let t = d.u16(q + 2), l = Int(d.u32(q + 4)), inst = d.u16(q) >> 4
                    let b = (q + 8)..<min(body.upperBound, q + 8 + l)
                    if t == 0x03E9, l >= 8 {
                        // Slide size in master units (576 per inch) → points.
                        size = CGSize(width: Double(Int32(bitPattern: d.u32(b.lowerBound))) / 8, height: Double(Int32(bitPattern: d.u32(b.lowerBound + 4))) / 8)
                    } else if t == 0x0FF0 && inst == 0 {
                        var r = b.lowerBound
                        while r + 8 <= b.upperBound {
                            let tt = d.u16(r + 2), ll = Int(d.u32(r + 4))
                            let bb = (r + 8)..<min(b.upperBound, r + 8 + ll)
                            if tt == 0x03F3 { fromList.append([]) }
                            else if !fromList.isEmpty, tt == 0x0FA0 || tt == 0x0FA8 { fromList[fromList.count - 1] += texts(in: r..<bb.upperBound) }
                            r = bb.upperBound
                        }
                    }
                    q = b.upperBound
                }
            case 0x03EE where ver == 0xF:   // Slide container
                fromSlides.append(texts(in: body))
            default: break
            }
            p = body.upperBound
        }
        let slides = fromSlides.filter { !$0.isEmpty }.count >= fromList.filter { !$0.isEmpty }.count ? fromSlides : fromList
        guard !slides.isEmpty else { throw FileOpsError.failed("No slides found") }
        if size.width < 100 || size.height < 100 { size = CGSize(width: 720, height: 540) }
        return Deck(size: size, slides: slides)
    }

    static func draw(_ slide: [String], size: CGSize, in ctx: CGContext) {
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(origin: .zero, size: size))
        let m = size.width * 0.07
        let lines = slide.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: "\r\u{0B}")) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let title = lines.first else { return }
        func frame(_ s: NSAttributedString, _ r: CGRect) {
            let fs = CTFramesetterCreateWithAttributedString(s)
            CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: r, transform: nil), nil), ctx)
        }
        frame(NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: size.height * 0.07)]),
              CGRect(x: m, y: size.height * 0.72, width: size.width - 2 * m, height: size.height * 0.2))
        let body = lines.dropFirst().map { "•\t" + $0 }.joined(separator: "\n")
        let ps = NSMutableParagraphStyle(); ps.headIndent = 24; ps.tabStops = [NSTextTab(textAlignment: .left, location: 24)]; ps.paragraphSpacing = 6
        frame(NSAttributedString(string: body, attributes: [.font: NSFont.systemFont(ofSize: size.height * 0.04), .paragraphStyle: ps]),
              CGRect(x: m, y: size.height * 0.08, width: size.width - 2 * m, height: size.height * 0.62))
    }
}

struct SlideConverter: Converter {
    let id = "slides"

    func outputs(for input: URL) -> [OutputFormat] {
        guard ["pptx", "ppt"].contains(input.pathExtension.lowercased()) else { return [] }
        return [OutputFormat("pdf"), OutputFormat("png"), OutputFormat("jpg")]
    }

    func convert(_ input: URL, to format: OutputFormat, params: Params, ctx: JobContext) async throws -> [URL] {
        let isPPT = input.pathExtension.lowercased() == "ppt"
        let renderer = isPPT ? nil : try PptxRenderer(url: input)
        let deck = isPPT ? try PPTReader.read(input) : nil
        let size = renderer?.size ?? deck!.size
        let count = renderer?.slidePaths.count ?? deck!.slides.count
        guard count > 0 else { throw FileOpsError.failed("The presentation has no slides") }
        func drawSlide(_ i: Int, _ c: CGContext) {
            if let renderer { renderer.draw(i, in: c) } else { PPTReader.draw(deck!.slides[i], size: size, in: c) }
        }
        if format.ext == "pdf" {
            let out = ctx.outputURL(for: input, ext: "pdf")
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(url: out as CFURL), let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else {
                throw FileOpsError.failed("Can't create PDF")
            }
            for i in 0..<count {
                try ctx.checkCancelled()
                ctx.progress(Double(i) / Double(count), "Slide \(i + 1)")
                pdf.beginPDFPage(nil)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
                drawSlide(i, pdf)
                NSGraphicsContext.restoreGraphicsState()
                pdf.endPDFPage()
            }
            pdf.closePDF()
            return [out]
        }
        // Images: 1920 px wide by default.
        let scale = params.double("width", 1920) / Double(size.width)
        let w = Int(Double(size.width) * scale), h = Int(Double(size.height) * scale)
        let folder = count > 1 ? try ctx.outputFolder(for: input, suffix: " slides") : nil
        var last: URL?
        for i in 0..<count {
            ctx.progress(Double(i) / Double(count), "Slide \(i + 1)")
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            drawSlide(i, c)
            NSGraphicsContext.restoreGraphicsState()
            guard let img = c.makeImage() else { continue }
            let url = folder?.appendingPathComponent(String(format: "%@ %03d.%@", input.deletingPathExtension().lastPathComponent, i + 1, format.ext))
                ?? ctx.outputURL(for: input, ext: format.ext)
            try await Images.write(img, to: url, format: ImageFormat(rawValue: format.ext) ?? .png, quality: 0.9)
            last = url
        }
        guard let result = folder ?? last else { throw FileOpsError.failed("No slides rendered") }
        return [result]
    }
}
