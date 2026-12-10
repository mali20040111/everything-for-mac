import AppKit
import XCTest
import MacEverythingCore
@testable import MacEverythingApp

final class DailySearchActionsTests: XCTestCase {
    func testRecentQueriesAreLocalBoundedAndClearable() throws {
        _ = NSApplication.shared
        let suite = "MacEverythingRecent-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recent = RecentQueries(defaults: defaults)
        recent.add("  first  ")
        for number in 0..<11 { recent.add("query \(number)") }
        XCTAssertEqual(recent.entries.count, 10)
        XCTAssertFalse(recent.entries.contains("first"))
        recent.add("query 5")
        XCTAssertEqual(recent.entries.first, "query 5")
        XCTAssertEqual(recent.entries.filter { $0 == "query 5" }.count, 1)
        recent.add("   ")
        XCTAssertEqual(recent.entries.count, 10)
        recent.clear()
        XCTAssertTrue(recent.entries.isEmpty)

        let controller = SearchViewController(snapshot: false, preferences: defaults)
        _ = controller.view
        controller.searchField.text = "  report  "
        controller.searchField.clearText()
        XCTAssertEqual(recent.entries, ["report"])
        XCTAssertTrue(controller.searchField.hasRecentQueries)
        let snapshotController = SearchViewController(snapshot: true, preferences: defaults)
        _ = snapshotController.view
        XCTAssertFalse(snapshotController.searchField.hasRecentQueries)
        XCTAssertEqual(controller.searchField.text, "")
        let menu = controller.recentMenu()
        let reuse = try XCTUnwrap(menu.items.first { $0.representedObject as? String == "report" })
        XCTAssertEqual(reuse.title, "report")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(reuse.action), to: reuse.target, from: reuse))
        XCTAssertEqual(controller.searchField.text, "report")
        let clear = try XCTUnwrap(menu.items.last)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(clear.action), to: clear.target, from: clear))
        XCTAssertTrue(recent.entries.isEmpty)
        XCTAssertTrue(controller.searchField.hasRecentQueries, "Saved searches remain available after clearing history")
    }

    func testPreviewIsCreatedOnFirstUseAndReusedWhenReopened() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("example".utf8).write(to: root.appendingPathComponent("sample.txt"))
        let config = IndexConfig(rootPath: root.path)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config).run()), config: config)
        let controller = SearchViewController(snapshot: true)
        try controller.prepareSnapshot(state: "results", query: "sample.txt", options: .init(), store: store, selection: 0)
        func panes() -> [PreviewPane] { controller.view.subviews.compactMap { $0 as? PreviewPane } }
        XCTAssertTrue(panes().isEmpty)
        controller.setPreviewPaneVisible(true)
        controller.viewDidLayout()
        let pane = try XCTUnwrap(panes().first)
        XCTAssertFalse(pane.isHidden)
        controller.setPreviewPaneVisible(false)
        controller.viewDidLayout()
        XCTAssertTrue(pane.isHidden)
        controller.setPreviewPaneVisible(true)
        controller.viewDidLayout()
        XCTAssertEqual(panes().count, 1)
        XCTAssertTrue(panes().first === pane)
        XCTAssertFalse(pane.isHidden)
    }

    func testFolderContextActionScopesTheNextSearch() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingFolderAction-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("my folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: folder.appendingPathComponent("report.txt"))
        let config = IndexConfig(rootPath: root.path, indexSystemDirs: true)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config, threads: 1).run()), config: config)
        let controller = SearchViewController(snapshot: true)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Theme.panelSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentViewController = controller
        defer { window.close() }
        try controller.prepareSnapshot(state: "results", query: "my folder", options: .init(), store: store, selection: 0)
        let menu = try XCTUnwrap(controller.results.onContextMenu?(0))
        let action = try XCTUnwrap(menu.items.first { $0.title == L10n.text("ctx.searchInFolder") })
        XCTAssertTrue(action.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: action.target, from: action))
        XCTAssertEqual(controller.searchField.text, "path:\"\(folder.path)/\"")
    }

    func testPreviewPaneMetadataSpacingCopyPathAndEscape() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingPreviewUI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("magnet_citeseer_underfitting_comparison.png")
        try Data("fake".utf8).write(to: file)
        let config = IndexConfig(rootPath: root.path, indexSystemDirs: true)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config, threads: 1).run()), config: config)
        let controller = SearchViewController(snapshot: true)
        let pb = NSPasteboard(name: NSPasteboard.Name("MacEverythingPreviewCopyTest-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        controller.pasteboard = pb
        var hiddenCount = 0
        controller.hidePanel = { hiddenCount += 1 }
        try controller.prepareSnapshot(state: "results", query: "magnet_citeseer", options: .init(), store: store, selection: 0)
        controller.setPreviewPaneVisible(true)
        controller.view.frame = NSRect(x: 0, y: 0, width: 1080, height: 620)
        controller.viewDidLayout()
        let pane = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? PreviewPane }.first)
        pane.layoutSubtreeIfNeeded()

        // Verify comfortable vertical spacing between title, subtitle, and path rows.
        let labels = pane.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minY < $1.frame.minY }
        XCTAssertEqual(labels.count, 3)
        XCTAssertGreaterThanOrEqual(labels[1].frame.minY - labels[0].frame.maxY, 5)
        XCTAssertGreaterThanOrEqual(labels[2].frame.minY - labels[1].frame.maxY, 5)

        // Verify FooterBar copy-path action copies full file path and no visible KeyHint label truncates.
        controller.footer.layoutSubtreeIfNeeded()
        for subview in controller.footer.subviews where !subview.isHidden {
            for label in subview.subviews.compactMap({ $0 as? NSTextField }) where !label.stringValue.isEmpty {
                XCTAssertGreaterThanOrEqual(label.frame.width, ceil(label.fittingSize.width), "Truncated footer label: \(label.stringValue)")
            }
        }
        controller.footer.onCopyPath?()
        XCTAssertEqual(pb.string(forType: .string), file.path)

        // Verify PreviewPane Escape routes cleanly to panel hide (Scheme A).
        pane.cancelOperation(nil)
        XCTAssertEqual(hiddenCount, 1)
    }
}
