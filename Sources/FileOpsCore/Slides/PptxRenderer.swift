import Foundation
import CoreGraphics
import CoreText
import AppKit

/// Renders PowerPoint .pptx slides with CoreGraphics/CoreText.
/// Supported: backgrounds (slide → layout → master), master/layout decoration, placeholders inheriting
/// position from layout/master, preset shapes (rect, round rect, ellipse, triangle, line, arrows, …),
/// pictures, groups, tables, connectors, theme colours/fonts, rotation/flip, text with runs, bullets,
/// alignment and vertical anchoring. Not supported: charts, SmartArt, gradients (first stop used),
/// effects, animations, embedded fonts.
public final class PptxRenderer {
    let zip: ZipReader
    public let size: CGSize               // points
    public let slidePaths: [String]
    var theme: [String: CGColor] = [:]
    var majorFont = "Helvetica Neue", minorFont = "Helvetica Neue"

    public init(url: URL) throws {
        zip = try ZipReader(url: url)
        guard let pres = zip.read("ppt/presentation.xml").flatMap(XNode.parse) else { throw FileOpsError.failed("Not a PowerPoint (.pptx) file") }
        let sz = pres.first("sldSz")
        size = CGSize(width: Double(sz?.attr("cx") ?? "9144000").map { $0 / 12700 } ?? 720,
                      height: Double(sz?.attr("cy") ?? "5143500").map { $0 / 12700 } ?? 405)
        let rels = Self.rels(zip, "ppt/presentation.xml")
        slidePaths = pres.descendants("sldId").compactMap { n in n.attrs.first { $0.key.hasSuffix(":id") }.flatMap { rels[$0.value] } }
            .map { Self.resolve("ppt/presentation.xml", $0) }
        if let themePath = rels.values.first(where: { $0.contains("theme") }).map({ Self.resolve("ppt/presentation.xml", $0) }) {
            loadTheme(themePath)
        }
    }

    // MARK: package helpers

    static func rels(_ zip: ZipReader, _ part: String) -> [String: String] {
        let dir = (part as NSString).deletingLastPathComponent
        let relPath = dir + "/_rels/" + (part as NSString).lastPathComponent + ".rels"
        guard let r = zip.read(relPath).flatMap(XNode.parse) else { return [:] }
        var out: [String: String] = [:]
        for x in r.all("Relationship") where x.attr("TargetMode") != "External" {
            if let id = x.attr("Id"), let t = x.attr("Target") { out[id] = t }
        }
        return out
    }

    static func resolve(_ from: String, _ target: String) -> String {
        if target.hasPrefix("/") { return String(target.dropFirst()) }
        var parts = (from as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)
        for p in target.split(separator: "/") { if p == ".." { _ = parts.popLast() } else if p != "." { parts.append(String(p)) } }
        return parts.joined(separator: "/")
    }

    func loadTheme(_ path: String) {
        guard let t = zip.read(path).flatMap(XNode.parse) else { return }
        if let scheme = t.first("clrScheme") {
            for c in scheme.children where c.name != "#text" {
                if let s = c.first("srgbClr")?.attr("val") { theme[c.name] = hex(s) }
                else if let s = c.first("sysClr")?.attr("lastClr") { theme[c.name] = hex(s) }
            }
        }
        if let f = t.first("majorFont")?.first("latin")?.attr("typeface"), !f.isEmpty { majorFont = f }
        if let f = t.first("minorFont")?.first("latin")?.attr("typeface"), !f.isEmpty { minorFont = f }
    }

    // MARK: rendering

    struct Part { let path: String; let root: XNode; let rels: [String: String] }

    func part(_ path: String) -> Part? {
        guard let root = zip.read(path).flatMap(XNode.parse) else { return nil }
        return Part(path: path, root: root, rels: Self.rels(zip, path))
    }

