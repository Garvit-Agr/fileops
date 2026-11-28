import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Vision
import AppKit

private func isImage(_ url: URL) -> Bool { Images.isReadable(url) }

// MARK: Resize

struct ImageResizeTool: FileTool {
    let id = "image.resize", title = "Resize", symbol = "arrow.up.left.and.arrow.down.right"
    let category = ToolCategory.image
    var params: [ParamSpec] {[
        .choice(key: "mode", label: "Resize by", options: [("percent", "Percentage"), ("long", "Longest side"), ("exact", "Exact size")], defaultValue: "percent"),
        .number(key: "percent", label: "Percentage", min: 5, max: 400, step: 5, defaultValue: 50, unit: "%"),
        .number(key: "long", label: "Longest side", min: 16, max: 16000, step: 1, defaultValue: 1920, unit: "px"),
        .number(key: "width", label: "Width (exact)", min: 1, max: 16000, step: 1, defaultValue: 1280, unit: "px"),
        .number(key: "height", label: "Height (exact)", min: 1, max: 16000, step: 1, defaultValue: 720, unit: "px"),
    ]}
    func accepts(_ url: URL) -> Bool { isImage(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        try await editImage(inputs[0], suffix: "-resized", params: params, ctx: ctx) { img in
            let w = Double(img.width), h = Double(img.height)
            switch params.string("mode", "percent") {
            case "long":
                let f = params.double("long", 1920) / max(w, h)
                return Images.scaled(img, by: f)
            case "exact":
                return Images.resized(img, width: params.int("width", Int(w)), height: params.int("height", Int(h)))
            default:
                return Images.scaled(img, by: params.double("percent", 50) / 100)
            }
        }
    }
}

// MARK: Compress

struct ImageCompressTool: FileTool {
    let id = "image.compress", title = "Compress", symbol = "arrow.down.right.and.arrow.up.left"
    let category = ToolCategory.image
    var params: [ParamSpec] {[
        .choice(key: "mode", label: "Goal", options: [("percent", "Reduce by percentage"), ("target", "Target file size"), ("quality", "Fixed quality")], defaultValue: "percent"),
        .number(key: "percent", label: "Make it smaller by", min: 10, max: 95, step: 5, defaultValue: 50, unit: "%"),
        .number(key: "target_kb", label: "Target size", min: 10, max: 50000, step: 10, defaultValue: 500, unit: "KB"),
        .number(key: "quality", label: "Quality (fixed mode)", min: 10, max: 100, step: 1, defaultValue: 70),
        .toggle(key: "strip", label: "Remove metadata", defaultValue: true),
    ]}
    func accepts(_ url: URL) -> Bool { isImage(url) }

    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let url = inputs[0]
        let original = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let d = try Images.load(url)
        var format = sameImageFormat(url)
        if format == .bmp || format == .tiff { format = .jpg }  // uncompressed formats: switch to JPEG
        if fileKind(of: url) == .rawImage { format = .jpg }
        let strip = params.bool("strip", true)
        let out = ctx.outputURL(for: url, ext: format.rawValue, suffix: "-compressed")

        let target: Int
        switch params.string("mode", "percent") {
        case "target": target = params.int("target_kb", 500) * 1024
        case "quality":
            try await encode(d, format, params.double("quality", 70) / 100, 1, strip, out, ctx)
            return [out]
        default: target = Int(Double(original) * (1 - params.double("percent", 50) / 100))
        }

