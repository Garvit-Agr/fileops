import Foundation

/// Best-effort text extraction from Apple Pages documents (read-only).
/// A modern .pages file is a ZIP of "IWA" streams: chunks of raw Snappy data holding length-prefixed
/// protobuf archives. Body text lives in text-storage messages (type 2001, field 3 = text) per the
/// community documentation of the format. Styles, images and tables are not recovered.
public enum PagesReader {
    public static func read(_ url: URL) throws -> Doc {
        var zipData: Data?
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            // Older package format: a folder with Index.zip inside.
            zipData = try? Data(contentsOf: url.appendingPathComponent("Index.zip"))
            if zipData == nil { throw FileOpsError.unsupported("this older Pages format") }
        }
        let zip = try zipData.map { try ZipReader(data: $0) } ?? ZipReader(url: url)
        let names = zip.names.filter { $0.hasSuffix(".iwa") }
        let ordered = names.filter { $0.hasSuffix("Document.iwa") } + names.filter { !$0.hasSuffix("Document.iwa") }
        var texts: [String] = []
        for name in ordered {
            guard let raw = zip.read(name), let plain = try? unsnappyIWA(raw) else { continue }
            texts += storages(plain)
            if !texts.isEmpty && name.hasSuffix("Document.iwa") { break }
        }
        guard !texts.isEmpty else { throw FileOpsError.failed("No text found in this Pages document") }
        var doc = Doc(title: url.deletingPathExtension().lastPathComponent)
        for t in texts {
            for p in t.components(separatedBy: CharacterSet(charactersIn: "\n\u{2029}")) {
                let clean = p.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespaces)
                if !clean.isEmpty { doc.blocks.append(.paragraph([Run(clean)])) }
            }
        }
        return doc
    }

    /// IWA = sequence of [0x00][3-byte LE length][Snappy block].
    static func unsnappyIWA(_ d: Data) throws -> Data {
        var out = Data()
        var p = d.startIndex
        while p + 4 <= d.endIndex {
            guard d[p] == 0 else { throw FileOpsError.failed("bad IWA chunk") }
            let len = Int(d[p + 1]) | Int(d[p + 2]) << 8 | Int(d[p + 3]) << 16
            p += 4
            guard p + len <= d.endIndex else { throw FileOpsError.failed("truncated IWA") }
            out.append(try snappy(d[p..<(p + len)]))
            p += len
        }
        return out
    }

    /// Raw Snappy block decoder.
    static func snappy(_ input: Data) throws -> Data {
        let src = [UInt8](input)
        var i = 0
        func varint() -> Int {
            var v = 0, shift = 0
            while i < src.count { let b = src[i]; i += 1; v |= Int(b & 0x7F) << shift; if b < 0x80 { break }; shift += 7 }
            return v
        }
        let total = varint()
        var out = [UInt8]()
        out.reserveCapacity(total)
        while i < src.count {
            let tag = src[i]; i += 1
            switch tag & 3 {
            case 0:
                var len = Int(tag >> 2) + 1
                if len > 60 {
                    let bytes = len - 60
                    guard i + bytes <= src.count else { throw FileOpsError.failed("snappy") }
                    len = 0
                    for k in 0..<bytes { len |= Int(src[i + k]) << (8 * k) }
                    len += 1; i += bytes
                }
                guard i + len <= src.count else { throw FileOpsError.failed("snappy literal") }
                out.append(contentsOf: src[i..<(i + len)]); i += len
            default:
                var len: Int, off: Int
                switch tag & 3 {
                case 1: len = Int((tag >> 2) & 7) + 4; off = Int(tag >> 5) << 8 | Int(src[i]); i += 1
                case 2: len = Int(tag >> 2) + 1; off = Int(src[i]) | Int(src[i + 1]) << 8; i += 2
                default: len = Int(tag >> 2) + 1; off = Int(src[i]) | Int(src[i + 1]) << 8 | Int(src[i + 2]) << 16 | Int(src[i + 3]) << 24; i += 4
                }
                guard off > 0, off <= out.count else { throw FileOpsError.failed("snappy copy") }
                let start = out.count - off
                for k in 0..<len { out.append(out[start + k]) }
            }
        }
        return Data(out)
    }

    // MARK: protobuf

    struct Field { let number: Int; let wire: Int; let varint: UInt64; let bytes: Data? }

    static func fields(_ d: Data) -> [Field]? {
        var out: [Field] = []
        var p = d.startIndex
        func varint() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while p < d.endIndex {
                let b = d[p]; p += 1
                v |= UInt64(b & 0x7F) << shift
                if b < 0x80 { return v }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }
        while p < d.endIndex {
            guard let key = varint() else { return nil }
            let num = Int(key >> 3), wire = Int(key & 7)
            guard num > 0 else { return nil }
            switch wire {
            case 0: guard let v = varint() else { return nil }; out.append(Field(number: num, wire: 0, varint: v, bytes: nil))
            case 1: guard p + 8 <= d.endIndex else { return nil }; p += 8
            case 2:
                guard let l = varint(), p + Int(l) <= d.endIndex else { return nil }
                out.append(Field(number: num, wire: 2, varint: 0, bytes: d[p..<(p + Int(l))])); p += Int(l)
            case 5: guard p + 4 <= d.endIndex else { return nil }; p += 4
            default: return nil
            }
        }
        return out
    }

    /// Walks [varint len][ArchiveInfo][payloads…] and returns the text of every type-2001 payload.
    static func storages(_ d: Data) -> [String] {
        var out: [String] = []
        var p = d.startIndex
        func varint() -> Int? {
            var v = 0, shift = 0
            while p < d.endIndex { let b = d[p]; p += 1; v |= Int(b & 0x7F) << shift; if b < 0x80 { return v }; shift += 7 }
            return nil
        }
        while p < d.endIndex {
            guard let infoLen = varint(), p + infoLen <= d.endIndex, let info = fields(d[p..<(p + infoLen)]) else { break }
            p += infoLen
            for mi in info where mi.number == 2 {
                guard let b = mi.bytes, let m = fields(b) else { continue }
                let type = m.first { $0.number == 1 }?.varint ?? 0
                let length = Int(m.first { $0.number == 3 }?.varint ?? 0)
                guard p + length <= d.endIndex else { return out }
                let payload = d[p..<(p + length)]
                p += length
                if type == 2001, let f = fields(payload) {
                    let text = f.filter { $0.number == 3 }.compactMap { $0.bytes.flatMap { String(data: $0, encoding: .utf8) } }.joined()
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(text) }
                }
            }
        }
        return out
    }
}