    /// Draws slide `index` into `ctx` (PDF or bitmap) whose user space is the slide in points, origin bottom-left.
    public func draw(_ index: Int, in ctx: CGContext) {
        guard index < slidePaths.count, let slide = part(slidePaths[index]) else { return }
        let layout = slide.rels.values.first { $0.contains("slideLayout") }.flatMap { part(Self.resolve(slide.path, $0)) }
        let master = layout.flatMap { l in l.rels.values.first { $0.contains("slideMaster") }.flatMap { part(Self.resolve(l.path, $0)) } }
        if let m = master, let themeRel = m.rels.values.first(where: { $0.contains("theme") }) { loadTheme(Self.resolve(m.path, themeRel)) }
        var clrMap: [String: String] = ["bg1": "lt1", "tx1": "dk1", "bg2": "lt2", "tx2": "dk2"]
        if let cm = master?.root.first("clrMap") { for (k, v) in cm.attrs { clrMap[k] = v } }
        self.clrMap = clrMap
        placeholderSources = [layout, master].compactMap { $0 }

        // Background: first one found on slide, layout, master.
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        for p in [slide, layout, master].compactMap({ $0 }) {
            if let bg = p.root.first("bg") {
                if let fill = bg.first("bgPr").flatMap({ fillColor($0) }) { ctx.setFillColor(fill); ctx.fill(CGRect(origin: .zero, size: size)) }
                else if let ref = bg.first("bgRef"), let c = color(ref) { ctx.setFillColor(c); ctx.fill(CGRect(origin: .zero, size: size)) }
                if let blip = bg.first("blip"), let img = image(blip, p) { ctx.draw(img, in: CGRect(origin: .zero, size: size)) }
                break
            }
        }
        // Decoration from master and layout (non-placeholder shapes), unless the slide hides it.
        let showMaster = slide.root.attr("showMasterSp") != "0" && layout?.root.attr("showMasterSp") != "0"
        if showMaster, let m = master { drawTree(m.root.first("spTree"), m, ctx, decorationOnly: true) }
        if let l = layout { drawTree(l.root.first("spTree"), l, ctx, decorationOnly: true) }
        drawTree(slide.root.first("spTree"), slide, ctx, decorationOnly: false)
    }

    var clrMap: [String: String] = [:]
    var placeholderSources: [Part] = []

