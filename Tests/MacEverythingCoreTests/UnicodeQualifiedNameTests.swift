import Foundation
import XCTest
@testable import MacEverythingCore

final class UnicodeQualifiedNameTests: XCTestCase {
    func testQualifiedNamesAndGlobsUseFilenameCaseNotPinyin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("qualified-names-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("DÉMO")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["ÉTÉ.txt", "avant-ÉTÉ-notes.txt", "ΈΡΓΟ.pdf", "项目ÉTÉ.md", "报告.pdf", "plain.txt", "réétée.txt", "étéà.txt", "συνέργο.pdf"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        let config = IndexConfig(rootPath: root.path)
        let s = IndexStore(scan: try XCTUnwrap(Scanner(config: config).run()), config: config)
        func hits(_ q: String, pinyin: Bool = true) throws -> Set<String> {
            let r = try XCTUnwrap(Searcher.search(Query.parse(q, store: s), options: SearchOptions(pinyin: pinyin), in: s))
            return Set(r.items.map(s.name))
        }
        XCTAssertEqual(try hits("wfn:été.txt"), ["ÉTÉ.txt"])
        XCTAssertEqual(try hits("wfn:e\u{301}te\u{301}.txt", pinyin: false), ["ÉTÉ.txt"])
        XCTAssertEqual(try hits("ww:été"), ["ÉTÉ.txt", "avant-ÉTÉ-notes.txt", "项目ÉTÉ.md"])
        XCTAssertEqual(try hits("ww:έργο"), ["ΈΡΓΟ.pdf"])
        XCTAssertEqual(try hits("wfn:έργο.pdf"), ["ΈΡΓΟ.pdf"])
        XCTAssertEqual(try hits("été.*", pinyin: false), ["ÉTÉ.txt"])
        XCTAssertEqual(try hits("项目é?é.*"), ["项目ÉTÉ.md"])
        XCTAssertEqual(try hits("*/démo/été.*"), ["ÉTÉ.txt"])
        XCTAssertEqual(try hits("case:été.txt"), [])
        XCTAssertEqual(try hits("case:ÉTÉ.txt"), ["ÉTÉ.txt"])
        XCTAssertEqual(try hits("p?aIn.txt"), ["plain.txt"])
        XCTAssertEqual(try hits("??.pdf"), ["报告.pdf"])
        XCTAssertEqual(try hits("xiangmu*"), [])
        XCTAssertEqual(try hits("wfn:baogao.pdf"), [])
        XCTAssertEqual(Presentation.highlightRanges(name: "ÉTÉ.txt", query: Query.parse("wfn:été.txt")), [NSRange(location: 0, length: 7)])
    }

    func testDecomposedNFDStoredFilenameMatchesPrecomposedQueries() throws {
        let nfdName = "E\u{301}TE\u{301}.txt"
        var b = ScanBuffer()
        b.ids = [0, 1]; b.parents = [0, 0]; b.sizes = [0, 12]; b.mtimes = [0, 100]
        b.flags = [1, 128]; b.depths = [0, 1]; b.kinds = [1, 3]
        b.nameLens = [0, UInt32(nfdName.utf8.count)]
        b.nameBytes = Array(nfdName.utf8)
        let store = IndexStore(scan: ScanOutput(buffers: [b], count: 2, homeIndex: .max, elapsed: 0, finishedAt: 0), config: IndexConfig(rootPath: "/synthetic"))
        for query in ["été", "wfn:été.txt", "ww:été", "été.*"] {
            let r = try XCTUnwrap(Searcher.search(Query.parse(query, store: store), options: SearchOptions(pinyin: false), in: store))
            XCTAssertEqual(r.items.map(store.name), [nfdName], "Query \(query) should match NFD filename")
        }
    }
}
