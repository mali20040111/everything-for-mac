import Foundation
import XCTest
@testable import MacEverythingCore

final class ExtendedFilterTests: XCTestCase {
    private func makeFixtureStore() throws -> (URL, IndexStore) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("maceverything-ext-filters-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Sources/Deep"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Docs"), withIntermediateDirectories: true)
        try Data(repeating: 65, count: 100).write(to: root.appendingPathComponent("Package.swift"))
        try Data(repeating: 66, count: 1024).write(to: root.appendingPathComponent("MyPackage.swift"))
        try Data(repeating: 67, count: 2048).write(to: root.appendingPathComponent("Sources/test.swift"))
        try Data(repeating: 68, count: 10).write(to: root.appendingPathComponent("Sources/unit-test.swift"))
        try Data(repeating: 69, count: 10).write(to: root.appendingPathComponent("Sources/testing.swift"))
        try Data(repeating: 70, count: 10).write(to: root.appendingPathComponent("Sources/contest.swift"))
        try Data(repeating: 71, count: 10).write(to: root.appendingPathComponent("Sources/Deep/very_long_filename_here.md"))
        try Data(repeating: 72, count: 10).write(to: root.appendingPathComponent("Docs/a.txt"))
        let config = IndexConfig(rootPath: root.path)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config).run()), config: config)
        return (root, store)
    }

    private func hitNames(_ raw: String, in store: IndexStore) -> Set<String> {
        let query = Query.parse(raw)
        let result = Searcher.search(query, options: SearchOptions(), in: store)
        return Set((result?.items ?? []).map { store.name($0) })
    }

    func testWholeWordAndWholeFilenameFiltersAndHighlights() throws {
        let (root, store) = try makeFixtureStore()
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(hitNames("ww:test", in: store), ["test.swift", "unit-test.swift"])
        XCTAssertEqual(hitNames("wholeword:test", in: store), ["test.swift", "unit-test.swift"])

        XCTAssertEqual(hitNames("wfn:package.swift", in: store), ["Package.swift"])
        XCTAssertEqual(hitNames("wholefilename:Package.swift", in: store), ["Package.swift"])

        let wwRanges = Presentation.highlightRanges(name: "unit-test.swift", query: Query.parse("ww:test"))
        XCTAssertEqual(wwRanges, [NSRange(location: 5, length: 4)])
        let wfnRanges = Presentation.highlightRanges(name: "Package.swift", query: Query.parse("wfn:package.swift"))
        XCTAssertEqual(wfnRanges, [NSRange(location: 0, length: 13)])
    }

    func testParentDepthNameLengthAndInclusiveSizeFilters() throws {
        let (root, store) = try makeFixtureStore()
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(hitNames("parent:docs", in: store), ["a.txt"])
        XCTAssertEqual(hitNames("parent:Deep", in: store), ["very_long_filename_here.md"])
        XCTAssertEqual(hitNames("parent:\(root.lastPathComponent) file:", in: store), ["Package.swift", "MyPackage.swift"])

        let rootDepth = Int(store.depth[0])
        XCTAssertEqual(hitNames("depth:\(rootDepth + 1) file:", in: store), ["Package.swift", "MyPackage.swift"])
        XCTAssertEqual(hitNames("depth:>=\(rootDepth + 3) file:", in: store), ["very_long_filename_here.md"])
        XCTAssertEqual(hitNames("depth:<=\(rootDepth + 1) file:", in: store), ["Package.swift", "MyPackage.swift"])

        XCTAssertEqual(hitNames("len:<=5 file:", in: store), ["a.txt"])
        XCTAssertEqual(hitNames("len:>20 file:", in: store), ["very_long_filename_here.md"])

        XCTAssertEqual(hitNames("size:>=1kb file:", in: store), ["MyPackage.swift", "test.swift"])
        XCTAssertEqual(hitNames("size:<=100 file:", in: store), [
            "Package.swift", "unit-test.swift", "testing.swift", "contest.swift",
            "very_long_filename_here.md", "a.txt"
        ])
    }

    func testEmptyQueryHonorsExplicitSortAndDirection() throws {
        let (root, store) = try makeFixtureStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let sizeDesc = try XCTUnwrap(Searcher.search(Query.parse(""), options: SearchOptions(sort: .size, ascending: false), in: store))
        let sizeAsc = try XCTUnwrap(Searcher.search(Query.parse(""), options: SearchOptions(sort: .size, ascending: true), in: store))
        XCTAssertEqual(store.name(try XCTUnwrap(sizeDesc.items.first)), "test.swift")
        XCTAssertEqual(store.size(try XCTUnwrap(sizeAsc.items.first)), 10)

        let nameAsc = try XCTUnwrap(Searcher.search(Query.parse(""), options: SearchOptions(sort: .name, ascending: true), in: store))
        let nameDesc = try XCTUnwrap(Searcher.search(Query.parse(""), options: SearchOptions(sort: .name, ascending: false), in: store))
        XCTAssertEqual(store.name(try XCTUnwrap(nameAsc.items.first)), "a.txt")
        XCTAssertEqual(store.name(try XCTUnwrap(nameDesc.items.first)), "very_long_filename_here.md")
    }
}
