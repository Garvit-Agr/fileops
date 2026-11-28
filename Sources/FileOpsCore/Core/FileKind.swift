import Foundation
import UniformTypeIdentifiers

public enum FileKind: String, CaseIterable, Sendable {
    case image, rawImage, svg, video, audio, pdf, document, slides, spreadsheet, subtitle, archive, folder, other
}

public extension UTType {
    /// Type for a file URL, from the extension (fast, works for files we can't stat yet).
    static func of(_ url: URL) -> UTType {
        if url.hasDirectoryPath { return .folder }
        if let t = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType, t != .data { return t }
        return UTType(filenameExtension: url.pathExtension.lowercased()) ?? .data
    }

    static let fo_webp = UTType("org.webmproject.webp") ?? UTType(filenameExtension: "webp")!
    static let fo_avif = UTType("public.avif") ?? UTType(filenameExtension: "avif")!
    static let fo_heic = UTType("public.heic") ?? UTType(filenameExtension: "heic")!
    static let fo_mkv = UTType(filenameExtension: "mkv") ?? .movie
    static let fo_webm = UTType(filenameExtension: "webm") ?? .movie
    static let fo_docx = UTType("org.openxmlformats.wordprocessingml.document") ?? UTType(filenameExtension: "docx")!
    static let fo_pptx = UTType("org.openxmlformats.presentationml.presentation") ?? UTType(filenameExtension: "pptx")!
    static let fo_xlsx = UTType("org.openxmlformats.spreadsheetml.sheet") ?? UTType(filenameExtension: "xlsx")!
    static let fo_markdown = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md")!
    static let fo_epub = UTType("org.idpf.epub-container") ?? UTType(filenameExtension: "epub")!

    func conformsToAny(_ types: [UTType]) -> Bool { types.contains { conforms(to: $0) } }
}

public enum Ext {
    public static let rawImages: Set<String> = ["dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf",
                                                 "rw2", "pef", "srw", "3fr", "erf", "kdc", "mos", "mrw", "x3f", "iiq", "rwl"]
    public static let images: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "heif", "tif", "tiff", "avif", "bmp", "gif",
                                              "jxl", "jp2", "ico", "icns", "tga", "psd", "exr"]
    public static let videos: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "3gp", "ts", "mts", "m2ts", "ogv"]
    public static let audios: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "ogg", "oga", "opus", "aif", "aiff", "aifc", "wma", "caf", "alac", "m4b", "amr"]
    public static let documents: Set<String> = ["docx", "doc", "odt", "rtf", "rtfd", "txt", "text", "md", "markdown", "html", "htm",
                                                 "epub", "pages", "textclipping", "wordml"]
    public static let slides: Set<String> = ["pptx", "ppt", "key"]
    public static let sheets: Set<String> = ["xlsx", "xls", "ods", "csv", "tsv", "numbers"]
    public static let subtitles: Set<String> = ["srt", "vtt"]
    public static let archives: Set<String> = ["zip", "tar", "gz", "tgz", "rar", "7z", "bz2", "xz", "tbz", "txz"]
}

public func fileKind(of url: URL) -> FileKind {
    if url.hasDirectoryPath { return .folder }
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
       !["rtfd", "pages", "key", "numbers"].contains(url.pathExtension.lowercased()) {
        return .folder
    }
    let e = url.pathExtension.lowercased()
    if Ext.rawImages.contains(e) { return .rawImage }
    if e == "svg" { return .svg }
    if e == "pdf" { return .pdf }
    if Ext.images.contains(e) { return .image }
    if Ext.videos.contains(e) { return .video }
    if Ext.audios.contains(e) { return .audio }
    if Ext.documents.contains(e) { return .document }
    if Ext.slides.contains(e) { return .slides }
    if Ext.sheets.contains(e) { return .spreadsheet }
    if Ext.subtitles.contains(e) { return .subtitle }
    if Ext.archives.contains(e) { return .archive }
    let t = UTType.of(url)
    if t.conforms(to: .rawImage) { return .rawImage }
    if t.conforms(to: .image) { return .image }
    if t.conforms(to: .movie) { return .video }
    if t.conforms(to: .audio) { return .audio }
    if t.conforms(to: .plainText) { return .document }
    return .other
}