        if format == .png {
            // PNG is lossless; quantise to a 256-colour palette (via ffmpeg) then shrink if still too big.
            var scale = 1.0
            for attempt in 0..<8 {
                ctx.progress(Double(attempt) / 8, "Quantising")
                try await quantisedPNG(d.image, scale: scale, to: out, ctx: ctx)
                if fileSize(out) <= target || !FFmpeg.isAvailable && attempt > 0 { break }
                scale *= max(0.5, min(0.9, sqrt(Double(target) / Double(max(fileSize(out), 1)))))
            }
            return [out]
        }
        // Lossy: binary search quality, then reduce dimensions if even low quality is too big.
        var scale = 1.0
        for round in 0..<6 {
            var lo = 0.05, hi = 0.95, best: Double?
            for step in 0..<7 {
                ctx.progress((Double(round) * 7 + Double(step)) / 42, "Finding quality")
                let q = (lo + hi) / 2
                try await encode(d, format, q, scale, strip, out, ctx)
                if fileSize(out) <= target { best = q; lo = q } else { hi = q }
                try ctx.checkCancelled()
            }
            if let best {
                try await encode(d, format, best, scale, strip, out, ctx)
                return [out]
            }
            scale *= 0.75
        }
        return [out]   // smallest we could make
    }

    private func encode(_ d: Images.Decoded, _ f: ImageFormat, _ q: Double, _ scale: Double, _ strip: Bool, _ out: URL, _ ctx: JobContext) async throws {
        let img = scale < 1 ? Images.scaled(d.image, by: scale) : d.image
        try? FileManager.default.removeItem(at: out)
        try await Images.write(img, to: out, format: f, quality: q, properties: d.properties, stripMetadata: strip, ctx: ctx)
    }

    private func quantisedPNG(_ img: CGImage, scale: Double, to out: URL, ctx: JobContext) async throws {
        let src = scale < 1 ? Images.scaled(img, by: scale) : img
        try? FileManager.default.removeItem(at: out)
        guard FFmpeg.isAvailable else {
            try await Images.write(src, to: out, format: .png, stripMetadata: true); return
        }
        let tmp = ctx.tempURL(ext: "png")
        try await Images.write(src, to: tmp, format: .png, stripMetadata: true)
        try await FFmpeg.run(["-i", tmp.path, "-vf",
                              "split[a][b];[a]palettegen=max_colors=256:reserve_transparent=1:stats_mode=full[p];[b][p]paletteuse=dither=sierra2_4a",
                              "-pix_fmt", "pal8", "-compression_level", "9", out.path], ctx: ctx)
    }
}

func fileSize(_ url: URL) -> Int {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
}

// MARK: Crop / rotate

struct ImageCropTool: FileTool {
    let id = "image.crop", title = "Crop", symbol = "crop"
    let category = ToolCategory.image
    let editor = EditorKind.imageCrop
    var params: [ParamSpec] {[
        .text(key: "rect", label: "Crop rectangle (x,y,w,h px, from top-left)", placeholder: "0,0,800,600"),
        .choice(key: "rotate", label: "Rotate", options: [("0", "None"), ("90", "90° right"), ("180", "180°"), ("270", "90° left")], defaultValue: "0"),
        .toggle(key: "flipH", label: "Flip horizontally", defaultValue: false),
        .toggle(key: "flipV", label: "Flip vertically", defaultValue: false),
    ]}
    func accepts(_ url: URL) -> Bool { isImage(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        try await editImage(inputs[0], suffix: "-cropped", params: params, ctx: ctx) { img in
            var out = img
            if let r = params.rect("rect")?.integral.intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height)),
               !r.isEmpty, let c = img.cropping(to: r) {   // CGImage cropping uses a top-left origin
                out = c
            }
            return transformed(out, rotate: params.int("rotate", 0), flipH: params.bool("flipH", false), flipV: params.bool("flipV", false))
        }
    }
}

func transformed(_ img: CGImage, rotate: Int, flipH: Bool, flipV: Bool) -> CGImage {
    guard rotate % 360 != 0 || flipH || flipV else { return img }
    var ci = CIImage(cgImage: img)
    if flipH { ci = ci.oriented(.upMirrored) }
    if flipV { ci = ci.oriented(.downMirrored) }
    switch (rotate % 360 + 360) % 360 {
    case 90: ci = ci.oriented(.right)
    case 180: ci = ci.oriented(.down)
    case 270: ci = ci.oriented(.left)
    default: break
    }
    ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
    return Images.ciContext.createCGImage(ci, from: ci.extent) ?? img
}