    func drawTree(_ tree: XNode?, _ p: Part, _ ctx: CGContext, decorationOnly: Bool, group: CGAffineTransform = .identity) {
        guard let tree else { return }
        for node in tree.children {
            switch node.name {
            case "sp", "cxnSp":
                let ph = node.first("nvPr")?.child("ph")
                if decorationOnly && ph != nil { continue }
                drawShape(node, p, ctx, group: group, placeholder: ph)
            case "pic":
                if decorationOnly && node.first("nvPr")?.child("ph") != nil { continue }
                guard let rect = frame(node.first("spPr")?.child("xfrm"), group: group), let blip = node.first("blip"), let img = image(blip, p) else { continue }
                withTransform(ctx, rect, node.first("spPr")?.child("xfrm")) { r in ctx.draw(img, in: r) }
            case "grpSp":
                guard let x = node.first("grpSpPr")?.child("xfrm"), let off = x.child("off"), let ext = x.child("ext"),
                      let chOff = x.child("chOff"), let chExt = x.child("chExt") else { drawTree(node, p, ctx, decorationOnly: decorationOnly, group: group); continue }
                let e = { (n: XNode, k: String) -> CGFloat in CGFloat(Double(n.attr(k) ?? "0") ?? 0) / 12700 }
                let sx = e(chExt, "cx") == 0 ? 1 : e(ext, "cx") / e(chExt, "cx")
                let sy = e(chExt, "cy") == 0 ? 1 : e(ext, "cy") / e(chExt, "cy")
                // child → parent: scale around chOff, then move to off.
                let t = CGAffineTransform(translationX: -e(chOff, "x"), y: -e(chOff, "y"))
                    .concatenating(CGAffineTransform(scaleX: sx, y: sy))
                    .concatenating(CGAffineTransform(translationX: e(off, "x"), y: e(off, "y")))
                drawTree(node, p, ctx, decorationOnly: decorationOnly, group: t.concatenating(group))
            case "graphicFrame":
                if let tbl = node.first("tbl"), let rect = frame(node.child("xfrm"), group: group) { drawTable(tbl, rect, ctx) }
                else if let rect = frame(node.child("xfrm"), group: group), node.first("chart") != nil {
                    // Charts aren't rendered: show an outlined placeholder so layout is visible.
                    let r = flip(rect)
                    ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1)); ctx.setLineWidth(1); ctx.stroke(r)
                    drawText(attributed("Chart", size: 14, color: CGColor(gray: 0.5, alpha: 1)), in: r, anchor: "ctr", ctx: ctx)
                }
            default: continue
            }
        }
    }

    /// Slide-space rect (top-left origin) from an a:xfrm, through the group transform.
    func frame(_ x: XNode?, group: CGAffineTransform) -> CGRect? {
        guard let x, let off = x.child("off"), let ext = x.child("ext") else { return nil }
        let r = CGRect(x: (Double(off.attr("x") ?? "0") ?? 0) / 12700, y: (Double(off.attr("y") ?? "0") ?? 0) / 12700,
                       width: (Double(ext.attr("cx") ?? "0") ?? 0) / 12700, height: (Double(ext.attr("cy") ?? "0") ?? 0) / 12700)
        return r.applying(group)
    }

    func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }

    /// Runs `body` with the context rotated/flipped around the shape centre; passes the PDF-space rect.
    func withTransform(_ ctx: CGContext, _ rect: CGRect, _ xfrm: XNode?, _ body: (CGRect) -> Void) {
        let r = flip(rect)
        let rot = (Double(xfrm?.attr("rot") ?? "0") ?? 0) / 60000
        let fh = xfrm?.attr("flipH") == "1", fv = xfrm?.attr("flipV") == "1"
        ctx.saveGState()
        if rot != 0 || fh || fv {
            ctx.translateBy(x: r.midX, y: r.midY)
            ctx.rotate(by: -rot * .pi / 180)    // PowerPoint rotates clockwise; PDF space is y-up
            ctx.scaleBy(x: fh ? -1 : 1, y: fv ? -1 : 1)
            ctx.translateBy(x: -r.midX, y: -r.midY)
        }
        body(r)
        ctx.restoreGState()
    }

    func placeholderXfrm(_ ph: XNode) -> XNode? {
        let type = ph.attr("type") ?? "body", idx = ph.attr("idx")
        for src in placeholderSources {
            for sp in src.root.descendants("sp") {
                guard let other = sp.first("nvPr")?.child("ph") else { continue }
                let otype = other.attr("type") ?? "body"
                if (idx != nil && other.attr("idx") == idx) || otype == type || (type == "ctrTitle" && otype == "title") || (type == "subTitle" && otype == "body") {
                    if let x = sp.first("spPr")?.child("xfrm") { return x }
                }
            }
        }
        return nil
    }

    func drawShape(_ node: XNode, _ p: Part, _ ctx: CGContext, group: CGAffineTransform, placeholder: XNode?) {
        let spPr = node.child("spPr")
        var xfrm = spPr?.child("xfrm")
        if xfrm == nil, let ph = placeholder { xfrm = placeholderXfrm(ph) }
        guard let rect = frame(xfrm, group: group), rect.width > 0 || rect.height > 0 else { return }
        let geom = spPr?.child("prstGeom")?.attr("prst") ?? (node.name == "cxnSp" ? "line" : "rect")
        let style = node.child("style")
        withTransform(ctx, rect, xfrm) { r in
            let path = shapePath(geom, r, spPr?.child("prstGeom"))
            // Fill
            if let spPr, spPr.child("noFill") == nil, let fill = fillColor(spPr) ?? (style?.child("fillRef").flatMap { color($0) }), !["line", "straightConnector1"].contains(geom) {
                ctx.addPath(path); ctx.setFillColor(fill); ctx.fillPath()
            } else if spPr?.child("noFill") == nil, spPr?.child("solidFill") == nil, let ref = style?.child("fillRef"), ref.attr("idx") != "0",
                      let c = color(ref), !["line", "straightConnector1"].contains(geom) {
                ctx.addPath(path); ctx.setFillColor(c); ctx.fillPath()
            }
            // Outline
            let ln = spPr?.child("ln")
            if ln?.child("noFill") == nil {
                let lc = ln.flatMap { fillColor($0) } ?? (style?.child("lnRef").flatMap { $0.attr("idx") == "0" ? nil : color($0) })
                if let lc {
                    ctx.addPath(path)
                    ctx.setStrokeColor(lc)
                    ctx.setLineWidth(max(0.5, CGFloat(Double(ln?.attr("w") ?? "12700") ?? 12700) / 12700))
                    ctx.strokePath()
                }
            }
            if let tx = node.child("txBody") {
                let isTitle = ["title", "ctrTitle"].contains(placeholder?.attr("type") ?? "")
                drawTextBody(tx, in: r, ctx: ctx, defaultSize: isTitle ? 36 : placeholder != nil ? 20 : 18,
                             defaultFont: isTitle ? majorFont : minorFont, defaultColor: color(named: "tx1") ?? CGColor(gray: 0, alpha: 1),
                             centerDefault: placeholder?.attr("type") == "ctrTitle" || placeholder?.attr("type") == "subTitle")
            }
        }
    }

    func shapePath(_ geom: String, _ r: CGRect, _ prst: XNode?) -> CGPath {
        let p = CGMutablePath()
        switch geom {
        case "ellipse", "flowChartConnector": p.addEllipse(in: r)
        case "roundRect":
            let rad = min(r.width, r.height) * 0.1667
            p.addRoundedRect(in: r, cornerWidth: rad, cornerHeight: rad)
        case "triangle":
            p.move(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.closeSubpath()
        case "rtTriangle":
            p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.closeSubpath()
        case "diamond", "flowChartDecision":
            p.move(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.midY)); p.closeSubpath()
        case "rightArrow", "leftArrow":
            let head = min(r.width * 0.4, r.height)
            var pts = [CGPoint(x: r.minX, y: r.minY + r.height * 0.25), CGPoint(x: r.maxX - head, y: r.minY + r.height * 0.25),
                       CGPoint(x: r.maxX - head, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX - head, y: r.maxY),
                       CGPoint(x: r.maxX - head, y: r.maxY - r.height * 0.25), CGPoint(x: r.minX, y: r.maxY - r.height * 0.25)]
            if geom == "leftArrow" { pts = pts.map { CGPoint(x: r.minX + r.maxX - $0.x, y: $0.y) } }
            p.addLines(between: pts); p.closeSubpath()
        case "line", "straightConnector1", "bentConnector3", "curvedConnector3":
            p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        case "chevron", "homePlate":
            let tip = min(r.width * 0.3, r.height * 0.5)
            p.addLines(between: [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX - tip, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
                                 CGPoint(x: r.maxX - tip, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)] + (geom == "chevron" ? [CGPoint(x: r.minX + tip, y: r.midY)] : []))
            p.closeSubpath()
        default: p.addRect(r)
        }
        return p
    }

    // MARK: colours

    func hex(_ s: String) -> CGColor {
        let v = UInt32(s, radix: 16) ?? 0
        return CGColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    func color(named n: String) -> CGColor? { theme[clrMap[n] ?? n] }

    /// Colour from a node holding srgbClr/schemeClr/sysClr/prstClr (with lumMod/lumOff/alpha).
    func color(_ holder: XNode) -> CGColor? {
        let c: XNode? = holder.child("srgbClr") ?? holder.child("schemeClr") ?? holder.child("sysClr") ?? holder.child("prstClr")
        guard let c else { return nil }
        var base: CGColor?
        switch c.name {
        case "srgbClr": base = hex(c.attr("val") ?? "000000")
        case "sysClr": base = hex(c.attr("lastClr") ?? "000000")
        case "schemeClr": base = color(named: c.attr("val") ?? "tx1")
        case "prstClr":
            let named: [String: String] = ["black": "000000", "white": "FFFFFF", "red": "FF0000", "green": "008000", "blue": "0000FF", "gray": "808080"]
            base = hex(named[c.attr("val") ?? ""] ?? "000000")
        default: break
        }
        guard var col = base, let comps = col.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components, comps.count >= 3 else { return base }
        var (r, g, b, a) = (comps[0], comps[1], comps[2], CGFloat(1))
        let mod = c.child("lumMod").flatMap { Double($0.attr("val") ?? "") }.map { CGFloat($0 / 100000) }
        let off = c.child("lumOff").flatMap { Double($0.attr("val") ?? "") }.map { CGFloat($0 / 100000) }
        if mod != nil || off != nil {
            let ns = NSColor(red: r, green: g, blue: b, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, l: CGFloat = 0
            ns.getHue(&h, saturation: &s, brightness: &l, alpha: nil)
            // Approximate HSL luminance change in HSB space.
            let nb = min(1, max(0, l * (mod ?? 1) + (off ?? 0)))
            let out = NSColor(hue: h, saturation: off != nil && (off ?? 0) > 0 ? s * (1 - (off ?? 0)) : s, brightness: nb, alpha: 1)
            r = out.redComponent; g = out.greenComponent; b = out.blueComponent
        }
        if let al = c.child("alpha").flatMap({ Double($0.attr("val") ?? "") }) { a = CGFloat(al / 100000) }
        col = CGColor(red: r, green: g, blue: b, alpha: a)
        return col
    }

    func fillColor(_ holder: XNode) -> CGColor? {
        if let s = holder.child("solidFill") { return color(s) }
        if let g = holder.child("gradFill"), let stop = g.first("gs") { return color(stop) }   // first stop
        return nil
    }

    func image(_ blip: XNode, _ p: Part) -> CGImage? {
        guard let id = blip.attr("embed"), let target = p.rels[id], let data = zip.read(Self.resolve(p.path, target)),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    // MARK: text

    func attributed(_ s: String, size: CGFloat, color: CGColor, bold: Bool = false, italic: Bool = false, font: String? = nil) -> NSAttributedString {
        var f = NSFont(name: font ?? minorFont, size: size) ?? NSFont.systemFont(ofSize: size)
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        if !traits.isEmpty { f = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(traits), size: size) ?? f }
        return NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: NSColor(cgColor: color) ?? .black])
    }

    func drawTextBody(_ tx: XNode, in r: CGRect, ctx: CGContext, defaultSize: CGFloat, defaultFont: String, defaultColor: CGColor, centerDefault: Bool) {
        let body = tx.child("bodyPr")
        let ins = { (k: String, d: Double) in CGFloat((Double(body?.attr(k) ?? "") ?? d) / 12700) }
        let inner = CGRect(x: r.minX + ins("lIns", 91440), y: r.minY + ins("bIns", 45720),
                           width: r.width - ins("lIns", 91440) - ins("rIns", 91440), height: r.height - ins("tIns", 45720) - ins("bIns", 45720))
        let lstDef = tx.child("lstStyle")?.first("defRPr")
        let scale = CGFloat((Double(body?.first("normAutofit")?.attr("fontScale") ?? "100000") ?? 100000) / 100000)
        let out = NSMutableAttributedString()
        for (pi, para) in tx.all("p").enumerated() {
            let pPr = para.child("pPr")
            let ps = NSMutableParagraphStyle()
            switch pPr?.attr("algn") ?? (centerDefault ? "ctr" : "l") {
            case "ctr": ps.alignment = .center
            case "r": ps.alignment = .right
            case "just": ps.alignment = .justified
            default: ps.alignment = .left
            }
            let lvl = Int(pPr?.attr("lvl") ?? "0") ?? 0
            ps.paragraphSpacing = 4
            let paraText = NSMutableAttributedString()
            for item in para.children {
                switch item.name {
                case "r", "fld":
                    let rPr = item.child("rPr")
                    let sz = (Double(rPr?.attr("sz") ?? lstDef?.attr("sz") ?? "") ?? Double(defaultSize * 100)) / 100 * Double(scale)
                    let col = rPr.flatMap { fillColor($0) } ?? lstDef.flatMap { fillColor($0) } ?? defaultColor
                    var face = rPr?.child("latin")?.attr("typeface") ?? defaultFont
                    if face == "+mj-lt" { face = majorFont } else if face == "+mn-lt" { face = minorFont }
                    let a = NSMutableAttributedString(attributedString: attributed(item.child("t")?.allText ?? "", size: CGFloat(sz), color: col,
                                                                                   bold: rPr?.attr("b") == "1", italic: rPr?.attr("i") == "1", font: face))
                    if let u = rPr?.attr("u"), u != "none" { a.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: a.length)) }
                    paraText.append(a)
                case "br": paraText.append(NSAttributedString(string: "\u{2028}"))
                default: continue
                }
            }
            // Bullets (explicit buChar; body placeholders get a default bullet on sub-levels).
            if let ch = pPr?.child("buChar")?.attr("char"), paraText.length > 0, pPr?.child("buNone") == nil {
                let f = paraText.attribute(.font, at: 0, effectiveRange: nil)
                paraText.insert(NSAttributedString(string: ch + "\t", attributes: [.font: f as Any]), at: 0)
                ps.headIndent = 18 + CGFloat(lvl) * 24; ps.firstLineHeadIndent = CGFloat(lvl) * 24
                ps.tabStops = [NSTextTab(textAlignment: .left, location: ps.headIndent)]
            } else if lvl > 0 { ps.firstLineHeadIndent = CGFloat(lvl) * 24; ps.headIndent = ps.firstLineHeadIndent }
            if paraText.length == 0 {
                paraText.append(attributed(" ", size: defaultSize * scale, color: defaultColor))
            }
            paraText.addAttribute(.paragraphStyle, value: ps, range: NSRange(location: 0, length: paraText.length))
            if pi > 0 { out.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: ps])) }
            out.append(paraText)
        }
        drawText(out, in: inner, anchor: body?.attr("anchor") ?? "t", ctx: ctx)
    }

    func drawText(_ s: NSAttributedString, in r: CGRect, anchor: String, ctx: CGContext) {
        guard s.length > 0, r.width > 1 else { return }
        let fs = CTFramesetterCreateWithAttributedString(s)
        let needed = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil, CGSize(width: r.width, height: 10_000), nil)
        var box = r
        if needed.height < r.height {
            switch anchor {
            case "ctr": box = CGRect(x: r.minX, y: r.minY + (r.height - needed.height) / 2, width: r.width, height: needed.height + 1)
            case "b": box = CGRect(x: r.minX, y: r.minY, width: r.width, height: needed.height + 1)
            default: box = CGRect(x: r.minX, y: r.maxY - needed.height - 1, width: r.width, height: needed.height + 1)
            }
        } else {
            // Overflowing text keeps its top edge (as PowerPoint does) and runs below the box.
            box = CGRect(x: r.minX, y: r.maxY - needed.height - 1, width: r.width, height: needed.height + 1)
        }
        let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: box, transform: nil), nil)
        ctx.saveGState()
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    func drawTable(_ tbl: XNode, _ rect: CGRect, _ ctx: CGContext) {
        let cols = tbl.first("tblGrid")?.all("gridCol").map { CGFloat((Double($0.attr("w") ?? "0") ?? 0) / 12700) } ?? []
        var y = rect.minY
        for (ri, tr) in tbl.all("tr").enumerated() {
            let h = max(CGFloat((Double(tr.attr("h") ?? "0") ?? 0) / 12700), 18)
            var x = rect.minX
            for (ci, tc) in tr.all("tc").enumerated() {
                let span = Int(tc.attr("gridSpan") ?? "1") ?? 1
                let w = cols.dropFirst(ci).prefix(span).reduce(0, +)
                let cell = flip(CGRect(x: x, y: y, width: w > 0 ? w : rect.width / CGFloat(max(1, cols.count)), height: h))
                if let tcPr = tc.child("tcPr"), let fill = fillColor(tcPr) { ctx.setFillColor(fill); ctx.fill(cell) }
                else if ri == 0 { ctx.setFillColor(color(named: "accent1") ?? CGColor(gray: 0.85, alpha: 1)); ctx.fill(cell) }
                ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1)); ctx.setLineWidth(0.75); ctx.stroke(cell)
                if let tx = tc.child("txBody") {
                    drawTextBody(tx, in: cell.insetBy(dx: 0, dy: 0), ctx: ctx, defaultSize: 14, defaultFont: minorFont,
                                 defaultColor: ri == 0 ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0, alpha: 1), centerDefault: false)
                }
                x += w
            }
            y += h
        }
    }

    /// All slide text, for search/notes and as a fallback.
    public func text(_ index: Int) -> String {
        guard index < slidePaths.count, let p = part(slidePaths[index]) else { return "" }
        return p.root.descendants("p").map { $0.descendants("t").map(\.allText).joined() }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
