import Foundation

/// Reader for OLE2 / Compound File Binary containers (legacy .xls, .ppt, .doc).
public struct OLE2 {
    let data: Data
    let sectorSize: Int
    let miniSectorSize: Int
    let miniCutoff: Int
    let fat: [UInt32]
    let miniFat: [UInt32]
    public let entries: [(name: String, type: Int, start: UInt32, size: Int)]
    let miniStream: Data

    static let endOfChain: UInt32 = 0xFFFF_FFFE

    public init(url: URL) throws { try self.init(data: Data(contentsOf: url)) }

    public init(data: Data) throws {
        let d = data.startIndex == 0 ? data : Data(data)
        self.data = d
        guard d.count >= 512, d.prefix(8) == Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) else {
            throw FileOpsError.failed("Not an OLE2 (legacy Office) file")
        }
        sectorSize = 1 << d.u16(0x1E)
        miniSectorSize = 1 << d.u16(0x20)
        miniCutoff = Int(d.u32(0x38))
        let ss = sectorSize
        func sector(_ n: UInt32) -> Data? {
            let off = (Int(n) + 1) * ss
            return off + ss <= d.count ? d.subdata(in: off..<(off + ss)) : nil
        }
        // DIFAT: 109 entries in the header, then chained DIFAT sectors.
        var fatSectors: [UInt32] = []
        for i in 0..<109 { let v = d.u32(0x4C + i * 4); if v < 0xFFFF_FFFA { fatSectors.append(v) } }
        var difat = d.u32(0x44), guardCount = 0
        while difat < 0xFFFF_FFFA, let s = sector(difat), guardCount < 10_000 {
            for i in 0..<(ss / 4 - 1) { let v = s.u32(i * 4); if v < 0xFFFF_FFFA { fatSectors.append(v) } }
            difat = s.u32(ss - 4); guardCount += 1
        }
        var fat: [UInt32] = []
        for fs in fatSectors { if let s = sector(fs) { for i in 0..<(ss / 4) { fat.append(s.u32(i * 4)) } } }
        self.fat = fat
        func chain(_ start: UInt32) -> Data {
            var out = Data(), n = start, seen = Set<UInt32>()
            while n < 0xFFFF_FFFA, Int(n) < fat.count, !seen.contains(n), let s = sector(n) { seen.insert(n); out.append(s); n = fat[Int(n)] }
            return out
        }
        // Mini FAT.
        let miniFatData = chain(d.u32(0x3C))
        miniFat = (0..<(miniFatData.count / 4)).map { miniFatData.u32($0 * 4) }
        // Directory.
        let dir = chain(d.u32(0x30))
        var entries: [(String, Int, UInt32, Int)] = []
        for i in 0..<(dir.count / 128) {
            let e = dir.subdata(in: (i * 128)..<(i * 128 + 128))
            let nameLen = max(0, min(64, e.u16(64)) - 2)
            let name = String(decoding: stride(from: 0, to: nameLen, by: 2).map { UInt16(e.u16($0)) }, as: UTF16.self)
            entries.append((name, Int(e[66]), e.u32(116), Int(e.u32(120))))
        }
        self.entries = entries
        miniStream = entries.first { $0.1 == 5 }.map { chain($0.2) } ?? Data()
    }

    public func stream(_ name: String) -> Data? {
        guard let e = entries.first(where: { $0.type == 2 && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        if e.size < miniCutoff {
            var out = Data(), n = e.start, seen = Set<UInt32>()
            while n < 0xFFFF_FFFA, Int(n) < miniFat.count, !seen.contains(n) {
                seen.insert(n)
                let off = Int(n) * miniSectorSize
                guard off + miniSectorSize <= miniStream.count else { break }
                out.append(miniStream.subdata(in: off..<(off + miniSectorSize)))
                n = miniFat[Int(n)]
            }
            return out.prefix(e.size)
        }
        var out = Data(), n = e.start, seen = Set<UInt32>()
        while n < 0xFFFF_FFFA, Int(n) < fat.count, !seen.contains(n) {
            seen.insert(n)
            let off = (Int(n) + 1) * sectorSize
            guard off + sectorSize <= data.count else { break }
            out.append(data.subdata(in: off..<(off + sectorSize)))
            n = fat[Int(n)]
        }
        return out.prefix(e.size)
    }
}
