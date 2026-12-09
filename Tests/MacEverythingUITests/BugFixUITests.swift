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

    func testMCPConfigManagerPreservesMalformedJSONAndCodexTOMLComments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingMCPFix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Malformed / JSONC config file must never be silently clobbered on enable.
        let jsoncURL = root.appendingPathComponent("opencode.json")
        let originalJSONC = "{\n  // user comment\n  \"theme\": \"dark\",\n}\n"
        try originalJSONC.write(to: jsoncURL, atomically: true, encoding: .utf8)
        MCPConfigManager.setEnabled(true, for: .opencode, at: jsoncURL)
        XCTAssertEqual(try String(contentsOf: jsoncURL, encoding: .utf8), originalJSONC)

        // Codex TOML disable must remove sub-tables and stop at headers with inline comments.
        let tomlURL = root.appendingPathComponent("config.toml")
        let originalTOML = """
        [mcp_servers.everything]
        command = "/Applications/Everything.app/Contents/MacOS/everything-mcp"
        args = []

        [mcp_servers.everything.env]
        FOO = "bar"

        [model_providers.openai] # custom comment
        base_url = "https://example.com"
        """
        try originalTOML.write(to: tomlURL, atomically: true, encoding: .utf8)
        XCTAssertTrue(MCPConfigManager.isEnabled(for: .codex, at: tomlURL))
        MCPConfigManager.setEnabled(false, for: .codex, at: tomlURL)
        let afterDisable = try String(contentsOf: tomlURL, encoding: .utf8)
        XCTAssertFalse(afterDisable.contains("mcp_servers.everything"))
        XCTAssertFalse(afterDisable.contains("FOO"))
        XCTAssertTrue(afterDisable.contains("[model_providers.openai] # custom comment"))
        XCTAssertTrue(afterDisable.contains("https://example.com"))
    }

    func testAITopicProjectSummariesAndProjectFilterBeyond200Topics() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingTopicProjects-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let url = root.appendingPathComponent("index.sqlite")
        let index = try AITopicIndex(url: url)
        try index.transaction {
            try index.upsert(.init(id: "old-proj", provider: .claude, title: "Old Project Chat", project: "/work/legacy", modified: 100))
            for i in 0..<210 {
                try index.upsert(.init(id: "recent-\(i)", provider: .claude, title: "Recent \(i)", project: "/work/active", modified: Double(1000 + i)))
            }
        }
        let summaries = try index.projectSummaries(provider: .claude)
        XCTAssertEqual(summaries["/work/legacy"]?.count, 1)
        XCTAssertEqual(summaries["/work/active"]?.count, 210)

        let legacyTopics = try index.search("", provider: .claude, project: "/work/legacy", limit: 12)
        XCTAssertEqual(legacyTopics.topics.map(\.id), ["old-proj"])
    }

    func testLocalIPCServerStopDoesNotDeadlockAndEnforcesAITopicsDisabled() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingIPCFix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dbURL = root.appendingPathComponent("topics.sqlite")
        let index = try AITopicIndex(url: dbURL)
        try index.upsert(.init(id: "secret", provider: .claude, title: "Secret Topic", modified: 100))
        try index.message("claude:secret", key: "m0", body: "private body")

        let suite = "maceverything-ipcfix-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "aiTopicsEnabled")
        let manager = AITopicManager(defaults: defaults, url: dbURL, locations: .init(home: root), detectProviders: { [.claude] })
        defer { manager.stop() }

        // Unix domain socket paths on macOS have a 104-byte sun_path limit.
        let sockPath = "/tmp/ev-ipc-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(sockPath) }
        let server = LocalIPCServer(socketPath: sockPath, sourcesProvider: { [] }, topics: manager)
        XCTAssertTrue(server.start())

        // Connect and send read_ai_topic while AI Topics is disabled.
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(sockPath.utf8)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: bytes.count + 1) { dst in
                for (i, b) in bytes.enumerated() { dst[i] = CChar(bitPattern: b) }
                dst[bytes.count] = 0
            }
        }
        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count + 1)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, addrLen) }
        }
        XCTAssertEqual(connected, 0)
        let req = Data("{\"method\":\"read_ai_topic\",\"params\":{\"key\":\"claude:secret\"}}\n".utf8)
        _ = req.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, req.count) }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(fd, &buf, buf.count)
        XCTAssertGreaterThan(n, 0)
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(buf.prefix(n))) as? [String: Any])
        XCTAssertEqual(reply["ok"] as? Bool, false)

        // Stopping after serving a client must complete immediately without blocking acceptQueue.
        server.stop()
        XCTAssertFalse(server.isRunning)
    }
}
