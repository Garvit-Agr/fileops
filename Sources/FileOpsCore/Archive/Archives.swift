import Foundation
import CArchive

/// Archive extraction and creation through the system libarchive (part of macOS).
enum Archive {
    struct Item { let path: String; let isDir: Bool }

    /// Extracts into `dest`. Paths are sanitised (no absolute paths, no ".."), links are skipped.
    static func extract(_ url: URL, to dest: URL, ctx: JobContext) throws -> Int {
        guard let a = archive_read_new() else { throw FileOpsError.failed("libarchive unavailable") }
        defer { archive_read_free(a) }
        archive_read_support_filter_all(a)
        archive_read_support_format_all(a)
        guard archive_read_open_filename(a, url.path, 1 << 16) == ARCHIVE_OK else {
            throw FileOpsError.failed("Can't open archive: \(String(cString: archive_error_string(a)))")
        }
        let total = max(1, fileSize(url))
        var count = 0, done = 0
        var entry: OpaquePointer?
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let r = archive_read_next_header(a, &entry)
            if r == ARCHIVE_EOF { break }
            guard r >= ARCHIVE_WARN, let entry else { throw FileOpsError.failed("Archive error: \(String(cString: archive_error_string(a)))") }
            try ctx.checkCancelled()
            if archive_entry_is_encrypted(entry) != 0 { throw FileOpsError.failed("This archive is password-protected") }
            let rawName = (archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry)).map { String(cString: $0) } ?? ""
            guard let rel = safePath(rawName) else { archive_read_data_skip(a); continue }
            let target = dest.appendingPathComponent(rel)
            let type = archive_entry_filetype(entry) & 0o170000
            if type == AE_IFDIR {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            guard type == AE_IFREG || type == 0 else { archive_read_data_skip(a); continue }   // skip links/devices
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: target.path, contents: nil)
            guard let h = try? FileHandle(forWritingTo: target) else { throw FileOpsError.failed("Can't write \(rel)") }
            while true {
                let n = archive_read_data(a, &buf, buf.count)
                if n == 0 { break }
                if n < 0 { try? h.close(); throw FileOpsError.failed("Archive error: \(String(cString: archive_error_string(a)))") }
                h.write(Data(buf[0..<n]))
                done += n
                ctx.progress(min(0.99, Double(done) / Double(total) / 3))   // compressed size is a rough guide
            }
            try? h.close()
            count += 1
        }
        return count
    }

    static func safePath(_ s: String) -> String? {
        let parts = s.replacingOccurrences(of: "\\", with: "/").split(separator: "/").filter { $0 != "." && !$0.isEmpty }
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(where: { $0.hasPrefix("__MACOSX") }) else { return nil }
        if parts.last == ".DS_Store" { return nil }
        return parts.joined(separator: "/")
    }

    enum Kind: String { case zip, tar, tgz, gz }

    /// Writes `inputs` (files and folders, recursively) into a new archive.
    static func create(_ inputs: [URL], kind: Kind, to out: URL, ctx: JobContext) throws {
        guard let a = archive_write_new() else { throw FileOpsError.failed("libarchive unavailable") }
        defer { archive_write_free(a) }
        switch kind {
        case .zip: archive_write_set_format_zip(a); archive_write_add_filter_none(a)
        case .tar: archive_write_set_format_pax_restricted(a); archive_write_add_filter_none(a)
        case .tgz: archive_write_set_format_pax_restricted(a); archive_write_add_filter_gzip(a)
        case .gz: archive_write_set_format_raw(a); archive_write_add_filter_gzip(a)
        }
        guard archive_write_open_filename(a, out.path) == ARCHIVE_OK else {
            throw FileOpsError.failed("Can't create archive: \(String(cString: archive_error_string(a)))")
        }
        // Collect (file URL, path inside archive).
        var items: [(URL, String, Bool)] = []
        for input in inputs {
            let base = input.lastPathComponent
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: input.path, isDirectory: &isDir)
            if isDir.boolValue, kind != .gz {
                items.append((input, base, true))
                // The enumerator reports real paths (e.g. /private/tmp for /tmp), so compare real paths;
                // otherwise a folder reached through a symlink ends up nested inside itself.
                let root = input.resolvingSymlinksInPath().standardizedFileURL.path
                let en = FileManager.default.enumerator(at: input, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
                while let u = en?.nextObject() as? URL {
                    let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if vals?.isSymbolicLink == true || u.lastPathComponent == ".DS_Store" { continue }
                    let path = u.resolvingSymlinksInPath().standardizedFileURL.path
                    guard path.hasPrefix(root + "/") else { continue }
                    let rel = base + "/" + path.dropFirst(root.count + 1)
                    items.append((u, rel, vals?.isDirectory == true))
                }
            } else { items.append((input, base, false)) }
        }
        let total = max(1, items.filter { !$0.2 }.reduce(0) { $0 + fileSize($1.0) })
        var done = 0
        for (url, path, isDir) in items {
            try ctx.checkCancelled()
            guard let e = archive_entry_new() else { continue }
            defer { archive_entry_free(e) }
            archive_entry_set_pathname(e, path + (isDir ? "/" : ""))
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            archive_entry_set_mtime(e, time_t(mtime.timeIntervalSince1970), 0)
            if isDir {
                archive_entry_set_filetype(e, UInt32(AE_IFDIR)); archive_entry_set_perm(e, 0o755)
                archive_write_header(a, e)
                continue
            }
            let size = fileSize(url)
            archive_entry_set_filetype(e, UInt32(AE_IFREG)); archive_entry_set_perm(e, 0o644)
            archive_entry_set_size(e, Int64(size))
            guard archive_write_header(a, e) >= ARCHIVE_WARN else { throw FileOpsError.failed(String(cString: archive_error_string(a))) }
            guard let h = try? FileHandle(forReadingFrom: url) else { throw FileOpsError.failed("Can't read \(url.lastPathComponent)") }
            while let chunk = try h.read(upToCount: 1 << 16), !chunk.isEmpty {
                _ = chunk.withUnsafeBytes { archive_write_data(a, $0.baseAddress, chunk.count) }
                done += chunk.count
                ctx.progress(Double(done) / Double(total))
            }
            try? h.close()
        }
        guard archive_write_close(a) == ARCHIVE_OK else { throw FileOpsError.failed(String(cString: archive_error_string(a))) }
    }

    static func isArchive(_ url: URL) -> Bool {
        let n = url.lastPathComponent.lowercased()
        return fileKind(of: url) == .archive || n.hasSuffix(".tar.gz") || n.hasSuffix(".tar.bz2") || n.hasSuffix(".tar.xz")
    }

    /// "photos.tar.gz" → "photos".
    static func stem(_ url: URL) -> String {
        var n = url.lastPathComponent
        for suffix in [".tar.gz", ".tar.bz2", ".tar.xz", ".tgz", ".tbz", ".txz", ".zip", ".tar", ".gz", ".rar", ".7z", ".bz2", ".xz"]
        where n.lowercased().hasSuffix(suffix) { n = String(n.dropLast(suffix.count)); break }
        return n
    }
}

