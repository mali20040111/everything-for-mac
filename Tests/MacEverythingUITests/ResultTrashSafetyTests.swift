import AppKit
import MacEverythingCore
import XCTest
@testable import MacEverythingApp

/// Hidden panel, synthetic files and an injected recorder; never recycle any file.
final class ResultTrashSafetyTests: XCTestCase {
    private func fixture(_ run: (SearchPanel, SearchViewController, IndexStore, URL, () -> [[URL]]) throws -> Void) throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trash-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["probe-a.txt", "probe-b.txt", "probe-c.txt"] {
            try Data(name.utf8).write(to: root.appendingPathComponent(name))
        }
        let config = IndexConfig(rootPath: root.path, indexSystemDirs: true)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config, threads: 1).run()), config: config)
        store.write { store.buildHash() }
        let panel = SearchPanel(snapshot: true), controller = panel.searchController
        defer { panel.close() }
        var calls: [[URL]] = []
        controller.recycleItems = { urls, _ in calls.append(urls) }
        try controller.prepareSnapshot(state: "results", query: "probe-", options: .init(sort: .name, ascending: true), store: store, selection: 0)
        XCTAssertEqual(controller.results.selectedItem?.name, "probe-a.txt")
        try run(panel, controller, store, root, { calls })
    }

    private func commandDelete(_ panel: SearchPanel) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                         windowNumber: panel.windowNumber, context: nil, characters: "\u{7f}",
                         charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
    }

    private func trashMenu(_ controller: SearchViewController, clickedRow: Int? = nil) throws -> NSMenuItem {
        controller.view.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(controller.results.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        let rect = table.rect(ofRow: clickedRow ?? controller.results.selectedRow)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown,
            location: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), modifierFlags: [],
            timestamp: 0, windowNumber: table.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 0))
        let menu = try XCTUnwrap(table.menu(for: click))
        return try XCTUnwrap(menu.items.first { $0.tag == 7 })
    }

    private func invoke(_ menu: NSMenuItem) throws {
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(menu.action), to: menu.target, from: menu))
    }

    func testCommandDeleteInEditorReturnsToNativeTextEditingEvenAfterNavigatingRows() throws {
        try fixture { panel, controller, _, _, calls in
            controller.searchField.focus()
            XCTAssertTrue(panel.firstResponder === controller.searchField.editor)
            controller.results.onPointerSelection?()  // A previous browse must not override actual focus.
            XCTAssertTrue(controller.browsingResults)
            for range in [NSRange(location: 3, length: 0), NSRange(location: 0, length: 3)] {
                controller.searchField.editor.setSelectedRange(range)
                XCTAssertFalse(controller.handleKey(self.commandDelete(panel)))
            }
            XCTAssertTrue(calls().isEmpty)
        }
    }

    func testCommandDeleteOutsideTextEditingKeepsResultAction() throws {
        try fixture { panel, controller, _, root, calls in
            XCTAssertTrue(panel.makeFirstResponder(nil))
            XCTAssertTrue(controller.handleKey(self.commandDelete(panel)))
            XCTAssertEqual(calls(), [[root.appendingPathComponent("probe-a.txt")]])
        }
    }

    func testCommandDeleteTrashesWhenBrowsingAndYieldsWhileTypingOrAfterEditorInteraction() throws {
        try fixture { panel, controller, _, root, calls in
            controller.searchField.focus()
            XCTAssertFalse(controller.browsingResults)
            // Typing in search box (not browsing): Cmd+Delete belongs to text editing.
            XCTAssertFalse(controller.handleKey(self.commandDelete(panel)))
            XCTAssertTrue(calls().isEmpty)

            // Navigating results enters browsing mode and parks the caret at the end: Cmd+Delete trashes selection.
            let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: panel.windowNumber, context: nil, characters: "",
                                        charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125)!
            XCTAssertTrue(controller.handleKey(down))
            XCTAssertTrue(controller.browsingResults)
            XCTAssertTrue(controller.handleKey(self.commandDelete(panel)))
            XCTAssertEqual(calls(), [[root.appendingPathComponent("probe-b.txt")]])

            // Clicking back into the editor exits browsing mode: Cmd+Delete returns to text editing.
            controller.searchField.onEditorInteraction?()
            XCTAssertFalse(controller.browsingResults)
            XCTAssertFalse(controller.handleKey(self.commandDelete(panel)))
            XCTAssertEqual(calls().count, 1)
        }
    }

    func testMenuUsesOriginalSelectionIncludingMultiSelection() throws {
        try fixture { _, controller, _, root, calls in
            controller.results.select(1, extendingSelection: true)
            let menu = try self.trashMenu(controller)
            controller.results.select(2)
            try self.invoke(menu)
            XCTAssertEqual(calls(), [["probe-a.txt", "probe-b.txt"].map(root.appendingPathComponent)])
        }
    }

    func testMissingRowInvalidatesWholeMenuActionRatherThanTrashingFallbackSelection() throws {
        try fixture { _, controller, store, _, calls in
            controller.results.select(1, extendingSelection: true)
            let menu = try self.trashMenu(controller)
            let different = try XCTUnwrap(Searcher.search(Query.parse("probe-c"), options: .init(), in: store))
            controller.present(different)
            try self.invoke(menu)
            XCTAssertTrue(calls().isEmpty)
        }
    }

    func testRightClickOnUnselectedRowBindsClickedRowNotOldOrFutureSelection() throws {
        try fixture { _, controller, _, root, calls in
            let menu = try self.trashMenu(controller, clickedRow: 1)
            XCTAssertEqual(controller.results.selectedRow, 1)
            controller.results.select(2)
            try self.invoke(menu)
            XCTAssertEqual(calls(), [[root.appendingPathComponent("probe-b.txt")]])
        }
    }

    func testRebuiltIndexWithSameRowAndPathDoesNotAuthorizeOldMenu() throws {
        try fixture { _, controller, _, root, calls in
            let menu = try self.trashMenu(controller)
            let config = IndexConfig(rootPath: root.path, indexSystemDirs: true)
            let rebuilt = IndexStore(scan: try XCTUnwrap(Scanner(config: config, threads: 1).run()), config: config)
            let result = try XCTUnwrap(Searcher.search(Query.parse("probe-"), options: .init(sort: .name, ascending: true), in: rebuilt))
            controller.present(result)
            XCTAssertEqual(controller.results.selectedItem?.name, "probe-a.txt")
            try self.invoke(menu)
            XCTAssertTrue(calls().isEmpty)
        }
    }

    func testReplacementAtOriginalPathIsNotOriginalFile() throws {
        try fixture { _, controller, _, root, calls in
            let menu = try self.trashMenu(controller)
            let original = root.appendingPathComponent("probe-a.txt")
            try FileManager.default.moveItem(at: original, to: root.appendingPathComponent("held-original"))
            try Data("new file".utf8).write(to: original)
            try self.invoke(menu)
            XCTAssertTrue(calls().isEmpty)
        }
    }
}

