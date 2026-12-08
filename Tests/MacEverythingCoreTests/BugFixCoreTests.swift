import XCTest
import Foundation
@testable import MacEverythingCore

final class BugFixCoreTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingBugFixCore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testEmptyQueryShowsAllAppsFoldersAndExternalDriveFiles() throws {
        // Startup-like store with homeIndex set and >200 apps outside home.
        var buffer = ScanBuffer()
        var nextID: UInt32 = 1
        func add(parent: UInt32, name: String, mtime: UInt32, flags: UInt8, depth: UInt8, kind: UInt8) -> UInt32 {
            let id = nextID
            nextID += 1
            Array(name.utf8).withUnsafeBufferPointer {
                buffer.append(id: id, parent: parent, size: 100, mtime: mtime, flags: flags, depth: depth, kind: kind, name: $0)
            }
            return id
        }

        let appsDir = add(parent: 0, name: "Applications", mtime: 10, flags: SiftFlag.dir, depth: 1, kind: 1)
        for i in 0..<220 {
            _ = add(parent: appsDir, name: "App\(i).app", mtime: UInt32(1000 + i), flags: SiftFlag.dir | SiftFlag.package, depth: 2, kind: 2)
        }
        let sysDir = add(parent: 0, name: "System", mtime: 10, flags: SiftFlag.dir, depth: 1, kind: 1)
        let sysAppsDir = add(parent: sysDir, name: "Applications", mtime: 10, flags: SiftFlag.dir | SiftFlag.noise, depth: 2, kind: 1)
        let sysAppsInherited = Array("Applications".utf8).withUnsafeBufferPointer { n in
            Array("".utf8).withUnsafeBufferPointer { p in
                Classifier.inheritedForChildren(dirFlags: SiftFlag.dir | SiftFlag.noise, dirName: n, dirDepth: 2, parentName: p, isHome: false, isSystemApplications: true)
            }
        }
        let safariFlags = Array("Safari.app".utf8).withUnsafeBufferPointer { Classifier.flags(name: $0, type: 1, bsdFlags: 0, inherited: sysAppsInherited) }
        let safariID = add(parent: sysAppsDir, name: "Safari.app", mtime: 5000, flags: safariFlags, depth: 3, kind: 2)
        XCTAssertEqual(safariFlags & SiftFlag.noise, 0)

        let usersDir = add(parent: 0, name: "Users", mtime: 10, flags: SiftFlag.dir, depth: 1, kind: 1)
        let homeID = add(parent: usersDir, name: "tester", mtime: 10, flags: SiftFlag.dir, depth: 2, kind: 1)
        let userFolderID = add(parent: homeID, name: "Projects", mtime: 4000, flags: SiftFlag.dir | SiftFlag.userArea, depth: 3, kind: 1)
        let userDocID = add(parent: userFolderID, name: "notes.md", mtime: 4500, flags: SiftFlag.userArea, depth: 4, kind: 3)

        let startupStore = IndexStore(
            scan: ScanOutput(buffers: [buffer], count: Int(nextID), homeIndex: homeID, elapsed: 0, finishedAt: 0),
            config: IndexConfig(rootPath: "/")
        )

        // External drive store has homeIndex == UInt32.max (no userArea flag on any entry).
        var extBuffer = ScanBuffer()
        Array("BackupFolder".utf8).withUnsafeBufferPointer {
            extBuffer.append(id: 1, parent: 0, size: 0, mtime: 3000, flags: SiftFlag.dir, depth: 1, kind: 1, name: $0)
        }
        Array("photo.png".utf8).withUnsafeBufferPointer {
            extBuffer.append(id: 2, parent: 1, size: 512, mtime: 4800, flags: 0, depth: 2, kind: 4, name: $0)
        }
        let externalStore = IndexStore(
            scan: ScanOutput(buffers: [extBuffer], count: 3, homeIndex: .max, elapsed: 0, finishedAt: 0),
            config: IndexConfig(rootPath: "/Volumes/Work")
        )

        // 1) Apps tab with empty query lists all 221 apps (including /Applications and /System/Applications), uncapped by 200.
        let appsResult = try XCTUnwrap(Searcher.search(Query.parse(""), options: SearchOptions(kind: 2), in: startupStore))
        XCTAssertEqual(appsResult.total, 221)
        XCTAssertTrue(appsResult.items.contains(safariID))

