import AppKit
import XCTest
@testable import MacEverythingApp

/// No panel is shown, no system clipboard or search index is used.
final class SearchFieldInteractionTests: XCTestCase {
    private final class EditorProvider: NSObject, NSWindowDelegate {
        let field = SearchField(frame: NSRect(x: 0, y: 0, width: 640, height: 50))
        func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
            (client as? NSTextField) === field.input ? field.editor : nil
        }
    }

    private func withField(_ body: (SearchField) throws -> Void) rethrows {
        _ = NSApplication.shared
        let provider = EditorProvider()
        let field = provider.field
        let panel = NSPanel(contentRect: field.frame, styleMask: .titled, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = field
        panel.delegate = provider
        defer { panel.delegate = nil; panel.close() }
        try withExtendedLifetime(provider) {
            field.layoutSubtreeIfNeeded()
            field.focus()
            try body(field)
        }
    }

    func testSuggestionDoesNotAppendInsideQueryOrOverASelection() {
        withField { field in
            field.text = "📁报告"
            field.focus()
            XCTAssertTrue(field.input.currentEditor() === field.editor)
            let length = field.editor.string.utf16.count
            for selection in [NSRange(location: 2, length: 0), NSRange(location: 2, length: length - 2)] {
                field.editor.setSelectedRange(selection)
                field.ghostSuffix = ".pdf"
                XCTAssertFalse(field.acceptGhostSuggestion())
                XCTAssertEqual(field.text, "📁报告")
                XCTAssertEqual(field.editor.selectedRange(), selection)
            }
            field.editor.setSelectedRange(NSRange(location: length, length: 0))
            XCTAssertTrue(field.acceptGhostSuggestion())
            XCTAssertEqual(field.text, "📁报告.pdf")
            XCTAssertEqual(field.editor.selectedRange(), NSRange(location: field.text.utf16.count, length: 0))
            XCTAssertFalse(field.acceptGhostSuggestion())
        }
    }

    func testSuggestionCannotCommitAnInputMethodCompositionOrAnInactiveField() {
        withField { field in
            field.text = "re"
            field.focus()
            field.editor.setMarkedText("候", selectedRange: NSRange(location: 1, length: 0),
                                       replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(field.editor.hasMarkedText())
            field.ghostSuffix = "port"
            XCTAssertFalse(field.acceptGhostSuggestion())
            XCTAssertTrue(field.editor.hasMarkedText())
            field.editor.unmarkText()
            field.window?.makeFirstResponder(nil)
            field.ghostSuffix = "port"
            XCTAssertFalse(field.acceptGhostSuggestion())
        }
    }

    func testSuggestionThatCannotFitIsNotConsumed() {
        withField { field in
            field.text = "re"
            field.focus()
            field.window?.setContentSize(NSSize(width: 120, height: 50))
            field.layoutSubtreeIfNeeded()
            field.ghostSuffix = "port"
            XCTAssertFalse(field.acceptGhostSuggestion())
            XCTAssertEqual(field.text, "re")
        }
    }

    func testClearButtonHasLocalizedMeaningOnlyWhileActionable() throws {
        try withField { field in
            let clear = try XCTUnwrap(field.subviews.compactMap { $0 as? NSButton }
                .first { $0.action == #selector(SearchField.clearText) })
            let previous = L10n.snapshotChinese
            defer { L10n.snapshotChinese = previous }
            for (chinese, label) in [(true, "清除搜索内容"), (false, "Clear Search Text")] {
                L10n.snapshotChinese = chinese
                field.localize()
                XCTAssertEqual(clear.accessibilityLabel(), label)
                XCTAssertEqual(clear.toolTip, label)
            }
            XCTAssertFalse(clear.isAccessibilityElement())
            field.text = "report"
            XCTAssertTrue(clear.isAccessibilityElement())
            field.indexing = true
            XCTAssertFalse(clear.isAccessibilityElement())
            field.indexing = false
            XCTAssertTrue(clear.isAccessibilityElement())
            field.clearText()
            XCTAssertFalse(clear.isAccessibilityElement())
        }
    }
}
