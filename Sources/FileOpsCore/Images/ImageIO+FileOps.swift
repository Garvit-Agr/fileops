import Foundation
import ImageIO
import CoreImage
import AppKit
import UniformTypeIdentifiers

public enum ImageFormat: String, CaseIterable, Sendable {
    case jpg, png, heic, tiff, bmp, gif, avif, webp, jxl, pdf

    public var utType: UTType? {
        switch self {
        case .jpg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .tiff: return .tiff
        case .bmp: return .bmp
        case .gif: return .gif
        case .avif: return UTType("public.avif")
        case .webp: return .webP
        case .jxl: return UTType("public.jpeg-xl")
        case .pdf: return .pdf
        }
    }
    public var lossy: Bool { [.jpg, .heic, .avif, .webp, .jxl].contains(self) }
    public var supportsAlpha: Bool { ![.jpg, .bmp].contains(self) }

    /// Whether this Mac's ImageIO can encode it (AVIF/JXL depend on the macOS version; WebP goes through ffmpeg).
    public var canWrite: Bool {
        if self == .webp { return FFmpeg.isAvailable }
        guard let id = utType?.identifier else { return false }
        return Images.writableTypes.contains(id)
    }
}

public enum Images {
    static let writableTypes: Set<String> = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
    static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Decoded image with orientation applied, plus the source's metadata dictionary.
    public struct Decoded {
        public let image: CGImage
        public let properties: [String: Any]
        public let frameCount: Int
    }

    public static func isReadable(_ url: URL) -> Bool {
        switch fileKind(of: url) {
        case .image, .rawImage, .svg: return true
        default: return false
        }
    }

