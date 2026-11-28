import Foundation
import ImageIO

public struct MetaField: Sendable, Identifiable, Hashable {
    public var id: String { key }
    public let key: String        // e.g. "{Exif}DateTimeOriginal", "media:title", "pdf:Author", "docx:creator"
    public let group: String      // display group: EXIF, GPS, TIFF, IPTC, Document…
    public let name: String
    public var value: String
    public let editable: Bool
}

/// Reads, edits and removes metadata per file kind, with system frameworks only (no ExifTool).
public enum Metadata {
    public static func supports(_ url: URL) -> Bool {
        switch fileKind(of: url) {
        case .image, .rawImage: return url.pathExtension.lowercased() != "svg"
        case .video, .audio, .pdf: return true
        case .document, .slides, .spreadsheet: return OfficeMeta.supports(url)
        default: return false
        }
    }

    public static func read(_ url: URL) async throws -> [MetaField] {
        switch fileKind(of: url) {
        case .image, .rawImage: return ImageMeta.read(url)
        case .video, .audio: return try await MediaMeta.read(url)
        case .pdf: return PDFMeta.read(url)
        default: return try OfficeMeta.read(url)
        }
    }

    /// Writes a copy with `changes` applied (value nil = remove). Returns the new file.
    public static func write(_ url: URL, changes: [String: String?], ctx: JobContext) async throws -> URL {
        switch fileKind(of: url) {
        case .image, .rawImage: return try ImageMeta.write(url, changes: changes, ctx: ctx)
        case .video, .audio: return try await MediaMeta.write(url, changes: changes, strip: false, ctx: ctx)
        case .pdf: return try PDFMeta.write(url, changes: changes, strip: false, ctx: ctx)
        default: return try OfficeMeta.write(url, changes: changes, strip: false, ctx: ctx)
        }
    }

    /// Removes everything removable. Images keep only orientation (applied) and colour profile.
    public static func strip(_ url: URL, ctx: JobContext) async throws -> URL {
        switch fileKind(of: url) {
        case .image, .rawImage: return try await ImageMeta.strip(url, ctx: ctx)
        case .video, .audio: return try await MediaMeta.write(url, changes: [:], strip: true, ctx: ctx)
        case .pdf: return try PDFMeta.write(url, changes: [:], strip: true, ctx: ctx)
        default: return try OfficeMeta.write(url, changes: [:], strip: true, ctx: ctx)
        }
    }

    public static func report(_ fields: [MetaField], for url: URL) -> String {
        var s = "Metadata for \(url.lastPathComponent)\n"
        var group = ""
        for f in fields {
            if f.group != group { group = f.group; s += "\n[\(group)]\n" }
            s += "\(f.name): \(f.value)\n"
        }
        if fields.isEmpty { s += "\n(no metadata found)\n" }
        return s
    }
}

enum ImageMeta {
    static let groups: [(String, String)] = [
        (kCGImagePropertyExifDictionary as String, "EXIF"), (kCGImagePropertyGPSDictionary as String, "GPS"),
        (kCGImagePropertyTIFFDictionary as String, "TIFF"), (kCGImagePropertyIPTCDictionary as String, "IPTC"),
        (kCGImagePropertyExifAuxDictionary as String, "EXIF Aux"), (kCGImagePropertyPNGDictionary as String, "PNG"),
        (kCGImagePropertyMakerAppleDictionary as String, "Apple"), (kCGImagePropertyHEICSDictionary as String, "HEIC"),
    ]

