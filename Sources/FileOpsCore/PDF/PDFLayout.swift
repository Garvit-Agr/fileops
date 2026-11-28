import Foundation
import PDFKit
import CoreGraphics
import AppKit

/// Reads a PDF page's text lines (with font size/weight) and image placements, for reflowing into
/// Markdown, DOCX, EPUB, spreadsheets and SVG.
public struct TextLine {
    public let text: String
    public let bounds: CGRect        // PDF user space, bottom-left origin
    public let size: CGFloat
    public let bold: Bool
    public let italic: Bool
    public let charBoxes: [CGRect]   // per character (same order as text), for column detection
}

public enum PDFLayout {
    public static func open(_ url: URL) throws -> PDFDocument {
        guard let d = PDFDocument(url: url) else { throw FileOpsError.failed("Can't open PDF \(url.lastPathComponent)") }
        if d.isLocked { throw FileOpsError.failed("\(url.lastPathComponent) is password-protected") }
        return d
    }

    public static func lines(_ page: PDFPage, withChars: Bool = false) -> [TextLine] {
        guard let sel = page.selection(for: page.bounds(for: .mediaBox)) else { return [] }
        let allBoxes: [CGRect] = withChars ? (0..<page.numberOfCharacters).map { page.characterBounds(at: $0) }.filter { $0.width > 0 && $0.height > 0 } : []
        var out: [TextLine] = []
        for line in sel.selectionsByLine() {
            guard let raw = line.string, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let text = raw.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: "")
            let b = line.bounds(for: page)
            var size: CGFloat = b.height * 0.8, bold = false, italic = false
            if let attr = line.attributedString, attr.length > 0 {
                var idx = 0
                let s = attr.string as NSString
                while idx < s.length - 1, CharacterSet.whitespaces.contains(UnicodeScalar(s.character(at: idx)) ?? " ") { idx += 1 }
                if let font = attr.attribute(.font, at: idx, effectiveRange: nil) as? NSFont {
                    size = font.pointSize
                    let traits = font.fontDescriptor.symbolicTraits
                    let name = font.fontName.lowercased()
                    bold = traits.contains(.bold) || name.contains("bold") || name.contains("black") || name.contains("heavy")
                    italic = traits.contains(.italic) || name.contains("italic") || name.contains("oblique")
                }
            }
            var boxes: [CGRect] = []
            if withChars {
                boxes = charBoxes(in: line.bounds(for: page), all: allBoxes)
            }
            out.append(TextLine(text: text, bounds: b, size: size, bold: bold, italic: italic, charBoxes: boxes))
        }
        // Top to bottom, then left to right.
        return out.sorted { abs($0.bounds.midY - $1.bounds.midY) > 2 ? $0.bounds.midY > $1.bounds.midY : $0.bounds.minX < $1.bounds.minX }
    }

    /// Glyph boxes inside a line's band, from all characters on the page (geometry only).
    static func charBoxes(in band: CGRect, all: [CGRect]) -> [CGRect] {
        all.filter { $0.midY >= band.minY && $0.midY <= band.maxY && $0.maxX >= band.minX - 1 && $0.minX <= band.maxX + 1 }
    }

    /// Renders a page (rotation applied) at `dpi`, white background.
    public static func render(_ page: PDFPage, dpi: Double) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let rotated = page.rotation % 180 != 0
        let wPt = rotated ? box.height : box.width, hPt = rotated ? box.width : box.height
        let scale = dpi / 72
        let w = max(1, Int(wPt * scale)), h = max(1, Int(hPt * scale))
        guard w * h < 400_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        page.draw(with: .cropBox, to: ctx)   // applies the page's rotation and crop
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// Image XObject placements on a page (unrotated PDF space).
    public static func imageRects(_ page: PDFPage) -> [CGRect] {
        guard let cg = page.pageRef else { return [] }
        return ContentScanner.scan(cg).images
    }

    /// The page as a Doc: headings by font size, paragraphs by spacing, bullets as lists, images cropped from a render.
    public static func blocks(_ doc: PDFDocument, includeImages: Bool = true, pageBreaks: Bool = false, ctx: JobContext? = nil) -> [Block] {
        // Body size = most common line size across the document (weighted by characters).
        var hist: [Int: Int] = [:]
        var pages: [[TextLine]] = []
        for i in 0..<doc.pageCount {
            let ls = doc.page(at: i).map { lines($0, withChars: true) } ?? []
            pages.append(ls)
            for l in ls { hist[Int((l.size * 2).rounded()), default: 0] += l.text.count }
        }
        let body = CGFloat(hist.max { $0.value < $1.value }?.key ?? 22) / 2
        let headingSizes = Set(hist.keys.map { CGFloat($0) / 2 }.filter { $0 >= body * 1.2 }).sorted(by: >)

        var blocks: [Block] = []
        for (pi, ls) in pages.enumerated() {
            ctx?.progress(Double(pi) / Double(max(1, pages.count)), "Page \(pi + 1)")
            guard let page = doc.page(at: pi) else { continue }
            // Images first are interleaved by vertical position.
            var items: [(y: CGFloat, block: Block)] = []
            if includeImages {
                let rects = imageRects(page).filter { $0.width > 24 && $0.height > 24 }
                if !rects.isEmpty, let render = render(page, dpi: 144) {
                    let box = page.bounds(for: .cropBox)
                    let s = 2.0
                    for r in rects {
                        let crop = CGRect(x: (r.minX - box.minX) * s, y: (box.maxY - r.maxY) * s, width: r.width * s, height: r.height * s).integral
                        if let piece = render.cropping(to: crop), let png = pngData(piece) {
                            items.append((r.maxY, .image(png, ext: "png", width: Double(r.width), height: Double(r.height))))
                        }
                    }
                }
            }
            var para: [TextLine] = []
            func flush() {
                guard let first = para.first else { return }
                let text = joinLines(para.map(\.text))
                let size = first.size
                if size >= body * 1.2, text.count < 200, let rank = headingSizes.firstIndex(where: { abs($0 - size) < 0.6 }) {
                    items.append((first.bounds.maxY, .heading(min(rank + 1, 6), [Run(text)])))
                } else if let m = text.range(of: #"^\s*([•●▪◦‣\-–*]|\d{1,3}[.)])\s+"#, options: .regularExpression) {
                    let ordered = text[m].contains(where: \.isNumber)
                    items.append((first.bounds.maxY, .list(ordered: ordered, items: [[Run(String(text[m.upperBound...]))]])))
                } else {
                    let allBold = para.allSatisfy(\.bold), allItalic = para.allSatisfy(\.italic)
                    items.append((first.bounds.maxY, .paragraph([Run(text, bold: allBold && size >= body * 0.95, italic: allItalic)])))
                }
                para = []
            }
            // Runs of 2+ consecutive lines that split into the same 2+ columns become a table.
            var tableRows: [[Cell]] = []
            var tableTop: CGFloat = 0
            func flushTable() {
                if tableRows.count >= 2 { items.append((tableTop, .table(tableRows.map { $0.map(\.string) }))) }
                else if let one = tableRows.first { items.append((tableTop, .paragraph([Run(one.map(\.string).joined(separator: " "))]))) }
                tableRows = []
            }
            // Lines sharing a baseline (PDFKit splits widely spaced text) form one row.
            var rowsByLine: [[TextLine]] = []
            for l in ls {
                if let last = rowsByLine.last?.last, abs(last.bounds.minY - l.bounds.minY) < 2 { rowsByLine[rowsByLine.count - 1].append(l) }
                else { rowsByLine.append([l]) }
            }
            var prev: TextLine?
            for row in rowsByLine {
                let l = row.count == 1 ? row[0] : TextLine(text: row.map(\.text).joined(separator: " "),
                    bounds: row.map(\.bounds).reduce(row[0].bounds) { $0.union($1) }, size: row[0].size, bold: row[0].bold,
                    italic: row[0].italic, charBoxes: [])
                let cells = PDFTables.cells(row, page: page)
                if cells.count >= 2 && !(l.size >= body * 1.2) {
                    flush()
                    if tableRows.isEmpty { tableTop = l.bounds.maxY }
                    else if tableRows[0].count != cells.count { flushTable(); tableTop = l.bounds.maxY }
                    tableRows.append(cells.map { Cell.infer($0.text) })
                    prev = nil
                    continue
                }
                flushTable()
                if let p = prev {
                    let pitch = p.bounds.minY - l.bounds.minY        // baseline-to-baseline distance
                    let gap = pitch > max(p.size, l.size) * 1.4 ? 1e9 : p.bounds.minY - l.bounds.maxY
                    let sizeChange = abs(p.size - l.size) > 0.8
                    let newBullet = l.text.range(of: #"^\s*([•●▪◦‣\-–*]|\d{1,3}[.)])\s+"#, options: .regularExpression) != nil
                    if gap > max(p.size, l.size) * 0.7 || sizeChange || newBullet || p.bold != l.bold { flush() }
                }
                para.append(l)
                prev = l
            }
            flush()
            flushTable()
            // Merge consecutive list items of the same kind.
            for item in items.sorted(by: { $0.y > $1.y }) {
                if case .list(let o, let its) = item.block, case .list(let po, let pits)? = blocks.last, o == po {
                    blocks[blocks.count - 1] = .list(ordered: o, items: pits + its)
                } else { blocks.append(item.block) }
            }
            if pageBreaks && pi < pages.count - 1 { blocks.append(.pageBreak) }
        }
        return blocks
    }

    /// Joins wrapped lines, removing end-of-line hyphenation.
    static func joinLines(_ ls: [String]) -> String {
        var out = ""
        for l in ls {
            let t = l.trimmingCharacters(in: .whitespaces)
            if out.hasSuffix("-"), let f = t.first, f.isLowercase { out.removeLast(); out += t }
            else { out += (out.isEmpty ? "" : " ") + t }
        }
        return out
    }

    public static func pngData(_ img: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: img)
        return rep.representation(using: .png, properties: [:])
    }
    public static func jpegData(_ img: CGImage, quality: Double) -> Data? {
        NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}
