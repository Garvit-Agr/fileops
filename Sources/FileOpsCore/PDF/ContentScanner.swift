import Foundation
import CoreGraphics

/// Walks a page's content stream with Quartz's CGPDFScanner and records vector paths (with fill/stroke
/// style) and image placements, in page space. Used for PDF → SVG and image extraction.
final class ContentScanner {
    struct Style { var fill = (0.0, 0.0, 0.0); var stroke = (0.0, 0.0, 0.0); var lineWidth = 1.0; var ctm = CGAffineTransform.identity }
    struct PaintedPath { let path: CGPath; let fill: (Double, Double, Double)?; let stroke: (Double, Double, Double)?; let lineWidth: Double; let evenOdd: Bool }

    var stack: [Style] = [Style()]
    var path = CGMutablePath()
    var current: CGPoint = .zero
    var paths: [PaintedPath] = []
    var images: [CGRect] = []
    var resourceStack: [CGPDFDictionaryRef] = []
    var depth = 0
    var streams: [CGPDFContentStreamRef] = []

    var style: Style { get { stack[stack.count - 1] } set { stack[stack.count - 1] = newValue } }

    static func scan(_ page: CGPDFPage) -> ContentScanner {
        let s = ContentScanner()
        if let res = page.dictionary.flatMap({ dict -> CGPDFDictionaryRef? in
            var r: CGPDFDictionaryRef?
            return CGPDFDictionaryGetDictionary(dict, "Resources", &r) ? r : nil
        }) { s.resourceStack.append(res) }
        let stream = CGPDFContentStreamCreateWithPage(page)
        s.run(stream)
        return s
    }

    func run(_ stream: CGPDFContentStreamRef) {
        let table = ContentScanner.table
        let info = Unmanaged.passUnretained(self).toOpaque()
        streams.append(stream)
        let scanner = CGPDFScannerCreate(stream, table, info)
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        streams.removeLast()
    }

