import AppKit
import XCTest
import MacEverythingCore
@testable import MacEverythingApp

final class FolderPreviewBoundsTests: XCTestCase {
    private func withFolder(_ test: (URL) throws -> Void) throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folder-preview-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try test(root)
    }

    func testExactListingIsShallowAndIncludesHiddenFiles() throws {
        try withFolder { root in
            guard case .listing(let empty) = PreviewPane.folderPreview(root) else { return XCTFail("Expected empty listing") }
            XCTAssertTrue(empty.string.hasPrefix(L10n.text("preview.folderItems", "0")))
            let nested = root.appendingPathComponent("subdir", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            try Data().write(to: nested.appendingPathComponent("not-a-direct-child"))
            try Data([0xFF]).write(to: root.appendingPathComponent(".hidden"))
            guard case .listing(let listing) = PreviewPane.folderPreview(root) else { return XCTFail("Expected listing") }
            XCTAssertTrue(listing.string.hasPrefix(L10n.text("preview.folderItems", "2")))
            XCTAssertTrue(listing.string.contains("▸ subdir\n  .hidden"))
            XCTAssertFalse(listing.string.contains("not-a-direct-child"))
        }
    }

    func testMissingAndUnreadableAreNotEmptyFolders() throws {
        try withFolder { root in
            let missing = root.appendingPathComponent("missing")
            guard case .message("preview.missing") = PreviewPane.folderPreview(missing) else { return XCTFail("Missing folder was not reported") }
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            if geteuid() == 0 { throw XCTSkip("Root bypasses directory permissions") }
            guard case .message("preview.folderPermissionDenied") = PreviewPane.folderPreview(root) else {
                return XCTFail("Permission denied was not reported")
            }
        }
    }

    func testLargeFolderUsesBoundedSampleAndCanBeCancelled() throws {
        try withFolder { root in
            for i in 0..<1000 { try Data().write(to: root.appendingPathComponent("item-\(i)")) }
            guard case .listing(let exact) = PreviewPane.folderPreview(root) else { return XCTFail("Expected exact listing") }
            let limit = Presentation.countText(1000)
            XCTAssertTrue(exact.string.hasPrefix(L10n.text("preview.folderItems", limit)))
            XCTAssertTrue(exact.string.contains(L10n.text("preview.moreItems", Presentation.countText(920))))
            for i in 1000..<1004 { try Data().write(to: root.appendingPathComponent("item-\(i)")) }
            guard case .listing(let sample) = PreviewPane.folderPreview(root) else { return XCTFail("Expected bounded listing") }
            XCTAssertTrue(sample.string.hasPrefix(L10n.text("preview.folderOverLimit", limit)))
            XCTAssertTrue(sample.string.contains(L10n.text("preview.folderSubset", "80")))
            XCTAssertEqual(sample.string.components(separatedBy: "\n").filter { $0.contains("item-") }.count, 80)
            var checks = 0
            XCTAssertNil(PreviewPane.folderPreview(root) { checks += 1; return checks < 5 })
            XCTAssertEqual(checks, 5)
        }
    }

    func testDirectorySymlinkAndBrokenSymlinkPreview() throws {
        try withFolder { root in
            let targetDir = root.appendingPathComponent("real-dir", isDirectory: true)
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link-to-dir"), withDestinationURL: targetDir)
            try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("broken-link").path, withDestinationPath: "/nonexistent/target")
            guard case .listing(let listing) = PreviewPane.folderPreview(root) else { return XCTFail("Expected listing") }
            XCTAssertTrue(listing.string.contains("▸ link-to-dir"))
            XCTAssertTrue(listing.string.contains("▸ real-dir"))
            XCTAssertTrue(listing.string.contains("  broken-link"))
            XCTAssertFalse(listing.string.contains("▸ broken-link"))
        }
    }
}
