import Foundation

/// Minimal ZIP reader/writer for Office, EPUB and plain .zip packages.
/// DEFLATE comes from Foundation (`NSData.compressed(using: .zlib)` is raw RFC 1951), so no zlib headers needed.
public enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            for b in buf { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }
}

extension Data {
    mutating func le16(_ v: Int) { var x = UInt16(truncatingIfNeeded: v).littleEndian; Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) } }
    mutating func le32(_ v: UInt32) { var x = v.littleEndian; Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) } }
    func u16(_ o: Int) -> Int { Int(self[startIndex + o]) | Int(self[startIndex + o + 1]) << 8 }
    func u32(_ o: Int) -> UInt32 { UInt32(u16(o)) | UInt32(u16(o + 2)) << 16 }
}

public final class ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count = 0

    public init() {}

    /// `store` = no compression (required for EPUB's "mimetype"; sensible for JPEG/PNG).
    public func add(_ name: String, _ data: Data, store: Bool = false, date: Date = Date(timeIntervalSince1970: 315_532_800)) {
        let crc = CRC32.checksum(data)
        var payload = data
        var method = 0
        if !store, data.count > 64, let c = try? (data as NSData).compressed(using: .zlib) as Data, c.count < data.count {
            payload = c; method = 8
        }
        let nameData = Data(name.utf8)
        let (dosTime, dosDate) = dos(date)
        let offset = UInt32(body.count)
        // Local file header
        body.le32(0x04034B50); body.le16(20); body.le16(0x0800); body.le16(method)
        body.le16(dosTime); body.le16(dosDate); body.le32(crc)
        body.le32(UInt32(payload.count)); body.le32(UInt32(data.count))
        body.le16(nameData.count); body.le16(0); body.append(nameData); body.append(payload)
        // Central directory entry
        central.le32(0x02014B50); central.le16(0x0314); central.le16(20); central.le16(0x0800); central.le16(method)
        central.le16(dosTime); central.le16(dosDate); central.le32(crc)
        central.le32(UInt32(payload.count)); central.le32(UInt32(data.count))
        central.le16(nameData.count); central.le16(0); central.le16(0); central.le16(0); central.le16(0)
        central.le32(name.hasSuffix("/") ? 0x41ED_0010 : 0x81A4_0000); central.le32(offset); central.append(nameData)
        count += 1
    }

    public func add(_ name: String, _ text: String) { add(name, Data(text.utf8)) }

    public func finish() -> Data {
        var out = body
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.le32(0x06054B50); out.le16(0); out.le16(0); out.le16(count); out.le16(count)
        out.le32(UInt32(central.count)); out.le32(cdOffset); out.le16(0)
        return out
    }

    public func write(to url: URL) throws { try finish().write(to: url) }

    private func dos(_ d: Date) -> (Int, Int) {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: d)
        let time = (c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2
        let date = max(0, (c.year ?? 1980) - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1)
        return (time, date)
    }
}

public struct ZipReader {
    public struct Entry { public let name: String; let method: Int; let compSize: Int; let size: Int; let localOffset: Int }
    public let entries: [Entry]
    private let data: Data

    public init(url: URL) throws { try self.init(data: Data(contentsOf: url, options: .mappedIfSafe)) }

    public init(data: Data) throws {
        self.data = data
        // Find the end-of-central-directory record (within the last 64 KB + 22 bytes).
        guard data.count >= 22 else { throw FileOpsError.failed("Not a ZIP file") }
        var eocd = -1
        var i = data.count - 22
        let floor = max(0, data.count - 65_557)
        while i >= floor {
            if data.u32(i) == 0x06054B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw FileOpsError.failed("Not a ZIP file (no directory)") }
        let n = data.u16(eocd + 10)
        var p = Int(data.u32(eocd + 16))
        var list: [Entry] = []
        for _ in 0..<n {
            guard p + 46 <= data.count, data.u32(p) == 0x02014B50 else { break }
            let method = data.u16(p + 10)
            let comp = Int(data.u32(p + 20)), size = Int(data.u32(p + 24))
            let nl = data.u16(p + 28), el = data.u16(p + 30), cl = data.u16(p + 32)
            let off = Int(data.u32(p + 42))
            let name = String(decoding: data[(data.startIndex + p + 46)..<(data.startIndex + p + 46 + nl)], as: UTF8.self)
            list.append(Entry(name: name, method: method, compSize: comp, size: size, localOffset: off))
            p += 46 + nl + el + cl
        }
        entries = list
    }

    public var names: [String] { entries.map(\.name) }

    public func read(_ name: String) -> Data? {
        guard let e = entries.first(where: { $0.name == name }) ?? entries.first(where: { $0.name.lowercased() == name.lowercased() }) else { return nil }
        return read(e)
    }

    public func read(_ e: Entry) -> Data? {
        let p = e.localOffset
        guard p + 30 <= data.count, data.u32(p) == 0x04034B50 else { return nil }
        let start = p + 30 + data.u16(p + 26) + data.u16(p + 28)
        guard start + e.compSize <= data.count else { return nil }
        let raw = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + e.compSize))
        switch e.method {
        case 0: return raw
        case 8: return try? (raw as NSData).decompressed(using: .zlib) as Data
        default: return nil
        }
    }

    public func text(_ name: String) -> String? { read(name).map { String(decoding: $0, as: UTF8.self) } }
}