        let sources = [
            SearchSource(id: "startup", displayName: "", isOnline: true, store: startupStore),
            SearchSource(id: "ext", displayName: "Work", isOnline: true, store: externalStore)
        ]
        let multiApps = try XCTUnwrap(MultiSearcher.search(Query.parse(""), options: SearchOptions(kind: 2), in: sources))
        XCTAssertEqual(multiApps.total, 221)

        // 2) Folders tab with empty query returns folders instead of 0.
        let foldersResult = try XCTUnwrap(Searcher.search(Query.parse(""), options: SearchOptions(kind: 1), in: startupStore))
        XCTAssertEqual(foldersResult.items, [userFolderID])
        let multiFolders = try XCTUnwrap(MultiSearcher.search(Query.parse(""), options: SearchOptions(kind: 1), in: sources))
        XCTAssertEqual(multiFolders.total, 2)

        // 3) All tab with empty query includes both user files and external drive files, excluding folders.
        let multiAll = try XCTUnwrap(MultiSearcher.search(Query.parse(""), options: SearchOptions(kind: nil), in: sources))
        XCTAssertTrue(multiAll.items.contains { $0.sourceIndex == 0 && $0.entryID == userDocID })
        XCTAssertTrue(multiAll.items.contains { $0.sourceIndex == 1 && $0.entryID == 2 })
        XCTAssertFalse(multiAll.items.contains { $0.sourceIndex == 0 && $0.entryID == userFolderID })
    }

    func testSymlinkAppClassifiedAsApp() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let targetApp = root.appendingPathComponent("Caskroom/RealTool.app")
        try fm.createDirectory(at: targetApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let linkedApp = root.appendingPathComponent("LinkedTool.app")
        try fm.createSymbolicLink(at: linkedApp, withDestinationURL: targetApp)

        let config = IndexConfig(rootPath: root.path)
        let scan = try XCTUnwrap(Scanner(config: config, threads: 2).run())
        let store = IndexStore(scan: scan, config: config)
        store.write { store.buildHash() }

        let linkedID = try XCTUnwrap(store.resolve(path: linkedApp.path))
        XCTAssertNotEqual(store.flags[Int(linkedID)] & SiftFlag.symlink, 0)
        XCTAssertEqual(store.kind[Int(linkedID)], 2)

        let apps = try XCTUnwrap(Searcher.search(Query.parse(""), options: SearchOptions(kind: 2), in: store))
        XCTAssertTrue(apps.items.contains(linkedID))
    }

    func testMixedChineseAndNonASCIIUppercaseCaseFolding() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Café报告.pdf")
        try Data("hello".utf8).write(to: file)

        let config = IndexConfig(rootPath: root.path)
        let scan = try XCTUnwrap(Scanner(config: config, threads: 2).run())
        let store = IndexStore(scan: scan, config: config)
        store.write { store.buildHash() }

        // Test scan-built entry
        for query in ["café", "café报告", "cafébaogao", "cafébg", "baogao", "bg"] {
            let result = try XCTUnwrap(Searcher.search(Query.parse(query), in: store))
            XCTAssertTrue(result.items.contains { store.name($0) == "Café报告.pdf" }, "Expected query '\(query)' to match Café报告.pdf")
        }

        // Test live mutation insert path
        store.write {
            Array("Über方案.txt".utf8).withUnsafeBufferPointer { name in
                _ = store.insert(parent: 0, name: name, attrs: EntryAttrs(type: 0, bsdFlags: 0, size: 12, mtime: 100))
            }
        }
        for query in ["über", "über方案", "überfangan", "überfa", "fangan"] {
            let result = try XCTUnwrap(Searcher.search(Query.parse(query), in: store))
            XCTAssertTrue(result.items.contains { store.name($0) == "Über方案.txt" }, "Expected query '\(query)' to match Über方案.txt")
        }
    }

    func testNFDDirectoryScanIndexesChildren() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let nfdName = "Cafe\u{0301}Dir"
        let nfdDir = root.appendingPathComponent(nfdName)
        try FileManager.default.createDirectory(at: nfdDir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: nfdDir.appendingPathComponent("nested.txt"))

        let config = IndexConfig(rootPath: root.path)
        let scan = try XCTUnwrap(Scanner(config: config, threads: 2).run())
        let store = IndexStore(scan: scan, config: config)
        let result = try XCTUnwrap(Searcher.search(Query.parse("nested"), in: store))
        XCTAssertEqual(result.total, 1)
        XCTAssertTrue(store.path(result.items[0]).hasSuffix("/CaféDir/nested.txt"))
    }
}