// MARK: Adjust

struct ImageAdjustTool: FileTool {
    let id = "image.adjust", title = "Adjust", symbol = "slider.horizontal.3"
    let category = ToolCategory.image
    let editor = EditorKind.imageAdjust
    var params: [ParamSpec] {[
        .number(key: "exposure", label: "Exposure", min: -2, max: 2, step: 0.05, defaultValue: 0, unit: "EV"),
        .number(key: "contrast", label: "Contrast", min: 0.5, max: 1.5, step: 0.01, defaultValue: 1),
        .number(key: "saturation", label: "Saturation", min: 0, max: 2, step: 0.01, defaultValue: 1),
        .number(key: "warmth", label: "Warmth", min: -1, max: 1, step: 0.05, defaultValue: 0),
        .number(key: "sharpness", label: "Sharpen", min: 0, max: 2, step: 0.05, defaultValue: 0),
        .number(key: "vignette", label: "Vignette", min: 0, max: 2, step: 0.05, defaultValue: 0),
        .toggle(key: "mono", label: "Black & white", defaultValue: false),
    ]}
    func accepts(_ url: URL) -> Bool { isImage(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        try await editImage(inputs[0], suffix: "-adjusted", params: params, ctx: ctx) { img in
            ImageAdjustTool.apply(img, params)
        }
    }

    static func apply(_ img: CGImage, _ p: Params) -> CGImage {
        var ci = CIImage(cgImage: img)
        let extent = ci.extent
        let ev = p.double("exposure", 0)
        if ev != 0 { let f = CIFilter.exposureAdjust(); f.inputImage = ci; f.ev = Float(ev); ci = f.outputImage ?? ci }
        let cc = CIFilter.colorControls()
        cc.inputImage = ci
        cc.contrast = Float(p.double("contrast", 1))
        cc.saturation = Float(p.bool("mono", false) ? 0 : p.double("saturation", 1))
        ci = cc.outputImage ?? ci
        let warmth = p.double("warmth", 0)
        if warmth != 0 {
            let t = CIFilter.temperatureAndTint()
            t.inputImage = ci
            t.neutral = CIVector(x: 6500, y: 0)
            t.targetNeutral = CIVector(x: 6500 + warmth * 2500, y: 0)
            ci = t.outputImage ?? ci
        }
        let sharp = p.double("sharpness", 0)
        if sharp > 0 { let s = CIFilter.sharpenLuminance(); s.inputImage = ci; s.sharpness = Float(sharp); ci = s.outputImage ?? ci }
        let vig = p.double("vignette", 0)
        if vig > 0 { let v = CIFilter.vignette(); v.inputImage = ci; v.intensity = Float(vig); v.radius = 1.5; ci = v.outputImage ?? ci }
        return Images.ciContext.createCGImage(ci.cropped(to: extent), from: extent) ?? img
    }
}

// MARK: Annotate

/// Shapes are passed as JSON: [{"type":"rect|ellipse|arrow|line|text|pen","points":[[x,y],…],
/// "color":"#ff3b30","width":6,"text":"…","size":48,"fill":false}] in image pixels, top-left origin.
struct Annotation: Codable, Sendable {
    var type: String
    var points: [[Double]]
    var color: String = "#FF3B30"
    var width: Double = 6
    var text: String? = nil
    var size: Double? = nil
    var fill: Bool? = nil
}

struct ImageAnnotateTool: FileTool {
    let id = "image.annotate", title = "Annotate", symbol = "pencil.tip.crop.circle"
    let category = ToolCategory.image
    let editor = EditorKind.imageAnnotate
    var params: [ParamSpec] {[ .text(key: "shapes", label: "Shapes (JSON)", placeholder: "[]", defaultValue: "[]") ]}
    func accepts(_ url: URL) -> Bool { isImage(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let shapes = (try? JSONDecoder().decode([Annotation].self, from: Data(params.string("shapes", "[]").utf8))) ?? []
        return try await editImage(inputs[0], suffix: "-annotated", params: params, ctx: ctx) { img in
            ImageAnnotateTool.draw(shapes, on: img)
        }
    }

    static func draw(_ shapes: [Annotation], on img: CGImage) -> CGImage {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Flip so shape coordinates use a top-left origin like the editor.
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        for s in shapes {
            let pts = s.points.compactMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
            guard let first = pts.first else { continue }
            let color = parseColor(s.color)
            ctx.setStrokeColor(color); ctx.setFillColor(color)
            ctx.setLineWidth(CGFloat(s.width)); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            let last = pts.last ?? first
            let box = CGRect(x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x), height: abs(last.y - first.y))
            switch s.type {
            case "rect": s.fill == true ? ctx.fill(box) : ctx.stroke(box)
            case "ellipse": s.fill == true ? ctx.fillEllipse(in: box) : ctx.strokeEllipse(in: box)
            case "line", "arrow":
                ctx.move(to: first); ctx.addLine(to: last); ctx.strokePath()
                if s.type == "arrow" {
                    let angle = atan2(last.y - first.y, last.x - first.x)
                    let len = max(CGFloat(s.width) * 4, 18)
                    ctx.move(to: last)
                    ctx.addLine(to: CGPoint(x: last.x - len * cos(angle - .pi / 7), y: last.y - len * sin(angle - .pi / 7)))
                    ctx.addLine(to: CGPoint(x: last.x - len * cos(angle + .pi / 7), y: last.y - len * sin(angle + .pi / 7)))
                    ctx.closePath(); ctx.fillPath()
                }
            case "pen":
                ctx.move(to: first); pts.dropFirst().forEach { ctx.addLine(to: $0) }; ctx.strokePath()
            case "text":
                guard let text = s.text, !text.isEmpty else { continue }
                let size = CGFloat(s.size ?? 48)
                let attr = NSAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: .bold),
                    .foregroundColor: NSColor(cgColor: color) ?? .red,
                ])
                let line = CTLineCreateWithAttributedString(attr)
                ctx.saveGState()
                ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)   // undo the flip for glyphs
                ctx.textPosition = CGPoint(x: first.x, y: first.y + size)
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            default: continue
            }
        }
        return ctx.makeImage() ?? img
    }
}

