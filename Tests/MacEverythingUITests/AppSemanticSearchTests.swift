import AppKit
import XCTest
import MacEverythingCore
@testable import MacEverythingApp

final class AppSemanticSearchTests: XCTestCase {
    private struct EntrySpec {
        let name: String
        let parent: UInt32
        let kind: UInt8
        let flags: UInt8
        let depth: UInt8
        let mtime: UInt32
    }

    private func makeStore(root: String = "/", specs: [EntrySpec]) -> IndexStore {
        var buffer = ScanBuffer()
        let count = specs.count
        buffer.ids = (0..<count).map { UInt32($0) }
        buffer.parents = specs.map(\.parent)
        buffer.sizes = [UInt32](repeating: 4096, count: count)
        buffer.mtimes = specs.map(\.mtime)
        buffer.flags = specs.map(\.flags)
        buffer.depths = specs.map(\.depth)
        buffer.kinds = specs.map(\.kind)
        buffer.nameLens = specs.map { UInt32($0.name.utf8.count) }
        buffer.nameBytes = Array(specs.map(\.name).joined().utf8)
        return IndexStore(
            scan: ScanOutput(buffers: [buffer], count: count, homeIndex: .max, elapsed: 0, finishedAt: 0),
            config: IndexConfig(rootPath: root)
        )
    }

    private func standardSpecs() -> [EntrySpec] {
        // 0: /
        // 1: /Applications
        // 2: /System
        // 3: /System/Applications
        // 4: /System/Applications/Utilities
        // 5: /System/Applications/Utilities/Terminal.app
        // 6: /Applications/Ghostty.app
        // 7: /Applications/NewTerm.app (unknown third-party terminal with MDItemKeywords="Terminal")
        // 8: /Applications/Ghostty.app/Contents/Helpers/Helper.app (nested inPackage helper)
        // 9: /Users/me/我的终端笔记.md (regular doc containing "终端")
        // 10: /System/Applications/Music.app
        // 11: /Applications/NeteaseMusic.app
        // 12: /Applications/IndieAudio.app (unknown app with public.app-category.music)
        // 13: /Applications/Maccy.app (silent metadata clipboard app)
        // 14: /Applications/PixPin.app (silent metadata screenshot app)
        // 15: /Applications/CustomBrowser.app (unknown browser with http/https URL schemes)
        // 16: /Applications/CustomArchiver.app (unknown archiver with zip/7z/rar)
        // 17: /Applications/Kazumi.app (niche app for custom alias test)
        let dirFlag = SiftFlag.dir
        let appFlag = SiftFlag.dir | SiftFlag.package
        return [
            EntrySpec(name: "", parent: 0, kind: 1, flags: dirFlag, depth: 0, mtime: 100),
            EntrySpec(name: "Applications", parent: 0, kind: 1, flags: dirFlag, depth: 1, mtime: 100),
            EntrySpec(name: "System", parent: 0, kind: 1, flags: dirFlag | SiftFlag.noise, depth: 1, mtime: 100),
            EntrySpec(name: "Applications", parent: 2, kind: 1, flags: dirFlag, depth: 2, mtime: 100),
            EntrySpec(name: "Utilities", parent: 3, kind: 1, flags: dirFlag, depth: 3, mtime: 100),
            EntrySpec(name: "Terminal.app", parent: 4, kind: 2, flags: appFlag, depth: 4, mtime: 200),
            EntrySpec(name: "Ghostty.app", parent: 1, kind: 2, flags: appFlag, depth: 2, mtime: 200),
            EntrySpec(name: "NewTerm.app", parent: 1, kind: 2, flags: appFlag, depth: 2, mtime: 200),
            EntrySpec(name: "Helper.app", parent: 6, kind: 2, flags: appFlag | SiftFlag.inPackage, depth: 3, mtime: 200),
            EntrySpec(name: "我的终端笔记.md", parent: 0, kind: 3, flags: SiftFlag.userArea, depth: 2, mtime: 200),
            EntrySpec(name: "Music.app", parent: 3, kind: 2, flags: appFlag, depth: 3, mtime: 200),
            EntrySpec(name: "NeteaseMusic.app", parent: 1, kind: 2, flags: appFlag, depth: 2, mtime: 200),
            EntrySpec(name: "IndieAudio.app", parent: 1, kind: 2, flags: appFlag, depth: 2, mtime: 200),
            EntrySpec(name: "Maccy.app", parent: 1, kind: 2, flags: appFlag, depth: 2, mtime: 200),
            EntrySpec(name: "PixPin.app", parent: 1, kind: 2, flags: appFlag, depth: 2, mtime: 200),
            EntrySpec(name: "CustomBrowser.app", parent: 1, kind: 2, flags: appFlag, depth: 2, mtime: 200),
            EntrySpec(name: "CustomArchiver.app", parent: 1, kind: 2, flags: appFlag, depth: 2, mtime: 200),
            EntrySpec(name: "Kazumi.app", parent: 1, kind: 2, flags: appFlag, depth: 2, mtime: 200)
        ]
    }

