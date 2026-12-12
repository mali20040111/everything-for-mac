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

    func testRecentDocumentPackagesSurviveCustomSort() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let documents: Set<String> = ["demo.pages", "demo.numbers", "demo.key"]
        for name in documents.union(["demo.app", "folder"]) {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let config = IndexConfig(rootPath: root.path)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config).run()), config: config)
        for sort: SortKey in [.relevance, .name, .modified, .size] {
            for filter: SearchFilter in [.all, .files, .kind(3)] {
                var options = SearchOptions(sort: sort)
                options.filter = filter
                let r = try XCTUnwrap(Searcher.search(Query.parse(""), options: options, in: store))
                XCTAssertEqual(Set(r.items.map(store.name)), filter == .all ? documents.union(["demo.app"]) : documents)
            }
        }
    }

    func testFilesTabAcrossSearchPathsAndCache() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        for folder in ["report-folder", "report.pages", "report.app", "报告目录", "报告.app"] {
            try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let regular: Set<String> = ["report", "report.unknown", "report.pdf", "report.zip", "report.swift"]
        let files = regular.union(["report.pages"])
        for name in regular.union(["报告.txt"]) { try Data().write(to: root.appendingPathComponent(name)) }
        let config = IndexConfig(rootPath: root.path)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config).run()), config: config)
        var options = SearchOptions()
        options.filter = .files
        func names(_ text: String) throws -> Set<String> {
            let result = try XCTUnwrap(Searcher.search(Query.parse(text), options: options, in: store))
            XCTAssertEqual(result.total, result.items.count)
            return Set(result.items.map { store.name($0) })
        }
        for sort: SortKey in [.relevance, .name, .size, .modified] {
            options.sort = sort
            XCTAssertEqual(try names(""), files.union(["报告.txt"]))
            XCTAssertEqual(try names("report"), files)
            XCTAssertEqual(try names("report !zip"), files.subtracting(["report.zip"]))
            XCTAssertEqual(try names("bg"), ["报告.txt"])
            XCTAssertEqual(try names("kind:app"), [])
            XCTAssertEqual(try names("folder:"), [])
            XCTAssertEqual(try names("ext:pdf"), ["report.pdf"])
            XCTAssertEqual(try names("report*"), files)
        }
        XCTAssertTrue(hitNames("file:report", in: store).contains("report.app"))
        options.sort = .relevance
        let cache = SearchCache(), query = Query.parse("report")
        let result = try XCTUnwrap(Searcher.search(query, options: options, in: store))
        cache.insert(result)
        XCTAssertNil(cache.lookup(query: query, options: SearchOptions(), store: store))
        let all = try XCTUnwrap(Searcher.search(query, in: store, previous: result))
        XCTAssertEqual(all.total, files.count + 2)
        XCTAssertFalse(all.isNarrowed)
        let other = IndexStore(scan: try XCTUnwrap(Scanner(config: config).run()), config: config)
        let sources = [SearchSource(id: "one", displayName: "", isOnline: true, store: store),
                       SearchSource(id: "two", displayName: "", isOnline: true, store: other)]
        let merged = try XCTUnwrap(MultiSearcher.search(query, options: options, in: sources, caches: ["one": cache]))
        XCTAssertEqual(merged.total, files.count * 2)
        XCTAssertTrue(merged.items.allSatisfy { files.contains(sources[$0.sourceIndex].store.name($0.entryID)) })
    }

    func testCategoryShorthandFiltersAndOrNegation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("maceverything-kind-shorthands-\(UUID().uuidString)")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("Music"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Demo.app"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: root.appendingPathComponent("Music/bach.mp3"))
        try Data("a".utf8).write(to: root.appendingPathComponent("Music/jazz.flac"))
        try Data("a".utf8).write(to: root.appendingPathComponent("clip.mp4"))
        try Data("a".utf8).write(to: root.appendingPathComponent("cover.png"))
        try Data("a".utf8).write(to: root.appendingPathComponent("notes.pdf"))
        try Data("a".utf8).write(to: root.appendingPathComponent("main.swift"))
        try Data("a".utf8).write(to: root.appendingPathComponent("release.zip"))

        let config = IndexConfig(rootPath: root.path)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config).run()), config: config)

        XCTAssertEqual(hitNames("music:", in: store), ["bach.mp3", "jazz.flac"])
        XCTAssertEqual(hitNames("audio:", in: store), ["bach.mp3", "jazz.flac"])
        XCTAssertEqual(hitNames("music:bach", in: store), ["bach.mp3"])
        XCTAssertEqual(hitNames("video:", in: store), ["clip.mp4"])
        XCTAssertEqual(hitNames("video:clip", in: store), ["clip.mp4"])
        XCTAssertEqual(hitNames("application:", in: store), ["Demo.app"])
        XCTAssertEqual(hitNames("app:demo", in: store), ["Demo.app"])
        XCTAssertEqual(hitNames("exe:", in: store), ["Demo.app"])
        XCTAssertEqual(hitNames("image:", in: store), ["cover.png"])
        XCTAssertEqual(hitNames("pic:cov", in: store), ["cover.png"])
        XCTAssertEqual(hitNames("doc:", in: store), ["notes.pdf"])
        XCTAssertEqual(hitNames("document:not", in: store), ["notes.pdf"])
        XCTAssertEqual(hitNames("code:", in: store), ["main.swift"])
        XCTAssertEqual(hitNames("archive:", in: store), ["release.zip"])
        XCTAssertEqual(hitNames("zip:rel", in: store), ["release.zip"])
        XCTAssertEqual(hitNames("dir:", in: store), ["Music"])
        XCTAssertEqual(hitNames("music:bach | video:clip", in: store), ["bach.mp3", "clip.mp4"])
        XCTAssertEqual(hitNames("kind:music", in: store), ["bach.mp3", "jazz.flac"])
        XCTAssertEqual(hitNames("kind:application", in: store), ["Demo.app"])
        XCTAssertEqual(Presentation.highlightRanges(name: "bach.mp3", query: Query.parse("music:bach")), [NSRange(location: 0, length: 4)])
    }
}
