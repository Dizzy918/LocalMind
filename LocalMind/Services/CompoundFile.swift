//
//  CompoundFile.swift
//  LocalMind
//
//  The container of Office files from before 2007 (.xls, .ppt) and of
//  Outlook's saved emails (.msg): a small file system in one file, described
//  in Microsoft's [MS-CFB]. Folders ("storages") hold files ("streams"), cut
//  into sectors that a table chains together.
//

import Foundation

nonisolated struct CompoundFile {
    struct Entry {
        let name: String
        let isFolder: Bool
        fileprivate let left, right, child: Int
        fileprivate let start: Int
        fileprivate let size: Int
    }

    static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    /// All there is, the root folder first. A number in this list stands for
    /// an entry in what follows.
    private(set) var entries: [Entry] = []

    private let bytes: [UInt8]
    private let sectorSize: Int
    private var next: [UInt32] = []
    private var nextSmall: [UInt32] = []
    private var smallSectors: [UInt8] = []
    private let smallSize = 64
    private let smallLimit: Int

    init?(_ data: Data) {
        guard data.count >= 512, data.starts(with: Self.signature) else { return nil }
        bytes = [UInt8](data)
        let shift = bytes.uint16(30)
        guard shift == 9 || shift == 12 else { return nil }
        sectorSize = 1 << shift
        smallLimit = bytes.uint32(56)

        // Which sectors hold the table: 109 named at the start, and more in a
        // chain of their own when the file is large.
        var tables = (0..<109).map { bytes.uint32(76 + $0 * 4) }
        var more = bytes.uint32(68)
        var left = bytes.count / sectorSize
        while more < 0xFFFF_FFF0, left > 0, let sector = sector(more) {
            left -= 1
            let numbers = sectorSize / 4 - 1
            tables += (0..<numbers).map { bytes.uint32(sector.lowerBound + $0 * 4) }
            more = bytes.uint32(sector.lowerBound + numbers * 4)
        }
        for table in tables.prefix(bytes.count / sectorSize + 109) where table < 0xFFFF_FFF0 {
            guard let sector = sector(table) else { continue }
            next += stride(from: sector.lowerBound, to: sector.lowerBound + sectorSize, by: 4).map { UInt32(bytes.uint32($0)) }
        }

        let directory = chain(from: bytes.uint32(48))
        for start in stride(from: 0, to: directory.count - 127, by: 128) {
            let letters = min(max(directory.uint16(start + 64) - 2, 0), 62)
            entries.append(Entry(
                name: String(decoding: stride(from: start, to: start + letters, by: 2).map { UInt16(directory.uint16($0)) }, as: UTF16.self),
                isFolder: directory[start + 66] != 2,
                left: directory.uint32(start + 68), right: directory.uint32(start + 72), child: directory.uint32(start + 76),
                start: directory.uint32(start + 116), size: directory.uint32(start + 120)
            ))
        }
        guard let root = entries.first else { return nil }
        let small = chain(from: bytes.uint32(60))
        nextSmall = stride(from: 0, to: small.count - 3, by: 4).map { UInt32(small.uint32($0)) }
        smallSectors = chain(from: root.start)
    }

    /// The entries directly in a folder.
    func contents(of folder: Int = 0) -> [Int] {
        guard entries.indices.contains(folder) else { return [] }
        var found: [Int] = []
        var seen: Set<Int> = []
        var waiting = [entries[folder].child]
        while let index = waiting.popLast() {
            guard entries.indices.contains(index), seen.insert(index).inserted else { continue }
            found.append(index)
            waiting += [entries[index].left, entries[index].right]
        }
        return found.sorted { entries[$0].name < entries[$1].name }
    }

    func stream(_ name: String, in folder: Int = 0) -> [UInt8]? {
        contents(of: folder).first { !entries[$0].isFolder && entries[$0].name.lowercased() == name.lowercased() }.map(stream)
    }

    func stream(_ index: Int) -> [UInt8] {
        let entry = entries[index]
        guard entry.size < smallLimit else { return Array(chain(from: entry.start).prefix(entry.size)) }
        var result: [UInt8] = []
        var place = entry.start
        while result.count < entry.size, place < nextSmall.count, (place + 1) * smallSize <= smallSectors.count {
            result += smallSectors[(place * smallSize)..<((place + 1) * smallSize)]
            place = Int(nextSmall[place])
        }
        return Array(result.prefix(entry.size))
    }

    private func sector(_ number: Int) -> Range<Int>? {
        let start = (number + 1) * sectorSize
        guard number >= 0, start + sectorSize <= bytes.count else { return nil }
        return start..<(start + sectorSize)
    }

    private func chain(from start: Int) -> [UInt8] {
        var result: [UInt8] = []
        var number = start
        // Never longer than the file, so a chain that bites its tail ends.
        while result.count <= bytes.count {
            // The last sector of some files is cut short.
            let begin = (number + 1) * sectorSize
            guard number < 0xFFFF_FFF0, begin < bytes.count else { break }
            let end = min(begin + sectorSize, bytes.count)
            result += bytes[begin..<end]
            if end - begin < sectorSize { result += [UInt8](repeating: 0, count: sectorSize - (end - begin)) }
            guard number < next.count else { break }
            number = Int(next[number])
        }
        return result
    }

    // MARK: - Text from before Unicode

    /// Bytes in the encoding that a Windows code page number stands for.
    static func text(_ bytes: some Collection<UInt8>, codePage: Int?) -> String {
        let data = Data(bytes)
        if let name = codePage.flatMap(encodingName), let encoding = DocumentImporter.encoding(named: name),
           let text = String(data: data, encoding: encoding) {
            return text
        }
        return DocumentImporter.decodeText(data) ?? String(decoding: data, as: UTF8.self)
    }

    static func encodingName(_ codePage: Int) -> String? {
        switch codePage {
        case 437, 850, 852, 855, 857, 860, 861, 863, 865, 866: "cp\(codePage)"
        case 874: "windows-874"
        case 932: "shift_jis"
        case 936, 54936: "gb18030"
        case 949, 51949: "euc-kr"
        case 950: "big5"
        case 1250...1258: "windows-\(codePage)"
        case 10000, 0x8000: "macintosh"
        case 10007: "x-mac-cyrillic"
        case 0x8001: "windows-1252"
        case 20866: "koi8-r"
        case 21866: "koi8-u"
        case 28591...28605: "iso-8859-\(codePage - 28590)"
        case 50220, 50221, 50222: "iso-2022-jp"
        case 51932: "euc-jp"
        case 65001: "utf-8"
        default: nil
        }
    }
}

/// Numbers of several bytes, the lowest first; 0 past the end.
nonisolated extension RandomAccessCollection<UInt8> where Index == Int {
    func uint16(_ place: Int) -> Int {
        let start = startIndex + place
        guard place >= 0, start + 2 <= endIndex else { return 0 }
        return Int(self[start]) | Int(self[start + 1]) << 8
    }

    func uint32(_ place: Int) -> Int { uint16(place) | uint16(place + 2) << 16 }

    func uint64(_ place: Int) -> UInt64 { UInt64(uint32(place)) | UInt64(uint32(place + 4)) << 32 }

    func double(_ place: Int) -> Double { Double(bitPattern: uint64(place)) }

    /// UTF-16, the low byte of each letter first.
    var utf16Text: String {
        String(decoding: stride(from: 0, to: count - 1, by: 2).map { UInt16(uint16($0)) }, as: UTF16.self)
    }
}