    static func read(_ url: URL) -> [MetaField] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else { return [] }
        var out: [MetaField] = []
        for k in ["PixelWidth", "PixelHeight", "DPIWidth", "ColorModel", "ProfileName", "Orientation"] {
            if let v = props[k] { out.append(MetaField(key: k, group: "Image", name: k, value: "\(v)", editable: false)) }
        }
        for (dict, label) in groups {
            guard let d = props[dict] as? [String: Any] else { continue }
            for (k, v) in d.sorted(by: { $0.key < $1.key }) {
                let editable = !(v is [String: Any]) && dict != (kCGImagePropertyMakerAppleDictionary as String)
                out.append(MetaField(key: "\(dict)\(k)", group: label, name: k, value: describe(v), editable: editable))
            }
        }
        if let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil),
           let tags = CGImageMetadataCopyTags(meta) as? [CGImageMetadataTag] {
            for t in tags {
                guard let prefix = CGImageMetadataTagCopyPrefix(t) as String?, let name = CGImageMetadataTagCopyName(t) as String?,
                      !["exif", "tiff", "exifEX", "aux"].contains(prefix) else { continue }
                let v = CGImageMetadataTagCopyValue(t).map { describe($0) } ?? ""
                out.append(MetaField(key: "xmp:\(prefix):\(name)", group: "XMP", name: "\(prefix):\(name)", value: v, editable: true))
            }
        }
        return out
    }

    static func describe(_ v: Any) -> String {
        if let a = v as? [Any] { return a.map { describe($0) }.joined(separator: ", ") }
        if let d = v as? [String: Any] { return d.map { "\($0.key)=\(describe($0.value))" }.joined(separator: "; ") }
        let cf = v as CFTypeRef
        if CFGetTypeID(cf) == CGImageMetadataTagGetTypeID() {
            return CGImageMetadataTagCopyValue(cf as! CGImageMetadataTag).map { describe($0) } ?? ""
        }
        return "\(v)"
    }

    /// Lossless where ImageIO allows it (JPEG, PNG, TIFF, HEIC): pixels are copied untouched.
    static func write(_ url: URL, changes: [String: String?], ctx: JobContext) throws -> URL {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw FileOpsError.failed("Can't read \(url.lastPathComponent)") }
        let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        for (key, value) in changes {
            if key.hasPrefix("xmp:") {
                let path = String(key.dropFirst(4))
                if let value { CGImageMetadataSetValueWithPath(meta, nil, path as CFString, value as CFString) }
                else { CGImageMetadataRemoveTagWithPath(meta, nil, path as CFString) }
                continue
            }
            guard let (dict, prop) = splitKey(key) else { continue }
            if let value {
                CGImageMetadataSetValueMatchingImageProperty(meta, dict as CFString, prop as CFString, value as CFString)
            } else if let tag = CGImageMetadataCopyTagMatchingImageProperty(meta, dict as CFString, prop as CFString),
                      let prefix = CGImageMetadataTagCopyPrefix(tag), let name = CGImageMetadataTagCopyName(tag) {
                CGImageMetadataRemoveTagWithPath(meta, nil, "\(prefix):\(name)" as CFString)
            }
        }
        let out = ctx.outputURL(for: url, ext: url.pathExtension, suffix: "-edited")
        try Images.copyLossless(from: url, to: out, metadata: meta, options: [kCGImageDestinationMergeMetadata: false])
        return out
    }

    static func splitKey(_ key: String) -> (String, String)? {
        guard key.hasPrefix("{"), let close = key.firstIndex(of: "}") else { return nil }
        return (String(key[...close]), String(key[key.index(after: close)...]))
    }

    static func strip(_ url: URL, ctx: JobContext) async throws -> URL {
        let out = ctx.outputURL(for: url, ext: url.pathExtension.lowercased() == "jpeg" ? "jpg" : url.pathExtension, suffix: "-clean")
        let empty = CGImageMetadataCreateMutable()
        do {
            try Images.copyLossless(from: url, to: out, metadata: empty, options: [
                kCGImageDestinationMergeMetadata: false,
                kCGImageMetadataShouldExcludeGPS: true,
                kCGImageMetadataShouldExcludeXMP: true,
            ])
            if residual(out) { throw FileOpsError.failed("residual") }   // fall back to a full re-encode
            return out
        } catch {
            try? FileManager.default.removeItem(at: out)
            let d = try Images.load(url)     // orientation is applied to the pixels here
            let fmt = sameImageFormat(url)
            let out2 = ctx.outputURL(for: url, ext: fmt.rawValue, suffix: "-clean")
            try await Images.write(d.image, to: out2, format: fmt, quality: 0.95, stripMetadata: true, ctx: ctx)
            return out2
        }
    }

    /// True if identifying metadata (GPS, camera, dates, people, software) survived.
    static func residual(_ url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else { return false }
        if p[kCGImagePropertyGPSDictionary as String] != nil { return true }
        if p[kCGImagePropertyIPTCDictionary as String] != nil { return true }
        if let tiff = p[kCGImagePropertyTIFFDictionary as String] as? [String: Any],
           tiff.keys.contains(where: { ["Make", "Model", "Software", "DateTime", "Artist", "Copyright", "HostComputer"].contains($0) }) { return true }
        if let exif = p[kCGImagePropertyExifDictionary as String] as? [String: Any],
           exif.keys.contains(where: { ["DateTimeOriginal", "DateTimeDigitized", "LensModel", "BodySerialNumber", "CameraOwnerName", "UserComment"].contains($0) }) { return true }
        if p[kCGImagePropertyMakerAppleDictionary as String] != nil { return true }
        return false
    }
}