    fileprivate func pop(_ s: CGPDFScannerRef, _ n: Int) -> [Double]? {
        var out = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var v: CGPDFReal = 0
            guard CGPDFScannerPopNumber(s, &v) else { return nil }
            out[i] = Double(v)
        }
        return out
    }

    fileprivate func paint(fill: Bool, stroke: Bool, close: Bool = false, evenOdd: Bool = false) {
        if close { path.closeSubpath() }
        if !path.isEmpty && (fill || stroke) {
            var t = style.ctm
            if let p = path.copy(using: &t) {
                let scale = sqrt(abs(style.ctm.a * style.ctm.d - style.ctm.b * style.ctm.c))
                paths.append(PaintedPath(path: p, fill: fill ? style.fill : nil, stroke: stroke ? style.stroke : nil,
                                         lineWidth: style.lineWidth * Double(scale), evenOdd: evenOdd))
            }
        }
        path = CGMutablePath()
    }

    fileprivate func doXObject(_ name: String) {
        guard let res = resourceStack.last else { return }
        var xobjs: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(res, "XObject", &xobjs), let xobjs else { return }
        var stream: CGPDFStreamRef?
        guard CGPDFDictionaryGetStream(xobjs, name, &stream), let stream, let dict = CGPDFStreamGetDictionary(stream) else { return }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype else { return }
        switch String(cString: subtype) {
        case "Image":
            images.append(CGRect(x: 0, y: 0, width: 1, height: 1).applying(style.ctm).standardized)
        case "Form" where depth < 8:
            var matrix = CGAffineTransform.identity
            var arr: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dict, "Matrix", &arr), let arr, CGPDFArrayGetCount(arr) == 6 {
                var m = [CGPDFReal](repeating: 0, count: 6)
                for i in 0..<6 { CGPDFArrayGetNumber(arr, i, &m[i]) }
                matrix = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
            }
            var formRes: CGPDFDictionaryRef?
            let hasRes = CGPDFDictionaryGetDictionary(dict, "Resources", &formRes)
            stack.append(style)
            style.ctm = matrix.concatenating(style.ctm)
            if hasRes, let formRes { resourceStack.append(formRes) }
            depth += 1
            let parent = CGPDFContentStreamCreateWithStream(stream, formRes ?? resourceStack.last!, streams.last!)
            run(parent)
            depth -= 1
            if hasRes { resourceStack.removeLast() }
            stack.removeLast()
        default: break
        }
    }

    static func cmyk(_ c: Double, _ m: Double, _ y: Double, _ k: Double) -> (Double, Double, Double) {
        ((1 - c) * (1 - k), (1 - m) * (1 - k), (1 - y) * (1 - k))
    }

    static func me(_ p: UnsafeMutableRawPointer?) -> ContentScanner { Unmanaged<ContentScanner>.fromOpaque(p!).takeUnretainedValue() }

    static let table: CGPDFOperatorTableRef = {
        let t = CGPDFOperatorTableCreate()!
        CGPDFOperatorTableSetCallback(t, "q") { _, p in let m = ContentScanner.me(p); m.stack.append(m.style) }
        CGPDFOperatorTableSetCallback(t, "Q") { _, p in let m = ContentScanner.me(p); if m.stack.count > 1 { m.stack.removeLast() } }
        CGPDFOperatorTableSetCallback(t, "cm") { s, p in
            let m = ContentScanner.me(p)
            guard let v = m.pop(s, 6) else { return }
            m.style.ctm = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(m.style.ctm)
        }
        CGPDFOperatorTableSetCallback(t, "w") { s, p in let m = ContentScanner.me(p); if let v = m.pop(s, 1) { m.style.lineWidth = v[0] } }
        // Colours (device spaces; sc/scn guessed from operand count).
        CGPDFOperatorTableSetCallback(t, "g") { s, p in let m = ContentScanner.me(p); if let v = m.pop(s, 1) { m.style.fill = (v[0], v[0], v[0]) } }
        CGPDFOperatorTableSetCallback(t, "G") { s, p in let m = ContentScanner.me(p); if let v = m.pop(s, 1) { m.style.stroke = (v[0], v[0], v[0]) } }
        CGPDFOperatorTableSetCallback(t, "rg") { s, p in let m = ContentScanner.me(p); if let v = m.pop(s, 3) { m.style.fill = (v[0], v[1], v[2]) } }
        CGPDFOperatorTableSetCallback(t, "RG") { s, p in let m = ContentScanner.me(p); if let v = m.pop(s, 3) { m.style.stroke = (v[0], v[1], v[2]) } }
        CGPDFOperatorTableSetCallback(t, "k") { s, p in let m = ContentScanner.me(p); if let v = m.pop(s, 4) { m.style.fill = ContentScanner.cmyk(v[0], v[1], v[2], v[3]) } }
        CGPDFOperatorTableSetCallback(t, "K") { s, p in let m = ContentScanner.me(p); if let v = m.pop(s, 4) { m.style.stroke = ContentScanner.cmyk(v[0], v[1], v[2], v[3]) } }
        let sc: CGPDFOperatorCallback = { s, p in
            let m = ContentScanner.me(p)
            var vals: [Double] = []
            var v: CGPDFReal = 0
            while vals.count < 4, CGPDFScannerPopNumber(s, &v) { vals.insert(Double(v), at: 0) }
            switch vals.count {
            case 1: m.style.fill = (vals[0], vals[0], vals[0])
            case 3: m.style.fill = (vals[0], vals[1], vals[2])
            case 4: m.style.fill = ContentScanner.cmyk(vals[0], vals[1], vals[2], vals[3])
            default: break
            }
        }
        let SC: CGPDFOperatorCallback = { s, p in
            let m = ContentScanner.me(p)
            var vals: [Double] = []
            var v: CGPDFReal = 0
            while vals.count < 4, CGPDFScannerPopNumber(s, &v) { vals.insert(Double(v), at: 0) }
            switch vals.count {
            case 1: m.style.stroke = (vals[0], vals[0], vals[0])
            case 3: m.style.stroke = (vals[0], vals[1], vals[2])
            case 4: m.style.stroke = ContentScanner.cmyk(vals[0], vals[1], vals[2], vals[3])
            default: break
            }
        }
        CGPDFOperatorTableSetCallback(t, "sc", sc); CGPDFOperatorTableSetCallback(t, "scn", sc)
        CGPDFOperatorTableSetCallback(t, "SC", SC); CGPDFOperatorTableSetCallback(t, "SCN", SC)
        // Path construction.
        CGPDFOperatorTableSetCallback(t, "m") { s, p in let m = ContentScanner.me(p); if let v = m.pop(s, 2) { m.current = CGPoint(x: v[0], y: v[1]); m.path.move(to: m.current) } }
        CGPDFOperatorTableSetCallback(t, "l") { s, p in
            let m = ContentScanner.me(p); guard let v = m.pop(s, 2) else { return }
            m.current = CGPoint(x: v[0], y: v[1]); if m.path.isEmpty { m.path.move(to: m.current) } else { m.path.addLine(to: m.current) }
        }
        CGPDFOperatorTableSetCallback(t, "c") { s, p in
            let m = ContentScanner.me(p); guard let v = m.pop(s, 6), !m.path.isEmpty else { return }
            m.current = CGPoint(x: v[4], y: v[5])
            m.path.addCurve(to: m.current, control1: CGPoint(x: v[0], y: v[1]), control2: CGPoint(x: v[2], y: v[3]))
        }
        CGPDFOperatorTableSetCallback(t, "v") { s, p in
            let m = ContentScanner.me(p); guard let v = m.pop(s, 4), !m.path.isEmpty else { return }
            let c1 = m.current
            m.current = CGPoint(x: v[2], y: v[3])
            m.path.addCurve(to: m.current, control1: c1, control2: CGPoint(x: v[0], y: v[1]))
        }
        CGPDFOperatorTableSetCallback(t, "y") { s, p in
            let m = ContentScanner.me(p); guard let v = m.pop(s, 4), !m.path.isEmpty else { return }
            m.current = CGPoint(x: v[2], y: v[3])
            m.path.addCurve(to: m.current, control1: CGPoint(x: v[0], y: v[1]), control2: m.current)
        }
        CGPDFOperatorTableSetCallback(t, "h") { _, p in let m = ContentScanner.me(p); if !m.path.isEmpty { m.path.closeSubpath() } }
        CGPDFOperatorTableSetCallback(t, "re") { s, p in let m = ContentScanner.me(p); if let v = m.pop(s, 4) { m.path.addRect(CGRect(x: v[0], y: v[1], width: v[2], height: v[3])) } }
        // Painting.
        CGPDFOperatorTableSetCallback(t, "S") { _, p in ContentScanner.me(p).paint(fill: false, stroke: true) }
        CGPDFOperatorTableSetCallback(t, "s") { _, p in ContentScanner.me(p).paint(fill: false, stroke: true, close: true) }
        CGPDFOperatorTableSetCallback(t, "f") { _, p in ContentScanner.me(p).paint(fill: true, stroke: false) }
        CGPDFOperatorTableSetCallback(t, "F") { _, p in ContentScanner.me(p).paint(fill: true, stroke: false) }
        CGPDFOperatorTableSetCallback(t, "f*") { _, p in ContentScanner.me(p).paint(fill: true, stroke: false, evenOdd: true) }
        CGPDFOperatorTableSetCallback(t, "B") { _, p in ContentScanner.me(p).paint(fill: true, stroke: true) }
        CGPDFOperatorTableSetCallback(t, "B*") { _, p in ContentScanner.me(p).paint(fill: true, stroke: true, evenOdd: true) }
        CGPDFOperatorTableSetCallback(t, "b") { _, p in ContentScanner.me(p).paint(fill: true, stroke: true, close: true) }
        CGPDFOperatorTableSetCallback(t, "b*") { _, p in ContentScanner.me(p).paint(fill: true, stroke: true, close: true, evenOdd: true) }
        CGPDFOperatorTableSetCallback(t, "n") { _, p in ContentScanner.me(p).paint(fill: false, stroke: false) }
        CGPDFOperatorTableSetCallback(t, "Do") { s, p in
            var name: UnsafePointer<CChar>?
            if CGPDFScannerPopName(s, &name), let name { ContentScanner.me(p).doXObject(String(cString: name)) }
        }
        return t
    }()
}