extension ResultTrashSafetyTests {
    func testCommandDeleteConsumesPendingSearchWithoutRecyclingStaleSelection() throws {
        try fixture { panel, controller, store, _, calls in
            controller.additionalSources = { [SearchSource(id: "startup", displayName: "", isOnline: true, store: store)] }
            controller.searchField.focus()
            controller.searchField.text = "probe-c"
            controller.startSearch()
            let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: panel.windowNumber, context: nil, characters: "",
                                        charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125)!
            XCTAssertTrue(controller.handleKey(down))
            XCTAssertTrue(controller.handleKey(self.commandDelete(panel)))
            XCTAssertTrue(calls().isEmpty)
        }
    }
    func testFileURLInSearchFieldAllowsContextTrashOfTheShownFile() throws {
        try fixture { _, controller, store, root, calls in
            try controller.prepareSnapshot(state: "results", query: root.absoluteString, options: .init(sort: .name, ascending: true), store: store, selection: 0)
            XCTAssertEqual(controller.results.selectedItem?.name, "probe-a.txt")
            let menu = try self.trashMenu(controller)
            XCTAssertTrue(menu.isEnabled)
            try self.invoke(menu)
            XCTAssertEqual(calls(), [[root.appendingPathComponent("probe-a.txt")]])
        }
    }
    func testIdenticalRawTextDoesNotReusePresentationOfADifferentParsedSearch() {
        let options = SearchOptions()
        let asPath = Query.parse("/alpha beta", pathExists: { _ in true })
        let asTerms = Query.parse("/alpha beta", pathExists: { _ in false })
        let shown = SearchPresentation(query: asPath, options: options, additionalOnly: false)
        XCTAssertEqual(asPath.raw, asTerms.raw)
        XCTAssertTrue(shown.matchesSearch(query: asPath, options: options, additionalOnly: false))
        XCTAssertFalse(shown.matchesSearch(query: asTerms, options: options, additionalOnly: false))
    }

    func testMenuAndKeyboardRejectNewInputBeforeItsResultsExist() throws {
        try fixture { panel, controller, _, _, calls in
            let originalMenu = try self.trashMenu(controller)
            controller.searchField.text = "totally different"
            XCTAssertFalse(try self.trashMenu(controller).isEnabled)
            try self.invoke(originalMenu)
            XCTAssertTrue(panel.makeFirstResponder(nil))
            XCTAssertTrue(controller.handleKey(self.commandDelete(panel)))
            XCTAssertTrue(calls().isEmpty)
        }
    }

    func testCommandDeleteWhileScrollDefersNewRowsThenWorksForFinalSelection() throws {
        try fixture { panel, controller, store, root, calls in
            let scroll = try XCTUnwrap(controller.results.subviews.compactMap { $0 as? NSScrollView }.first)
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            controller.searchField.text = "probe-c"
            let updated = try XCTUnwrap(Searcher.search(Query.parse("probe-c"),
                options: controller.filters.options, in: store))
            controller.results.refresh(updated)
            XCTAssertTrue(controller.results.hasDeferredContentChange)
            XCTAssertEqual(controller.results.selectedItem?.name, "probe-a.txt")
            XCTAssertTrue(panel.makeFirstResponder(nil))
            XCTAssertTrue(controller.handleKey(self.commandDelete(panel)))
            XCTAssertTrue(calls().isEmpty)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            XCTAssertFalse(controller.results.hasDeferredContentChange)
            XCTAssertEqual(controller.results.selectedItem?.name, "probe-c.txt")
            XCTAssertTrue(controller.handleKey(self.commandDelete(panel)))
            XCTAssertEqual(calls(), [[root.appendingPathComponent("probe-c.txt")]])
        }
    }

    func testRelativeSpacedPathAndTermsAreCheckedUsingTheSameParserRule() {
        let text = "nested/notes final.txt"
        let asPath = Query.parse(text, pathExists: { _ in true })
        let asTerms = Query.parse(text, pathExists: { _ in false })
        XCTAssertTrue(Query.mayBeSpacedPath(text))
        XCTAssertFalse(Query.mayBeSpacedPath("notes final.txt"))
        XCTAssertNotEqual(asPath.clauses, asTerms.clauses)
    }

    func testDanglingSymlinkRecyclesOnlyTheNamedDirectoryEntry() throws {
        try fixture { _, controller, _, root, calls in
            let link = root.appendingPathComponent("probe-a.txt"), absent = root.appendingPathComponent("absent")
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: absent)
            let menu = try self.trashMenu(controller)
            XCTAssertTrue(menu.isEnabled)
            try self.invoke(menu)
            XCTAssertEqual(calls(), [[link]])
            XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))
        }
    }

}