    /// Loads the first frame, upright, as sRGB-ish CGImage. Handles RAW (CoreImage) and SVG (AppKit).
    public static func load(_ url: URL, maxPixel: CGFloat? = nil) throws -> Decoded {
        let kind = fileKind(of: url)
        if kind == .svg { return try loadSVG(url, maxPixel: maxPixel) }
        if kind == .rawImage, let d = try? loadRAW(url) { return d }

        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw FileOpsError.failed("Can't read image \(url.lastPathComponent)")
        }
        let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]) ?? [:]
        let w = props[kCGImagePropertyPixelWidth as String] as? CGFloat ?? 0
        let h = props[kCGImagePropertyPixelHeight as String] as? CGFloat ?? 0
        // The thumbnail API applies EXIF orientation for us; ask for the full size unless capped.
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel ?? max(w, h, 1),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw FileOpsError.failed("Can't decode \(url.lastPathComponent)")
        }
        var clean = props
        clean[kCGImagePropertyOrientation as String] = 1   // pixels are now upright
        if var tiff = clean[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            clean[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        return Decoded(image: img, properties: clean, frameCount: CGImageSourceGetCount(src))
    }

    static func loadRAW(_ url: URL) throws -> Decoded {
        guard let filter = CIRAWFilter(imageURL: url), let output = filter.outputImage else {
            throw FileOpsError.failed("Unsupported RAW file \(url.lastPathComponent)")
        }
        guard let cg = ciContext.createCGImage(output, from: output.extent, format: .RGBA8,
                                               colorSpace: CGColorSpace(name: CGColorSpace.displayP3)) else {
            throw FileOpsError.failed("Couldn't develop RAW \(url.lastPathComponent)")
        }
        var props: [String: Any] = [:]
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] { props = p }
        props[kCGImagePropertyOrientation as String] = 1
        props.removeValue(forKey: kCGImagePropertyPixelWidth as String)
        props.removeValue(forKey: kCGImagePropertyPixelHeight as String)
        return Decoded(image: cg, properties: props, frameCount: 1)
    }

    static func loadSVG(_ url: URL, maxPixel: CGFloat?) throws -> Decoded {
        guard let ns = NSImage(contentsOf: url), ns.size.width > 0 else { throw FileOpsError.failed("Can't read SVG \(url.lastPathComponent)") }
        // Render at 2× the SVG's own size (min 1024 px on the long side) unless a cap is given.
        let long = max(ns.size.width, ns.size.height)
        let target = maxPixel ?? max(1024, long * 2)
        let scale = target / long
        let w = Int((ns.size.width * scale).rounded()), h = Int((ns.size.height * scale).rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw FileOpsError.failed("SVG too large")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ns.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let img = ctx.makeImage() else { throw FileOpsError.failed("SVG render failed") }
        return Decoded(image: img, properties: [:], frameCount: 1)
    }

    /// Writes `image` as `format`. `quality` is 0…1 for lossy formats. Metadata is kept unless `stripMetadata`.
    public static func write(_ image: CGImage, to url: URL, format: ImageFormat, quality: Double = 0.85,
                             properties: [String: Any] = [:], stripMetadata: Bool = false, ctx: JobContext? = nil) async throws {
        var img = image
        if !format.supportsAlpha { img = flatten(img) }
        if format == .webp {
            guard let ctx else { throw FileOpsError.failed("WebP needs a job context") }
            let tmp = ctx.tempURL(ext: "png")
            try await write(img, to: tmp, format: .png, stripMetadata: true)
            try await FFmpeg.run(["-i", tmp.path, "-c:v", "libwebp", "-quality", String(Int(quality * 100)),
                            "-compression_level", "5", url.path], ctx: ctx)
            return
        }
        if format == .pdf { try writePDF([img], to: url); return }
        guard let type = format.utType, let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw FileOpsError.unsupported("writing \(format.rawValue.uppercased()) on this macOS")
        }
        var props: [String: Any] = stripMetadata ? [:] : sanitized(properties)
        if format.lossy { props[kCGImageDestinationLossyCompressionQuality as String] = quality }
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw FileOpsError.failed("Couldn't write \(url.lastPathComponent)") }
    }

    /// Keeps descriptive metadata but drops size/format keys that would conflict with the new image.
    static func sanitized(_ p: [String: Any]) -> [String: Any] {
        var out = p
        for k in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth, kCGImagePropertyHasAlpha,
                  kCGImagePropertyColorModel, kCGImagePropertyProfileName, kCGImagePropertyPNGDictionary,
                  kCGImagePropertyGIFDictionary, kCGImagePropertyFileSize] {
            out.removeValue(forKey: k as String)
        }
        return out
    }

    public static func flatten(_ img: CGImage, background: CGColor = CGColor(gray: 1, alpha: 1)) -> CGImage {
        guard img.alphaInfo != .none, img.alphaInfo != .noneSkipLast, img.alphaInfo != .noneSkipFirst else { return img }
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        ctx.setFillColor(background); ctx.fill(r)
        ctx.draw(img, in: r)
        return ctx.makeImage() ?? img
    }

    /// One page per image, page size = image size at 72 dpi (or fitted to A4 when `a4`).
    public static func writePDF(_ images: [CGImage], to url: URL, a4: Bool = false, margin: CGFloat = 0) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL), let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw FileOpsError.failed("Can't create PDF")
        }
        for img in images {
            var page = a4 ? CGRect(x: 0, y: 0, width: 595, height: 842)
                          : CGRect(x: 0, y: 0, width: CGFloat(img.width), height: CGFloat(img.height))
            if a4 && img.width > img.height { page = CGRect(x: 0, y: 0, width: 842, height: 595) }
            var mb = page
            let info = [kCGPDFContextMediaBox as String: Data(bytes: &mb, count: MemoryLayout<CGRect>.size) as CFData] as CFDictionary
            pdf.beginPDFPage(info)
            let avail = page.insetBy(dx: margin, dy: margin)
            let s = min(avail.width / CGFloat(img.width), avail.height / CGFloat(img.height))
            let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
            pdf.interpolationQuality = .high
            pdf.draw(img, in: CGRect(x: avail.midX - w / 2, y: avail.midY - h / 2, width: w, height: h))
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }

    public static func resized(_ img: CGImage, width: Int, height: Int) -> CGImage {
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: img.colorSpace?.model == .rgb ? img.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? img
    }

    public static func scaled(_ img: CGImage, by f: Double) -> CGImage {
        resized(img, width: max(1, Int(Double(img.width) * f)), height: max(1, Int(Double(img.height) * f)))
    }

    /// Lossless metadata rewrite (no re-encode) for JPEG/PNG/TIFF/HEIC via ImageIO.
    public static func copyLossless(from src: URL, to dst: URL, metadata: CGImageMetadata?, options extra: [CFString: Any]) throws {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil), let type = CGImageSourceGetType(source),
              let dest = CGImageDestinationCreateWithURL(dst as CFURL, type, 1, nil) else {
            throw FileOpsError.failed("Can't open \(src.lastPathComponent)")
        }
        var opts = extra
        if let metadata { opts[kCGImageDestinationMetadata] = metadata }
        var err: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(dest, source, opts as CFDictionary, &err) else {
            throw FileOpsError.failed("Lossless metadata update failed: \(err?.takeRetainedValue().localizedDescription ?? "?")")
        }
    }
}

