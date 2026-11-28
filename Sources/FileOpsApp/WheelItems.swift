import Foundation
import FileOpsCore

enum WheelItems {
    static func items(_ kind: WheelKind, _ files: [URL]) -> [WheelItem] {
        switch kind {
        case .convert:
            return Registry.shared.outputs(for: files).map {
                WheelItem(id: "c.\($0.id)", label: $0.label, symbol: symbol(forFormat: $0), action: .convert($0))
            }
        case .tools:
            return Registry.shared.tools(for: files).map {
                WheelItem(id: "t.\($0.id)", label: $0.title, symbol: $0.symbol, action: .tool($0))
            }
        case .actions:
            return FileAction.allCases.map {
                WheelItem(id: "a.\($0.rawValue)", label: $0.title, symbol: $0.symbol, action: .action($0))
            }
        }
    }

    static func symbol(forFormat f: OutputFormat) -> String {
        switch f.ext {
        case "jpg", "png", "heic", "tiff", "bmp", "webp", "avif", "jxl": return "photo"
        case "gif": return "photo.stack"
        case "pdf": return f.id == "pdfa" ? "archivebox" : "doc.richtext"
        case "mp4", "mov", "mkv", "webm", "avi", "wmv", "m4v": return "film"
        case "mp3", "m4a", "wav", "flac", "ogg", "opus", "aiff", "wma", "caf": return "waveform"
        case "docx", "odt", "rtf", "pages", "doc": return "doc.text"
        case "txt", "md": return "text.alignleft"
        case "html": return "chevron.left.forwardslash.chevron.right"
        case "epub": return "book"
        case "pptx": return "rectangle.on.rectangle"
        case "xlsx", "ods", "csv", "tsv": return "tablecells"
        case "srt", "vtt": return "captions.bubble"
        case "zip", "tar", "gz", "tgz": return "archivebox"
        case "svg": return "scribble.variable"
        case "": return "folder"
        default: return "doc"
        }
    }
}
