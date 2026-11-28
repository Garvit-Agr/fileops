import Foundation
import CoreGraphics
import UniformTypeIdentifiers

/// An output format a converter can produce, e.g. PNG or MP3.
public struct OutputFormat: Hashable, Sendable, Identifiable {
    public let id: String          // stable key, usually the extension ("png", "pdf-a")
    public let ext: String         // file extension written
    public let label: String       // short label shown in the wheel
    public init(_ id: String, ext: String? = nil, label: String? = nil) {
        self.id = id
        self.ext = ext ?? id
        self.label = label ?? id.uppercased()
    }
}

/// String-keyed options with typed accessors. Filled by the app's option forms or by CLI `key=value` args.
public struct Params: Sendable {
    public var values: [String: String]
    public init(_ values: [String: String] = [:]) { self.values = values }
    public subscript(_ key: String) -> String? {
        get { values[key] }
        set { values[key] = newValue }
    }
    public func double(_ key: String, _ fallback: Double) -> Double { values[key].flatMap(Double.init) ?? fallback }
    public func int(_ key: String, _ fallback: Int) -> Int { values[key].flatMap { Int($0) ?? Double($0).map { Int($0) } } ?? fallback }
    public func bool(_ key: String, _ fallback: Bool) -> Bool {
        guard let v = values[key]?.lowercased() else { return fallback }
        return ["1", "true", "yes", "on"].contains(v)
    }
    public func string(_ key: String, _ fallback: String) -> String { values[key] ?? fallback }
    /// "x,y,w,h" in the source's pixel/point space.
    public func rect(_ key: String) -> CGRect? {
        guard let parts = values[key]?.split(separator: ",").compactMap({ Double($0.trimmingCharacters(in: .whitespaces)) }),
              parts.count == 4 else { return nil }
        return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }
    /// Several rects separated by ";".
    public func rects(_ key: String) -> [CGRect] {
        guard let raw = values[key] else { return [] }
        return raw.split(separator: ";").compactMap { Params(["r": String($0)]).rect("r") }
    }
    /// Times like "1:23.5", "83.5" or "00:01:23.500" → seconds.
    public func time(_ key: String) -> Double? {
        guard let raw = values[key] else { return nil }
        return Params.parseTime(raw)
    }
    public static func parseTime(_ raw: String) -> Double? {
        let parts = raw.split(separator: ":").map { Double($0.replacingOccurrences(of: ",", with: ".")) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }
}

/// Describes one user-settable parameter so the app can draw a form for it.
public enum ParamSpec: Sendable {
    case number(key: String, label: String, min: Double, max: Double, step: Double, defaultValue: Double, unit: String = "")
    case choice(key: String, label: String, options: [(value: String, label: String)], defaultValue: String)
    case toggle(key: String, label: String, defaultValue: Bool)
    case text(key: String, label: String, placeholder: String, defaultValue: String = "")

    public var key: String {
        switch self {
        case .number(let k, _, _, _, _, _, _), .choice(let k, _, _, _), .toggle(let k, _, _), .text(let k, _, _, _): return k
        }
    }
    public var defaultString: String {
        switch self {
        case .number(_, _, _, _, _, let d, _): return d == d.rounded() ? String(Int(d)) : String(d)
        case .choice(_, _, _, let d): return d
        case .toggle(_, _, let d): return d ? "1" : "0"
        case .text(_, _, _, let d): return d
        }
    }
}

/// Which interactive editor (if any) a tool wants before it runs.
public enum EditorKind: String, Sendable {
    case none, imageCrop, imageAnnotate, imageRedact, imageAdjust, mediaTrim, mediaSplit, videoCrop, videoRedact,
         audioBleep, pdfPages, pdfRedact, metadata
}

public protocol Converter: Sendable {
    var id: String { get }
    /// Output formats this converter can produce for a given input file, or [] if it can't read it.
    func outputs(for input: URL) -> [OutputFormat]
    func convert(_ input: URL, to format: OutputFormat, params: Params, ctx: JobContext) async throws -> [URL]
}

public protocol FileTool: Sendable {
    var id: String { get }
    var title: String { get }
    var symbol: String { get }            // SF Symbol name
    var category: ToolCategory { get }
    var multiInput: MultiInput { get }
    var editor: EditorKind { get }
    var params: [ParamSpec] { get }
    func accepts(_ url: URL) -> Bool
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL]
}

public enum ToolCategory: String, Sendable { case image, video, audio, media, pdf, document, metadata, any }

public enum MultiInput: Sendable {
    case each        // run once per file
    case combined    // one run with all files (merge, join, collage)
    case single      // exactly one file
}

public extension FileTool {
    var editor: EditorKind { .none }
    var params: [ParamSpec] { [] }
    var multiInput: MultiInput { .each }
    func defaultParams() -> Params {
        Params(Dictionary(uniqueKeysWithValues: params.map { ($0.key, $0.defaultString) }))
    }
}

public enum FileOpsError: LocalizedError {
    case unsupported(String)
    case failed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupported(let s): return "Not supported: \(s)"
        case .failed(let s): return s
        case .cancelled: return "Cancelled"
        }
    }
}
