import AppKit
import XCTest
@testable import MacEverythingApp

final class AITopicResourceTests: XCTestCase {
    func testBundledProviderArtworkAndDisplayIcons() {
        let icons = AITopicIcons()
        for provider in [AITopicProvider.claude, .codex, .workbuddy] {
            XCTAssertNotNil(AITopicIcons.bundledImage(provider), provider.rawValue)
        }
        for provider in AITopicProvider.allCases {
            XCTAssertGreaterThan(icons.image(provider).size.width, 0, provider.rawValue)
        }
    }

    func testInstalledResourcesResolveWithoutTheBuildDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("maceverything-resources-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Mac Everything.app/Contents/Resources")
        let icons = resources.appendingPathComponent("MacEverything_MacEverythingApp.bundle/Resources/TopicIcons")
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        let source = try XCTUnwrap(AITopicIcons.bundledImage(.codex)?.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: source))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: icons.appendingPathComponent("codex.png"))
        XCTAssertNotNil(AITopicIcons.bundledImage(.codex, directories: [resources]))
        XCTAssertNil(AITopicIcons.bundledImage(.claude, directories: [resources]))
    }

    func testMissingResourcesAllowTheFallbackIcon() {
        XCTAssertNil(AITopicIcons.bundledImage(.codex, directories: []))
    }
}
