import XCTest
import AppKit
import Quartz
@testable import MacEverythingApp
import MacEverythingCore

final class BugFixUITests: XCTestCase {
    private func key(_ code: UInt16, characters: String = "", flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private func makeFixture() throws -> (URL, IndexStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingBugFixUI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["alpha.txt", "beta.txt"] {
            try Data(name.utf8).write(to: root.appendingPathComponent(name))
        }
        let config = IndexConfig(rootPath: root.path)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config, threads: 2).run()), config: config)
        return (root, store)
    }

    func testQuickLookCmdYClosesWithSpaceForwardsCmdCAndChecksFileExistence() throws {
        let (root, store) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let panel = SearchPanel(snapshot: true)
        defer {
            panel.searchController.quickLook.close()
            QLPreviewPanel.shared().close()
            panel.close()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            QLPreviewPanel.shared().orderOut(nil)
        }
        let controller = panel.searchController
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        controller.pasteboard = pasteboard
        try controller.prepareSnapshot(state: "results", query: "txt", options: .init(sort: .name, ascending: true), store: store, selection: 0)
        panel.makeKeyAndOrderFront(nil)
        controller.quickLook.close()

        // Input mode (browsingResults == false): open via Cmd+Y, then dismiss via Space.
        XCTAssertFalse(controller.browsingResults)
        XCTAssertTrue(controller.handleKey(key(16, characters: "y", flags: .command)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertTrue(controller.quickLook.isVisible)

        // Cmd+C while Quick Look is open copies the selected file.
        XCTAssertTrue(controller.quickLook.previewPanel(nil, handle: key(8, characters: "c", flags: .command)))
        let copied = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
        XCTAssertEqual(copied?.first?.lastPathComponent, "alpha.txt")

        // Space closes Quick Look even when browsingResults is still false.
        XCTAssertTrue(controller.quickLook.previewPanel(nil, handle: key(49, characters: " ")))
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        XCTAssertFalse(controller.quickLook.isVisible)

        // Deleted file is filtered out before Quick Look opens.
        try FileManager.default.removeItem(at: root.appendingPathComponent("alpha.txt"))
        XCTAssertTrue(controller.quickLook.selectedURLs?().isEmpty == true)
        XCTAssertTrue(controller.handleKey(key(16, characters: "y", flags: .command)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertFalse(controller.quickLook.isVisible)
    }

    func testAITopicSearchStripsFileSyntaxAndAppliesModifiedFilter() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingBugFixTopics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let url = root.appendingPathComponent("index.sqlite")
        let index = try AITopicIndex(url: url)
        let now = Date().timeIntervalSince1970
        let old = now - 400 * 86_400
        try index.upsert(.init(id: "t-today", provider: .claude, title: "架构方案讨论", modified: now))
        try index.upsert(.init(id: "t-old", provider: .claude, title: "去年的方案归档", modified: old))
        try index.upsert(.init(id: "t-bug", provider: .codex, title: "fix login bug", modified: now))

        let manager = AITopicManager(url: url, locations: .init(home: root), detectProviders: { Set(AITopicProvider.allCases) })
        manager.installSnapshot(url: url)
        defer { manager.stop() }
        let provider = AITopicSearchProvider(manager: manager)

        let todayPlan = try provider.prepareSearch(Query.parse("dm:today 方案"), isCancelled: { false })()
        XCTAssertEqual(todayPlan.map(\.title), ["架构方案讨论"])

        let negated = try provider.prepareSearch(Query.parse("!node_modules bug"), isCancelled: { false })()
        XCTAssertEqual(negated.map(\.title), ["fix login bug"])

        let fileOnly = try provider.prepareSearch(Query.parse("ext:pdf"), isCancelled: { false })()
        XCTAssertTrue(fileOnly.isEmpty)

        let onlyDate = try provider.prepareSearch(Query.parse("dm:today"), isCancelled: { false })()
        XCTAssertEqual(Set(onlyDate.map(\.title)), Set(["架构方案讨论", "fix login bug"]))
    }

    func testSettingsModelPermissionSyncOnRebuild() {
        _ = NSApplication.shared
        let model = SettingsModel(snapshot: true)
        var callbackCount = 0
        model.onPermissionChange = { _ in
            callbackCount += 1
            return true
        }
        model.rebuild()
        XCTAssertEqual(callbackCount, 1)
    }
}
