import Foundation
import CoreGraphics
import ImageIO

struct ImageConverter: Converter {
    let id = "image"
    static let order: [ImageFormat] = [.jpg, .png, .heic, .webp, .avif, .tiff, .bmp, .gif, .pdf]

    func outputs(for input: URL) -> [OutputFormat] {
        guard Images.isReadable(input) else { return [] }
        let e = input.pathExtension.lowercased()
        let same = e == "jpeg" ? "jpg" : e == "tif" ? "tiff" : e == "heif" ? "heic" : e
        return Self.order.filter { $0.canWrite && $0.rawValue != same }.map { OutputFormat($0.rawValue) }
    }

    func convert(_ input: URL, to format: OutputFormat, params: Params, ctx: JobContext) async throws -> [URL] {
        guard let f = ImageFormat(rawValue: format.id) else { throw FileOpsError.unsupported(format.id) }
        ctx.progress(0.1, "Decoding")
        let decoded = try Images.load(input)
        try ctx.checkCancelled()
        let out = ctx.outputURL(for: input, ext: f.rawValue)
        ctx.progress(0.5, "Encoding")
        try await Images.write(decoded.image, to: out, format: f, quality: params.double("quality", 85) / 100,
                               properties: decoded.properties, stripMetadata: params.bool("strip", false), ctx: ctx)
        ctx.progress(1)
        return [out]
    }
}

/// Picks the output format for tools that keep the input's format when they can.
func sameImageFormat(_ url: URL) -> ImageFormat {
    switch url.pathExtension.lowercased() {
    case "jpg", "jpeg": return .jpg
    case "png": return .png
    case "heic", "heif": return .heic
    case "tif", "tiff": return .tiff
    case "bmp": return .bmp
    case "gif": return .png          // edited GIFs lose animation; PNG keeps transparency
    case "webp": return ImageFormat.webp.canWrite ? .webp : .png
    case "avif": return ImageFormat.avif.canWrite ? .avif : .heic
    case "jxl": return ImageFormat.jxl.canWrite ? .jxl : .png
    default: return fileKind(of: url) == .rawImage ? .jpg : .png
    }
}

/// Shared "edit pixels, write beside the original" runner used by most image tools.
func editImage(_ url: URL, suffix: String, params: Params, ctx: JobContext, format: ImageFormat? = nil,
               _ transform: (CGImage) throws -> CGImage) async throws -> [URL] {
    ctx.progress(0.1, "Decoding")
    let d = try Images.load(url)
    ctx.progress(0.4, "Processing")
    let result = try transform(d.image)
    try ctx.checkCancelled()
    let f = format ?? sameImageFormat(url)
    let out = ctx.outputURL(for: url, ext: f.rawValue, suffix: suffix)
    ctx.progress(0.8, "Encoding")
    try await Images.write(result, to: out, format: f, quality: params.double("quality", 90) / 100,
                           properties: d.properties, stripMetadata: params.bool("strip", false), ctx: ctx)
    return [out]
}