func parseColor(_ hex: String) -> CGColor {
    var s = hex.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s.removeFirst() }
    guard let v = UInt64(s, radix: 16) else { return CGColor(red: 1, green: 0, blue: 0, alpha: 1) }
    if s.count == 8 {
        return CGColor(red: CGFloat((v >> 24) & 255) / 255, green: CGFloat((v >> 16) & 255) / 255,
                       blue: CGFloat((v >> 8) & 255) / 255, alpha: CGFloat(v & 255) / 255)
    }
    return CGColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
}

// MARK: Redact

struct ImageRedactTool: FileTool {
    let id = "image.redact", title = "Redact", symbol = "rectangle.inset.filled"
    let category = ToolCategory.image
    let editor = EditorKind.imageRedact
    var params: [ParamSpec] {[
        .text(key: "rects", label: "Areas (x,y,w,h;… px from top-left)", placeholder: "10,10,200,40"),
        .choice(key: "style", label: "Style", options: [("black", "Solid black box"), ("pixelate", "Heavy pixelation")], defaultValue: "black"),
        .toggle(key: "faces", label: "Also cover detected faces", defaultValue: false),
        .toggle(key: "text", label: "Also cover all detected text", defaultValue: false),
    ]}
    func accepts(_ url: URL) -> Bool { isImage(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        // Redacted copies never carry metadata (it can include GPS, names, thumbnails of the original).
        var p = params; p["strip"] = "1"
        return try await editImage(inputs[0], suffix: "-redacted", params: p, ctx: ctx) { img in
            var rects = params.rects("rects")
            if params.bool("faces", false) { rects += Detect.faces(img) }
            if params.bool("text", false) { rects += Detect.text(img) }
            return ImageRedactTool.redact(img, rects: rects, style: params.string("style", "black"))
        }
    }

    /// Burns the boxes into the pixels: the original content is gone, not hidden under a layer.
    static func redact(_ img: CGImage, rects: [CGRect], style: String) -> CGImage {
        let w = img.width, h = img.height
        guard !rects.isEmpty,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        for r in rects {
            let flipped = CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height).integral
            if style == "pixelate", let crop = img.cropping(to: r.integral) {
                // Average blocks of ≥ 1/6 of the box: too coarse to recover text or faces.
                let block = max(12, Int(min(r.width, r.height) / 6))
                let small = Images.resized(crop, width: max(1, crop.width / block), height: max(1, crop.height / block))
                ctx.interpolationQuality = .none
                ctx.draw(small, in: flipped)
            } else {
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fill(flipped)
            }
        }
        return ctx.makeImage() ?? img
    }
}

