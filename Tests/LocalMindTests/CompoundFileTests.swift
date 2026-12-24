//
//  CompoundFileTests.swift
//  LocalMindTests
//
//  The container of old Office files and Outlook's emails, and a way to put
//  one together for the tests of what's in it.
//

import Foundation
import XCTest
@testable import LocalMind

final class CompoundFileTests: XCTestCase {
    static func number(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
    static func wide(_ text: String) -> [UInt8] { text.utf16.flatMap { number(Int($0), 2) } }

    /// `files` by path, one folder deep at most, of less than 4 KB each.
    static func container(_ files: [(path: String, content: [UInt8])]) -> Data {
        struct Item {
            var name: String
            var kind: UInt8
            var next = -1
            var child = -1
            var start = 0
            var size = 0
        }
        var items = [Item(name: "Root Entry", kind: 5)]
        var folders = ["": 0]
        var last: [Int: Int] = [:]
        var small: [UInt8] = []
        var smallTable: [Int] = []
        func add(_ item: Item, to folder: Int) -> Int {
            items.append(item)
            let index = items.count - 1
            if let before = last[folder] { items[before].next = index } else { items[folder].child = index }
            last[folder] = index
            return index
        }
        for file in files {
            let parts = file.path.split(separator: "/").map(String.init)
            if parts.count == 2, folders[parts[0]] == nil { folders[parts[0]] = add(Item(name: parts[0], kind: 1), to: 0) }
            let folder = parts.count == 2 ? folders[parts[0]] ?? 0 : 0
            let sectors = (file.content.count + 63) / 64
            _ = add(Item(name: parts.last ?? "", kind: 2, start: smallTable.count, size: file.content.count), to: folder)
            for index in 0..<sectors { smallTable.append(index == sectors - 1 ? -2 : smallTable.count + 1) }
            small += file.content
            small += [UInt8](repeating: 0, count: sectors * 64 - file.content.count)
        }
        func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: (512 - bytes.count % 512) % 512) }
        while smallTable.count % 128 != 0 { smallTable.append(-1) }
        // The table's own sector, then the small table, the small files and
        // the directory.
        let tableStart = 1
        let filesStart = tableStart + smallTable.count / 128
        let content = padded(small)
        let directoryStart = filesStart + content.count / 512
        items[0].start = filesStart
        items[0].size = small.count
        var directory: [UInt8] = []
        for item in items {
            let name = wide(item.name)
            directory += name
            directory += [UInt8](repeating: 0, count: 64 - name.count)
            directory += number(name.count + 2, 2)
            directory += [item.kind, 1]
            for value in [-1, item.next, item.child] { directory += number(value, 4) }
            directory += [UInt8](repeating: 0, count: 36)
            for value in [item.start, item.size, 0] { directory += number(value, 4) }
        }
        directory = padded(directory)
        let end = directoryStart + directory.count / 512
        var table = [-3]
        for (from, to) in [(tableStart, filesStart), (filesStart, directoryStart), (directoryStart, end)] {
            for sector in from..<to { table.append(sector == to - 1 ? -2 : sector + 1) }
        }
        precondition(table.count <= 128)
        while table.count < 128 { table.append(-1) }

        var header = CompoundFile.signature
        header += [UInt8](repeating: 0, count: 16)
        for value in [0x3E, 3, 0xFFFE, 9, 6] { header += number(value, 2) }
        header += [UInt8](repeating: 0, count: 10)
        for value in [1, directoryStart, 0, 4096, tableStart, filesStart - tableStart, -2, 0, 0] { header += number(value, 4) }
        for _ in 0..<108 { header += number(-1, 4) }
        for sector in table { header += number(sector, 4) }
        for sector in smallTable { header += number(sector, 4) }
        return Data(header + content + directory)
    }

    func testFilesAndFoldersAreFound() throws {
        let long = (0..<1_000).map { UInt8($0 % 251) }
        let file = try XCTUnwrap(CompoundFile(Self.container([("One", [1, 2, 3]), ("Box/Two", long), ("Box/Three", [])])))
        XCTAssertEqual(file.stream("one"), [1, 2, 3])
        let box = try XCTUnwrap(file.contents().first { file.entries[$0].isFolder })
        XCTAssertEqual(file.entries[box].name, "Box")
        XCTAssertEqual(file.stream("Two", in: box), long)
        XCTAssertEqual(file.stream("Three", in: box), [])
        XCTAssertNil(file.stream("Two"))
        XCTAssertNil(CompoundFile(Data("not one".utf8)))
    }

    /// Every byte wrong in turn: the readers may find nothing, not stop.
    func testDamagedFilesAreReadAsFarAsTheyGo() {
        let files = [OldExcelTextTests.workbook, OldPowerPointTextTests.deck, OutlookTextTests.message]
        for whole in files {
            for place in whole.indices where whole[place] != 0 || place % 7 == 0 {
                var damaged = whole
                damaged[place] ^= place % 2 == 0 ? 0xFF : 0x01
                _ = OldExcelText.text(damaged, named: "Damaged")
                _ = OldPowerPointText.text(damaged)
                _ = OutlookText.text(damaged, page: { $0 }, richText: { _ in nil })
            }
            for length in stride(from: 0, to: whole.count, by: 97) {
                _ = OldExcelText.text(whole.prefix(length), named: "Cut")
                _ = OldPowerPointText.text(whole.prefix(length))
            }
        }
    }
}