struct ArchiveConverter: Converter {
    let id = "archive"
    func outputs(for input: URL) -> [OutputFormat] {
        guard Archive.isArchive(input) else { return [] }
        let n = input.lastPathComponent.lowercased()
        var out = [OutputFormat("extract", ext: "", label: "Extract")]
        if !n.hasSuffix(".zip") { out.append(OutputFormat("zip")) }
        if !n.hasSuffix(".tar") { out.append(OutputFormat("tar")) }
        if !(n.hasSuffix(".tgz") || n.hasSuffix(".tar.gz")) { out.append(OutputFormat("tgz", ext: "tar.gz", label: "TAR.GZ")) }
        return out
    }

    func convert(_ input: URL, to format: OutputFormat, params: Params, ctx: JobContext) async throws -> [URL] {
        let name = Archive.stem(input)
        let n = input.lastPathComponent.lowercased()
        // A plain .gz (not a tarball) holds one file.
        if format.id == "extract", n.hasSuffix(".gz") && !n.hasSuffix(".tar.gz") {
            let tmp = try ctx.outputFolder(for: input, suffix: " extracted")
            _ = try Archive.extract(input, to: tmp, ctx: ctx)
            return [tmp]
        }
        let folder = format.id == "extract"
            ? try ctx.outputFolder(for: URL(fileURLWithPath: name, relativeTo: input.deletingLastPathComponent()), suffix: "")
            : ctx.tempDirectory.appendingPathComponent("x-\(UUID().uuidString)")
        if format.id != "extract" { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let count = try Archive.extract(input, to: folder, ctx: ctx)
        if format.id == "extract" {
            guard count > 0 else { throw FileOpsError.failed("The archive is empty") }
            // A single top-level folder named like the archive replaces the wrapper (as Archive Utility does).
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            if items.count == 1, items[0].lastPathComponent == folder.lastPathComponent,
               (try? items[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let tmp = folder.deletingLastPathComponent().appendingPathComponent(".fileops-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: items[0], to: tmp)
                try FileManager.default.removeItem(at: folder)
                try FileManager.default.moveItem(at: tmp, to: folder)
            }
            return [folder]
        }
        let contents = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let out = ctx.outputURL(named: name, ext: format.ext, near: input)
        try Archive.create(contents, kind: format.id == "tgz" ? .tgz : format.id == "tar" ? .tar : .zip, to: out, ctx: ctx)
        return [out]
    }
}

struct ArchiveCreateTool: FileTool {
    let id = "archive.create", title = "Compress to Archive", symbol = "archivebox"
    let category = ToolCategory.any
    let multiInput = MultiInput.combined
    var params: [ParamSpec] {[
        .choice(key: "format", label: "Format", options: [("zip", "ZIP"), ("tgz", "TAR.GZ"), ("tar", "TAR"), ("gz", "GZIP (single file)")], defaultValue: "zip"),
    ]}
    func accepts(_ url: URL) -> Bool { true }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let kind = Archive.Kind(rawValue: params.string("format", "zip")) ?? .zip
        if kind == .gz {
            guard inputs.count == 1, !inputs[0].hasDirectoryPath, fileKind(of: inputs[0]) != .folder else {
                throw FileOpsError.failed("GZIP holds a single file; use TAR.GZ for several files or folders")
            }
            let out = ctx.outputURL(named: inputs[0].lastPathComponent, ext: "gz", near: inputs[0])
            try Archive.create(inputs, kind: .gz, to: out, ctx: ctx)
            return [out]
        }
        let base = inputs.count == 1 ? inputs[0].deletingPathExtension().lastPathComponent : "Archive"
        let out = ctx.outputURL(named: base, ext: kind == .tgz ? "tar.gz" : kind.rawValue, near: inputs[0])
        try Archive.create(inputs, kind: kind, to: out, ctx: ctx)
        return [out]
    }
}
