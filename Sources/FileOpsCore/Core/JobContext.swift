import Foundation

/// Passed to every converter/tool run. Decides where outputs go and reports progress.
public final class JobContext: @unchecked Sendable {
    /// When set, outputs go here instead of next to the input (CLI tests use this).
    public let outputDirectory: URL?
    private let progressHandler: (@Sendable (Double, String?) -> Void)?
    private let lock = NSLock()
    private var reserved = Set<String>()
    public private(set) lazy var tempDirectory: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FileOps-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    public init(outputDirectory: URL? = nil, progress: (@Sendable (Double, String?) -> Void)? = nil) {
        self.outputDirectory = outputDirectory
        self.progressHandler = progress
    }

    deinit { cleanup() }

    public func cleanup() {
        lock.lock(); defer { lock.unlock() }
        if FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
    }

    /// Deletes job temp folders left behind by a crash or force quit. Only folders untouched for
    /// `age` seconds go, so a job still running in another FileOps process is never hit.
    @discardableResult
    public static func sweepStaleTempFolders(olderThan age: TimeInterval = 24 * 3600) -> Int {
        let fm = FileManager.default, tmp = fm.temporaryDirectory
        let items = (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var removed = 0
        for url in items where url.lastPathComponent.hasPrefix("FileOps-") {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(modified) > age, (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    public func progress(_ fraction: Double, _ note: String? = nil) {
        progressHandler?(min(max(fraction, 0), 1), note)
    }

    public func checkCancelled() throws {
        if Task.isCancelled { throw FileOpsError.cancelled }
    }

    /// A free output URL like "<dir>/<base><suffix>.<ext>", then "… 2.ext", "… 3.ext".
    public func outputURL(for input: URL, ext: String, suffix: String = "") -> URL {
        let dir = outputDirectory ?? input.deletingLastPathComponent()
        let base = input.deletingPathExtension().lastPathComponent + suffix
        return uniqueURL(dir: dir, base: base, ext: ext)
    }

    /// Output named freely, e.g. "Merged.pdf" in the first input's folder.
    public func outputURL(named base: String, ext: String, near input: URL) -> URL {
        uniqueURL(dir: outputDirectory ?? input.deletingLastPathComponent(), base: base, ext: ext)
    }

    /// A new folder for multi-file outputs (e.g. one PNG per PDF page).
    public func outputFolder(for input: URL, suffix: String) throws -> URL {
        let url = uniqueURL(dir: outputDirectory ?? input.deletingLastPathComponent(),
                            base: input.deletingPathExtension().lastPathComponent + suffix, ext: "")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public func tempURL(ext: String) -> URL {
        tempDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    private func uniqueURL(dir: URL, base: String, ext: String) -> URL {
        lock.lock(); defer { lock.unlock() }
        func make(_ name: String) -> URL {
            ext.isEmpty ? dir.appendingPathComponent(name, isDirectory: true)
                        : dir.appendingPathComponent(name).appendingPathExtension(ext)
        }
        var candidate = make(base)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) || reserved.contains(candidate.path) {
            candidate = make("\(base) \(n)")
            n += 1
        }
        reserved.insert(candidate.path)
        return candidate
    }
}