/// On-device Vision detectors (no models downloaded; part of macOS).
public enum Detect {
    /// Rects in pixel space, top-left origin.
    public static func faces(_ img: CGImage) -> [CGRect] {
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: img).perform([req])
        return (req.results ?? []).map { toPixels($0.boundingBox, img, pad: 0.15) }
    }
    public static func text(_ img: CGImage) -> [CGRect] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        try? VNImageRequestHandler(cgImage: img).perform([req])
        return (req.results ?? []).map { toPixels($0.boundingBox, img, pad: 0.05) }
    }
    public static func barcodes(_ img: CGImage) -> [String] {
        let req = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: img).perform([req])
        return (req.results ?? []).compactMap { $0.payloadStringValue }
    }
    /// OCR lines with boxes (pixel space, bottom-left origin like PDF), used to keep redacted PDFs searchable.
    public static func ocrLines(_ img: CGImage) -> [(String, CGRect)] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: img).perform([req])
        return (req.results ?? []).compactMap { obs in
            guard let s = obs.topCandidates(1).first?.string else { return nil }
            let b = obs.boundingBox
            return (s, CGRect(x: b.minX * CGFloat(img.width), y: b.minY * CGFloat(img.height),
                              width: b.width * CGFloat(img.width), height: b.height * CGFloat(img.height)))
        }
    }
    static func toPixels(_ b: CGRect, _ img: CGImage, pad: CGFloat) -> CGRect {
        let W = CGFloat(img.width), H = CGFloat(img.height)
        let r = CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H)
        return r.insetBy(dx: -r.width * pad, dy: -r.height * pad)
    }
}

// MARK: QR / barcode reader