    private func mockMetadata(for path: String) -> AppBundleMetadata {
        switch path {
        case "/System/Applications/Utilities/Terminal.app":
            return AppBundleMetadata(bundleID: "com.apple.Terminal", localizedNames: ["终端", "Terminal"], keywords: [], category: "public.app-category.utilities", docTypeNames: ["Terminal shell script"], docTypeExtensions: [], urlSchemes: ["ssh"])
        case "/Applications/Ghostty.app":
            return AppBundleMetadata(bundleID: "com.mitchellh.ghostty", localizedNames: ["Ghostty"], keywords: ["Terminal"], category: "public.app-category.developer-tools", docTypeNames: ["Terminal scripts"], docTypeExtensions: ["command", "sh", "zsh"], urlSchemes: [])
        case "/Applications/NewTerm.app":
            // Brand new unknown terminal with zero hardcoding in AppSemanticIndex.
            return AppBundleMetadata(bundleID: "com.unknown.newterm", localizedNames: ["NewTerm"], keywords: ["Terminal"], category: nil, docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        case "/System/Applications/Music.app":
            return AppBundleMetadata(bundleID: "com.apple.Music", localizedNames: ["音乐", "Music"], keywords: [], category: "public.app-category.music", docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        case "/Applications/NeteaseMusic.app":
            return AppBundleMetadata(bundleID: "com.netease.163music", localizedNames: ["网易云音乐"], keywords: [], category: "public.app-category.music", docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        case "/Applications/IndieAudio.app":
            return AppBundleMetadata(bundleID: "com.indie.audioplayer", localizedNames: ["IndieAudio"], keywords: [], category: "public.app-category.music", docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        case "/Applications/Maccy.app":
            return AppBundleMetadata(bundleID: "org.p0deje.Maccy", localizedNames: ["Maccy"], keywords: [], category: "public.app-category.productivity", docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        case "/Applications/PixPin.app":
            return AppBundleMetadata(bundleID: "com.depthpicture.PixPin", localizedNames: ["PixPin"], keywords: [], category: "public.app-category.productivity", docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        case "/Applications/CustomBrowser.app":
            return AppBundleMetadata(bundleID: "com.unknown.browser", localizedNames: ["CustomBrowser"], keywords: [], category: nil, docTypeNames: ["HTML"], docTypeExtensions: ["html"], urlSchemes: ["http", "https"])
        case "/Applications/CustomArchiver.app":
            return AppBundleMetadata(bundleID: "com.unknown.archiver", localizedNames: ["CustomArchiver"], keywords: [], category: nil, docTypeNames: ["Archive"], docTypeExtensions: ["zip", "7z", "rar", "tar"], urlSchemes: [])
        case "/Applications/Kazumi.app":
            return AppBundleMetadata(bundleID: "com.unknown.kazumi", localizedNames: ["Kazumi"], keywords: [], category: nil, docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        default:
            return AppBundleMetadata(bundleID: nil, localizedNames: [], keywords: [], category: nil, docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        }
    }

    func testTerminalAndUnknownTerminalMatchChineseAndPinyinAndRankAboveRegularDoc() throws {
        let store = makeStore(specs: standardSpecs())
        let source = SearchSource(id: "startup", displayName: "", isOnline: true, store: store)
        let aliases = AppAliasStore(fileURL: nil)
        let index = AppSemanticIndex(aliasStore: aliases, metadataReader: mockMetadata)
        index.rebuildSync(sources: [source])

        let query = Query.parse("终端")
        let options = SearchOptions(sort: .relevance, ascending: false, kind: nil, pinyin: true)
        let base = SearchPresentation(try XCTUnwrap(Searcher.search(query, options: options, in: store)))
        let hits = index.search(query, options: options, sources: [source])
        let merged = base.mergingAppHits(hits, options: options)

        let ids = (0..<merged.count).compactMap { merged.row($0)?.id }
        // Terminal.app (5, exact localized) > Ghostty (6) & NewTerm (7) > regular doc "我的终端笔记.md" (9)
        XCTAssertEqual(ids.first, 5)
        XCTAssertTrue(ids.contains(6))
        XCTAssertTrue(ids.contains(7))
        XCTAssertFalse(ids.contains(8), "Nested inPackage Helper.app must not be indexed")
        let ghosttyRank = try XCTUnwrap(ids.firstIndex(of: 6))
        let newTermRank = try XCTUnwrap(ids.firstIndex(of: 7))
        let docRank = try XCTUnwrap(ids.firstIndex(of: 9))
        XCTAssertLessThan(ghosttyRank, docRank)
        XCTAssertLessThan(newTermRank, docRank)
        XCTAssertEqual(merged.detail(at: ghosttyRank)?.detail, "终端")

        // Pinyin initials ("zd") and full pinyin ("zhongduan") also match Terminal + Ghostty + NewTerm.
        for py in ["zd", "zhongduan"] {
            let pyHits = index.search(Query.parse(py), options: options, sources: [source])
            let pyIDs = Set(pyHits.map(\.entryID))
            XCTAssertTrue(pyIDs.contains(5), "Expected Terminal.app for \(py)")
            XCTAssertTrue(pyIDs.contains(6), "Expected Ghostty.app for \(py)")
            XCTAssertTrue(pyIDs.contains(7), "Expected NewTerm.app for \(py)")
        }
    }

    func testFrecencyPromotesGhosttyAboveTerminalWhenUsedMoreOften() throws {
        let store = makeStore(specs: standardSpecs())
        let source = SearchSource(id: "startup", displayName: "", isOnline: true, store: store)
        let aliases = AppAliasStore(fileURL: nil)
        let index = AppSemanticIndex(aliasStore: aliases, metadataReader: mockMetadata)
        index.rebuildSync(sources: [source])

        let query = Query.parse("终端")
        let options = SearchOptions(sort: .relevance, ascending: false, kind: nil, pinyin: true)
        let base = SearchPresentation(try XCTUnwrap(Searcher.search(query, options: options, in: store)))
        let hits = index.search(query, options: options, sources: [source])
        let merged = base.mergingAppHits(hits, options: options)

        XCTAssertEqual(merged.row(0)?.id, 5) // Terminal.app first initially

        let frecency = FrecencyStore(fileURL: nil)
        for _ in 0..<5 { frecency.record(path: "/Applications/Ghostty.app") }
        let boosted = merged.applyingFrecency(frecency.allBoosts(), options: options)

        XCTAssertEqual(boosted.row(0)?.id, 6, "Frequently opened Ghostty.app should overtake Terminal.app")
        XCTAssertEqual(boosted.row(1)?.id, 5)
    }

    func testMusicBrowserArchiveAndSilentMetadataApps() throws {
        let store = makeStore(specs: standardSpecs())
        let source = SearchSource(id: "startup", displayName: "", isOnline: true, store: store)
        let index = AppSemanticIndex(aliasStore: AppAliasStore(fileURL: nil), metadataReader: mockMetadata)
        index.rebuildSync(sources: [source])
        let options = SearchOptions()

        // Music: Apple Music (10), NeteaseMusic (11), unknown IndieAudio (12)
        let musicIDs = Set(index.search(Query.parse("音乐"), options: options, sources: [source]).map(\.entryID))
        XCTAssertTrue(musicIDs.isSuperset(of: [10, 11, 12]))

        // Localized NeteaseMusic search
        let wyyIDs = Set(index.search(Query.parse("网易云"), options: options, sources: [source]).map(\.entryID))
        XCTAssertTrue(wyyIDs.contains(11))

        // Automatic browser detection via http/https URL schemes
        let browserIDs = Set(index.search(Query.parse("浏览器"), options: options, sources: [source]).map(\.entryID))
        XCTAssertTrue(browserIDs.contains(15))

        // Automatic archive detection via zip/7z/rar doc types
        let archiveIDs = Set(index.search(Query.parse("解压"), options: options, sources: [source]).map(\.entryID))
        XCTAssertTrue(archiveIDs.contains(16))

        // Curated Layer 2 fallback for silent metadata apps
        XCTAssertTrue(index.search(Query.parse("剪贴板"), options: options, sources: [source]).contains { $0.entryID == 13 })
        XCTAssertTrue(index.search(Query.parse("截图"), options: options, sources: [source]).contains { $0.entryID == 14 })
    }

    func testFiltersExclusionsAndSingleASCIILetterGuard() {
        let store = makeStore(specs: standardSpecs())
        let source = SearchSource(id: "startup", displayName: "", isOnline: true, store: store)
        let index = AppSemanticIndex(aliasStore: AppAliasStore(fileURL: nil), metadataReader: mockMetadata)
        index.rebuildSync(sources: [source])

        // Non-app kind filters must suppress app semantic hits.
        var files = SearchOptions()
        files.filter = .files
        XCTAssertTrue(index.search(Query.parse("终端"), options: files, sources: [source]).isEmpty)
        XCTAssertTrue(index.search(Query.parse("终端"), options: SearchOptions(kind: 1), sources: [source]).isEmpty)
        XCTAssertTrue(index.search(Query.parse("终端"), options: SearchOptions(kind: 3), sources: [source]).isEmpty)
        XCTAssertTrue(index.search(Query.parse("folder:终端"), options: SearchOptions(), sources: [source]).isEmpty)
        XCTAssertTrue(index.search(Query.parse("ext:pdf 终端"), options: SearchOptions(), sources: [source]).isEmpty)

        // Negation excludes specific app cleanly.
        let excluded = Set(index.search(Query.parse("终端 !ghostty"), options: SearchOptions(), sources: [source]).map(\.entryID))
        XCTAssertTrue(excluded.contains(5))
        XCTAssertFalse(excluded.contains(6))

        // Multi-word AND combining semantic term + filename.
        let combined = Set(index.search(Query.parse("终端 ghostty"), options: SearchOptions(), sources: [source]).map(\.entryID))
        XCTAssertEqual(combined, [6])

        // Single ASCII letter must not trigger noisy alias hits.
        XCTAssertTrue(index.search(Query.parse("t"), options: SearchOptions(), sources: [source]).isEmpty)
        XCTAssertTrue(index.search(Query.parse("a"), options: SearchOptions(), sources: [source]).isEmpty)
    }

    func testCustomAliasStoreParsingPersistenceAndSearch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AppAliasStore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("app-aliases.json")

        XCTAssertEqual(AppAliasStore.parseAliases("番剧，动漫 追番; \"apple music\""), ["番剧", "动漫", "追番", "apple music"])

        let store = makeStore(specs: standardSpecs())
        let source = SearchSource(id: "startup", displayName: "", isOnline: true, store: store)
        let aliasStore = AppAliasStore(fileURL: fileURL)
        aliasStore.setAliases(["二次元", "追番神器"], bundleID: "com.unknown.kazumi", appName: "Kazumi.app", appPath: "/Applications/Kazumi.app")

        // Verify disk reload preserves entries.
        let reloaded = AppAliasStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.aliases(bundleID: "com.unknown.kazumi", path: "/Applications/Kazumi.app"), ["二次元", "追番神器"])

        let index = AppSemanticIndex(aliasStore: reloaded, metadataReader: mockMetadata)
        index.rebuildSync(sources: [source])

        let hits = index.search(Query.parse("二次元"), options: SearchOptions(), sources: [source])
        XCTAssertEqual(hits.map(\.entryID), [17])
        XCTAssertEqual(hits.first?.detail, "二次元")

        // Pinyin for custom alias ("ecy" -> "二次元").
        let pyHits = index.search(Query.parse("ecy"), options: SearchOptions(), sources: [source])
        XCTAssertEqual(pyHits.map(\.entryID), [17])

        // SettingsModel reads and tracks custom alias entries.
        let settings = SettingsModel(snapshot: false, appAliases: reloaded)
        XCTAssertEqual(settings.appAliasEntries.count, 1)
        XCTAssertEqual(settings.appAliasEntries.first?.appName, "Kazumi")

        // Clearing aliases removes custom alias match cleanly.
        reloaded.setAliases([], bundleID: "com.unknown.kazumi", appName: "Kazumi", appPath: "/Applications/Kazumi.app")
        index.rebuildSync(sources: [source])
        XCTAssertTrue(index.search(Query.parse("二次元"), options: SearchOptions(), sources: [source]).isEmpty)
        XCTAssertTrue(settings.appAliasEntries.isEmpty)
    }

    func testRealBundleMetadataExtractionIfInstalled() {
        let ghosttyPath = "/Applications/Ghostty.app"
        guard FileManager.default.fileExists(atPath: ghosttyPath) else { return }
        let meta = AppSemanticIndex.readBundleMetadata(atPath: ghosttyPath)
        let terms = AppSemanticIndex.buildTerms(stem: "Ghostty", metadata: meta, userAliases: [])
        XCTAssertTrue(terms.contains { $0.folded == "终端" })
        XCTAssertTrue(terms.contains { $0.folded == "terminal" })
    }

    func testNoFalsePositivesForSSHProxyAndCodeEditors() {
        // Shadowrocket declares ssh:// URL scheme; VS Code and Xcode declare Shell Script doc types.
        let shadowrocket = AppBundleMetadata(bundleID: "com.liguangming.Shadowrocket", localizedNames: ["Shadowrocket"], keywords: [], category: nil, docTypeNames: [], docTypeExtensions: [], urlSchemes: ["ssh"])
        let vscode = AppBundleMetadata(bundleID: "com.microsoft.VSCode", localizedNames: ["Visual Studio Code"], keywords: [], category: "public.app-category.developer-tools", docTypeNames: ["Shell script", "Powershell script"], docTypeExtensions: ["sh", "zsh", "py", "ts"], urlSchemes: [])
        let chatgpt = AppBundleMetadata(bundleID: "com.openai.chat", localizedNames: ["ChatGPT"], keywords: [], category: nil, docTypeNames: [], docTypeExtensions: [], urlSchemes: ["http", "https"])

        let srTerms = Set(AppSemanticIndex.buildTerms(stem: "Shadowrocket", metadata: shadowrocket, userAliases: []).map(\.folded))
        let vscodeTerms = Set(AppSemanticIndex.buildTerms(stem: "Visual Studio Code", metadata: vscode, userAliases: []).map(\.folded))
        let chatgptTerms = Set(AppSemanticIndex.buildTerms(stem: "ChatGPT", metadata: chatgpt, userAliases: []).map(\.folded))

        XCTAssertFalse(srTerms.contains("终端"))
        XCTAssertFalse(srTerms.contains("terminal"))
        XCTAssertFalse(vscodeTerms.contains("终端"))
        XCTAssertFalse(vscodeTerms.contains("terminal"))
        XCTAssertFalse(chatgptTerms.contains("浏览器"))
    }

    func testSemanticFiltersUseCorePredicatesAndTrackReplacementStore() throws {
        func source(_ parent: String) -> SearchSource {
            let store = makeStore(root: "/Applications", specs: [
                EntrySpec(name: "", parent: 0, kind: 1, flags: SiftFlag.dir, depth: 0, mtime: 1),
                EntrySpec(name: parent, parent: 0, kind: 1, flags: SiftFlag.dir, depth: 1, mtime: 1),
                EntrySpec(name: "终端.app", parent: 1, kind: 2, flags: SiftFlag.dir | SiftFlag.package, depth: 2, mtime: 1)
            ])
            return SearchSource(id: "startup", displayName: "", isOnline: true, store: store)
        }
        let index = AppSemanticIndex(aliasStore: AppAliasStore(fileURL: nil)) { _ in
            AppBundleMetadata(bundleID: "test.shell", localizedNames: ["SuperShell"], keywords: [], category: nil,
                              docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        }
        let first = source("Utilities"), second = source("Other")
        func hits(_ source: SearchSource, _ filters: String) -> [UInt32] {
            index.search(.parse("supershell " + filters), options: .init(), sources: [source]).map(\.entryID)
        }
        index.rebuildSync(sources: [first])
        XCTAssertEqual(hits(first, "parent:Utilities"), [2])
        for filter in ["parent:Util", "parent:Utilities", "len:6", "len:10", "!Utilities", "!Applications",
                       "parent:Other|len:10", "!parent:Utilities", "Utilities/", "Other/", "*.app", "!len:6"] {
            let core = try XCTUnwrap(Searcher.search(.parse("终端 " + filter), in: first.store))
            XCTAssertEqual(hits(first, filter), core.items, filter)
        }
        XCTAssertTrue(hits(second, "").isEmpty)
        index.rebuildSync(sources: [second])
        XCTAssertTrue(hits(second, "parent:Utilities").isEmpty)
        XCTAssertEqual(hits(second, "parent:Other"), [2])
    }

    func testSemanticPromotionAcrossRankingBoundaries() throws {
        let doc = EntrySpec(name: "aa.md", parent: 0, kind: 3, flags: 0, depth: 1, mtime: 1)
        let app = EntrySpec(name: "VeryLongUnrelatedFileWithaaSuffix.app", parent: 0, kind: 2,
                            flags: SiftFlag.package | SiftFlag.dir, depth: 1, mtime: 1)
        for count in [2_000, 2_001, 200_000, 200_001] {
            let store = makeStore(specs: [standardSpecs()[0], app] + Array(repeating: doc, count: count - 1))
            let base = try XCTUnwrap(Searcher.search(.parse("aa"), in: store))
            let hit = SupplementaryHit(sourceID: "startup", entryID: 1, detail: "AA", relevance: 1140)
            let merged = SearchPresentation(base).mergingAppHits([hit, hit], options: .init())
            XCTAssertEqual(merged.count, count)
            XCTAssertEqual(merged.sortedCount, base.sortedCount)
            XCTAssertEqual(merged.row(0)?.id, 1)
            XCTAssertEqual(merged.index(sourceID: "startup", store: store, id: 1, path: ""), 0)
            XCTAssertEqual(merged.detail(at: 0)?.detail, "AA")
            XCTAssertEqual((1..<count).compactMap { merged.row($0)?.id }, base.items.filter { $0 != 1 })
        }
    }

    func testSemanticMergePreservesSourceIdentityAndMixedScores() throws {
        let sources = ["left", "right"].map { SearchSource(id: $0, displayName: "", isOnline: true, store: makeStore(specs: standardSpecs())) }
        let base = try XCTUnwrap(MultiSearcher.search(.parse("ghostty"), in: sources))
        let hits = [SupplementaryHit(sourceID: "right", entryID: 6, detail: "winner", relevance: 1600),
                    SupplementaryHit(sourceID: "left", entryID: 5, detail: "new", relevance: 1450),
                    SupplementaryHit(sourceID: "left", entryID: 7, detail: "stale", sourceVersion: 999, relevance: 2000)]
        let merged = SearchPresentation(base).mergingAppHits(hits, options: .init())
        XCTAssertEqual(merged.count, 3)
        let topic = AdditionalSearchItem(id: "x", title: "test", detail: "", location: "", modified: Date(),
                                         icon: NSImage(), relevance: 1500, actions: [])
        let mixed = merged.including([topic], options: .init())
        XCTAssertEqual(mixed.row(0)?.source.id, "right")
        XCTAssertEqual(mixed.additional(at: 1)?.id, "x")
        XCTAssertEqual(mixed.row(2)?.id, 5)
        XCTAssertEqual(mixed.index(sourceID: "left", store: sources[0].store, id: 6, path: ""), 3)
        XCTAssertEqual(mixed.row(3)?.source.id, "left")
        XCTAssertFalse(merged.sameRows(as: SearchPresentation(base)))
    }

    func testUnrelatedStoreVersionBumpDoesNotDropAppsOrFireOnChange() {
        let store = makeStore(specs: standardSpecs())
        let source = SearchSource(id: "startup", displayName: "", isOnline: true, store: store)
        let index = AppSemanticIndex(aliasStore: AppAliasStore(fileURL: nil), metadataReader: mockMetadata)

        var onChangeCount = 0
        index.onChange = { onChangeCount += 1 }
        index.rebuildSync(sources: [source])
        XCTAssertEqual(onChangeCount, 1)

        // Simulate unrelated FSEvents file edit bumping store.version without touching any .app.
        store.write { store.version += 1 }

        // Searching before rebuild must still immediately find Terminal (5) and Ghostty (6) with zero flicker.
        let hits = index.search(Query.parse("终端"), options: SearchOptions(), sources: [source])
        XCTAssertTrue(Set(hits.map(\.entryID)).isSuperset(of: [5, 6]))

        // Rebuilding with unchanged apps must NOT trigger another onChange refresh.
        index.rebuildSync(sources: [source])
        XCTAssertEqual(onChangeCount, 1)
    }

    func testMetadataCacheRemainsWarmAcrossUnchangedSourcesAndRefreshesReplacedStore() {
        let startupStore1 = makeStore(root: "/Applications", specs: [
            EntrySpec(name: "", parent: 0, kind: 1, flags: SiftFlag.dir, depth: 0, mtime: 10),
            EntrySpec(name: "Terminal.app", parent: 0, kind: 2, flags: SiftFlag.dir | SiftFlag.package, depth: 1, mtime: 10)
        ])
        let startupStore2 = makeStore(root: "/Applications", specs: [
            EntrySpec(name: "", parent: 0, kind: 1, flags: SiftFlag.dir, depth: 0, mtime: 10),
            EntrySpec(name: "Terminal.app", parent: 0, kind: 2, flags: SiftFlag.dir | SiftFlag.package, depth: 1, mtime: 10)
        ])
        let externalStore = makeStore(root: "/Volumes/Drive", specs: [
            EntrySpec(name: "", parent: 0, kind: 1, flags: SiftFlag.dir, depth: 0, mtime: 20),
            EntrySpec(name: "External.app", parent: 0, kind: 2, flags: SiftFlag.dir | SiftFlag.package, depth: 1, mtime: 20)
        ])
        let startup1 = SearchSource(id: "startup", displayName: "", isOnline: true, store: startupStore1)
        let startup2 = SearchSource(id: "startup", displayName: "", isOnline: true, store: startupStore2)
        let external = SearchSource(id: "external", displayName: "Drive", isOnline: true, store: externalStore)

        var readsByPath: [String: Int] = [:]
        let index = AppSemanticIndex(aliasStore: AppAliasStore(fileURL: nil)) { path in
            readsByPath[path, default: 0] += 1
            return AppBundleMetadata(bundleID: "test.\(readsByPath[path, default: 0])", localizedNames: ["Alias\(readsByPath[path, default: 0])"], keywords: [], category: nil, docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        }

        index.rebuildSync(sources: [startup1])
        XCTAssertEqual(readsByPath["/Applications/Terminal.app"], 1)

        // Mounting an external drive must not invalidate cached metadata for the unchanged startup store.
        index.rebuildSync(sources: [startup1, external])
        XCTAssertEqual(readsByPath["/Applications/Terminal.app"], 1)
        XCTAssertEqual(readsByPath["/Volumes/Drive/External.app"], 1)

        // Unmounting the external drive must also keep startup metadata cached.
        index.rebuildSync(sources: [startup1])
        XCTAssertEqual(readsByPath["/Applications/Terminal.app"], 1)

        // Replacing the startup store itself must refresh metadata even with identical path and mtime.
        index.rebuildSync(sources: [startup2])
        XCTAssertEqual(readsByPath["/Applications/Terminal.app"], 2)
        XCTAssertEqual(index.search(.parse("alias2"), options: .init(), sources: [startup2]).map(\.entryID), [1])
    }

    func testPredicateAbortAndTrailingSlashPathsMatchCoreWithoutInvertingNegations() throws {
        let store = makeStore(root: "/Applications", specs: [
            EntrySpec(name: "", parent: 0, kind: 1, flags: SiftFlag.dir, depth: 0, mtime: 1),
            EntrySpec(name: "Utilities", parent: 0, kind: 1, flags: SiftFlag.dir, depth: 1, mtime: 1),
            EntrySpec(name: "Terminal.app", parent: 1, kind: 2, flags: SiftFlag.dir | SiftFlag.package, depth: 2, mtime: 1)
        ])
        let source = SearchSource(id: "startup", displayName: "", isOnline: true, store: store)
        let index = AppSemanticIndex(aliasStore: AppAliasStore(fileURL: nil)) { _ in
            AppBundleMetadata(bundleID: "com.apple.Terminal", localizedNames: ["SuperShell"], keywords: [], category: nil, docTypeNames: [], docTypeExtensions: [], urlSchemes: [])
        }
        index.rebuildSync(sources: [source])

        // Trailing-slash path filters must still match core results without building full descendant masks.
        for pathFilter in ["Utilities/", "/Applications/Utilities/", "/Applications/", "Other/"] {
            let core = try XCTUnwrap(Searcher.search(.parse("Terminal " + pathFilter), in: store))
            let semantic = index.search(.parse("supershell " + pathFilter), options: .init(), sources: [source]).map(\.entryID)
            XCTAssertEqual(semantic, core.items, pathFilter)
        }

        // Cancellation during predicate evaluation must abort instead of inverting a negated clause into a match.
        var checks = 0
        let cancelledHits = index.search(.parse("supershell !Other"), options: .init(), sources: [source], isCancelled: {
            checks += 1
            return checks >= 2
        })
        XCTAssertTrue(cancelledHits.isEmpty)

        // withEntryPredicates itself must surface nil on cancellation.
        let atoms = Query.parse("!Other").clauses.flatMap(\.alternatives)
        let abortedResult = Searcher.withEntryPredicates(atoms, options: .init(), in: store, isCancelled: { true }) { matches in
            matches(0, 2)
        }
        XCTAssertNil(abortedResult)
    }
}