struct ImageQRTool: FileTool {
    let id = "image.qr", title = "Read QR", symbol = "qrcode.viewfinder"
    let category = ToolCategory.image
    func accepts(_ url: URL) -> Bool { isImage(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let img = try Images.load(inputs[0]).image
        let codes = Detect.barcodes(img)
        guard !codes.isEmpty else { throw FileOpsError.failed("No QR code or barcode found") }
        let out = ctx.outputURL(for: inputs[0], ext: "txt", suffix: "-codes")
        try codes.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
        return [out]
    }
}

// MARK: Images → PDF, collage

struct ImagesToPDFTool: FileTool {
    let id = "image.topdf", title = "Make PDF", symbol = "doc.richtext"
    let category = ToolCategory.image
    let multiInput = MultiInput.combined
    var params: [ParamSpec] {[
        .choice(key: "page", label: "Page size", options: [("image", "Same as each image"), ("a4", "A4")], defaultValue: "image"),
        .number(key: "margin", label: "Margin (A4)", min: 0, max: 100, step: 2, defaultValue: 24, unit: "pt"),
    ]}
    func accepts(_ url: URL) -> Bool { isImage(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        var imgs: [CGImage] = []
        for (i, u) in inputs.enumerated() {
            ctx.progress(Double(i) / Double(inputs.count), u.lastPathComponent)
            imgs.append(Images.flatten(try Images.load(u).image))
        }
        let out = inputs.count == 1 ? ctx.outputURL(for: inputs[0], ext: "pdf")
                                    : ctx.outputURL(named: "Images", ext: "pdf", near: inputs[0])
        let a4 = params.string("page", "image") == "a4"
        try Images.writePDF(imgs, to: out, a4: a4, margin: a4 ? CGFloat(params.double("margin", 24)) : 0)
        return [out]
    }
}

struct ImageCollageTool: FileTool {
    let id = "image.collage", title = "Collage", symbol = "square.grid.2x2"
    let category = ToolCategory.image
    let multiInput = MultiInput.combined
    var params: [ParamSpec] {[
        .number(key: "columns", label: "Columns (0 = auto)", min: 0, max: 12, step: 1, defaultValue: 0),
        .number(key: "cell", label: "Cell size", min: 100, max: 2000, step: 10, defaultValue: 600, unit: "px"),
        .number(key: "gap", label: "Spacing", min: 0, max: 100, step: 1, defaultValue: 12, unit: "px"),
        .choice(key: "fit", label: "Fit", options: [("fill", "Fill cells (crop)"), ("fit", "Fit whole image")], defaultValue: "fill"),
        .text(key: "background", label: "Background", placeholder: "#FFFFFF", defaultValue: "#FFFFFF"),
        .choice(key: "format", label: "Format", options: [("jpg", "JPEG"), ("png", "PNG")], defaultValue: "jpg"),
    ]}
    func accepts(_ url: URL) -> Bool { isImage(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let n = inputs.count
        var cols = params.int("columns", 0)
        if cols <= 0 { cols = Int(ceil(sqrt(Double(n)))) }
        let rows = Int(ceil(Double(n) / Double(cols)))
        let cell = params.int("cell", 600), gap = params.int("gap", 12)
        let W = cols * cell + (cols + 1) * gap, H = rows * cell + (rows + 1) * gap
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw FileOpsError.failed("Collage too large")
        }
        c.setFillColor(parseColor(params.string("background", "#FFFFFF")))
        c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.interpolationQuality = .high
        let fill = params.string("fit", "fill") == "fill"
        for (i, u) in inputs.enumerated() {
            ctx.progress(Double(i) / Double(n), u.lastPathComponent)
            let img = try Images.load(u, maxPixel: CGFloat(cell * 2)).image
            let col = i % cols, row = i / cols
            let box = CGRect(x: gap + col * (cell + gap), y: H - (row + 1) * (cell + gap), width: cell, height: cell)
            let s = fill ? max(box.width / CGFloat(img.width), box.height / CGFloat(img.height))
                         : min(box.width / CGFloat(img.width), box.height / CGFloat(img.height))
            let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
            c.saveGState()
            c.clip(to: box)
            c.draw(img, in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
            c.restoreGState()
        }
        guard let result = c.makeImage() else { throw FileOpsError.failed("Collage failed") }
        let f = ImageFormat(rawValue: params.string("format", "jpg")) ?? .jpg
        let out = ctx.outputURL(named: "Collage", ext: f.rawValue, near: inputs[0])
        try await Images.write(result, to: out, format: f, quality: 0.9)
        return [out]
    }
}

/// Public entry for the app's live adjust preview.
public enum ImageAdjust {
    public static func apply(_ img: CGImage, _ p: Params) -> CGImage { ImageAdjustTool.apply(img, p) }
}
