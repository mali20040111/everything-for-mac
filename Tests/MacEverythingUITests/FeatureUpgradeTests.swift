import AppKit
import Foundation
import SQLite3
import XCTest
@testable import MacEverythingApp
@testable import MacEverythingCore

final class FeatureUpgradeTests: XCTestCase {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("maceverything-feature-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    func testCursorAndOpenCodeImportersAndStrictPresenceVisibility() throws {
        try withTempDir { root in
            let cursorRoot = root.appendingPathComponent("Cursor")
            let cursorDB = cursorRoot.appendingPathComponent("User/globalStorage/state.vscdb")
            try FileManager.default.createDirectory(at: cursorDB.deletingLastPathComponent(), withIntermediateDirectories: true)
            let csql = try AITopicSQL(cursorDB)
            try csql.run("CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value BLOB)")
            let composerJSON = """
            {"composerId":"cur-1","name":"Fix NEON Prefetch","lastUpdatedAt":1770000000000,"workspaceUri":"file:///Users/test/oil-find","fullConversationHeadersOnly":[{"bubbleId":"b1","type":1}]}
            """
            let bubbleJSON = """
            {"type":1,"text":"How does software prefetch improve candidate scanning?"}
            """
            let insertCursor = try csql.prepare("INSERT INTO cursorDiskKV(key, value) VALUES(?, ?)")
            insertCursor.bind(["composerData:cur-1", composerJSON])
            _ = try insertCursor.next()
            let insertBubble = try csql.prepare("INSERT INTO cursorDiskKV(key, value) VALUES(?, ?)")
            insertBubble.bind(["bubbleId:cur-1:b1", bubbleJSON])
            _ = try insertBubble.next()

            let openCodeRoot = root.appendingPathComponent("opencode")
            try FileManager.default.createDirectory(at: openCodeRoot, withIntermediateDirectories: true)
            let osql = try AITopicSQL(openCodeRoot.appendingPathComponent("opencode.db"))
            try osql.run("""
            CREATE TABLE project (id TEXT PRIMARY KEY, worktree TEXT);
            CREATE TABLE session (id TEXT PRIMARY KEY, project_id TEXT, parent_id TEXT, directory TEXT, title TEXT, time_created INTEGER, time_updated INTEGER, time_archived INTEGER);
            CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT);
            CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
            INSERT INTO project VALUES ('p1', '/Users/test/repo');
            INSERT INTO session VALUES ('oc-1', 'p1', NULL, '/Users/test/repo', 'Audit SQLite Schema', 1770000000000, 1770000100000, NULL);
            INSERT INTO session VALUES ('oc-sub', 'p1', 'oc-1', '/Users/test/repo', 'Hidden Subagent', 1770000000000, 1770000100000, NULL);
            INSERT INTO message VALUES ('m1', 'oc-1', 1770000001000, '{"role":"user"}');
            INSERT INTO part VALUES ('pt1', 'm1', 'oc-1', 1770000001000, '{"type":"text","text":"Check WAL safety in opencode database."}');
            """)

            let indexURL = root.appendingPathComponent("topics.sqlite")
            let index = try AITopicIndex(url: indexURL)
            let locations = AITopicLocations(home: root, cursor: cursorRoot, opencode: openCodeRoot)
            let indexer = AITopicIndexer(index: index, locations: locations)
            try indexer.refresh(providers: [.cursor, .opencode])

            let cursorHits = try index.search("prefetch", providers: [.cursor]).topics
            XCTAssertEqual(cursorHits.map(\.title), ["Fix NEON Prefetch"])
            XCTAssertEqual(cursorHits.first?.project, "/Users/test/oil-find")

            let openCodeHits = try index.search("opencode database", providers: [.opencode]).topics
            XCTAssertEqual(openCodeHits.map(\.id), ["oc-1"])
            XCTAssertEqual(openCodeHits.first?.title, "Audit SQLite Schema")
            // Subagent sessions with a parent_id must be excluded.
            XCTAssertTrue(try index.search("Hidden Subagent", providers: [.opencode]).topics.isEmpty)

            let summaries = try index.providerSummaries(providers: [.cursor, .opencode, .workbuddy])
            XCTAssertEqual(summaries[.cursor]?.count, 1)
            XCTAssertEqual(summaries[.opencode]?.count, 1)
            XCTAssertNil(summaries[.workbuddy])

            // Uninstalled providers with zero cached topics must stay hidden from visibleProviders.
            let suite = "maceverything-visibility-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let manager = AITopicManager(defaults: defaults, url: indexURL, locations: locations, detectProviders: { [.claude, .codex] })
            XCTAssertEqual(Set(manager.visibleProviders), [.claude, .codex])
            XCTAssertFalse(manager.visibleProviders.contains(.cursor))
            XCTAssertFalse(manager.visibleProviders.contains(.opencode))
            XCTAssertFalse(manager.visibleProviders.contains(.workbuddy))
        }
    }

    func testQuerySyntaxHighlighterTokensAndGhostCompletions() {
        let tokens = QuerySyntaxHighlighter.tokenize("ext:swift depth:<=2 \"my file\" !node_modules | ww:init")
        XCTAssertEqual(tokens.map(\.kind), [
            .filterName, .filterArg,
            .filterName, .filterArg,
            .quoted,
            .op, .word,
            .op,
            .filterName, .filterArg
        ])

        XCTAssertEqual(
            QuerySyntaxHighlighter.ghostSuffix(for: "ext:sw", saved: ["ext:swift"], recent: ["ext:sql"]),
            "ift"
        )
        XCTAssertEqual(
            QuerySyntaxHighlighter.ghostSuffix(for: "de", saved: [], recent: []),
            "pth:<=3"
        )
        XCTAssertNil(QuerySyntaxHighlighter.ghostSuffix(for: "ext:swift ", saved: ["ext:swift foo"], recent: []))
        XCTAssertNil(QuerySyntaxHighlighter.ghostSuffix(for: "d", saved: [], recent: []))
        XCTAssertEqual(QuerySyntaxHighlighter.ghostSuffix(for: "mu", saved: [], recent: []), "sic:")
        XCTAssertEqual(QuerySyntaxHighlighter.ghostSuffix(for: "vi", saved: [], recent: []), "deo:")
        XCTAssertEqual(QuerySyntaxHighlighter.ghostSuffix(for: "appl", saved: [], recent: []), "ication:")
        let shorthandTokens = QuerySyntaxHighlighter.tokenize("music:bach video: application:xcode")
        XCTAssertEqual(shorthandTokens.map(\.kind), [.filterName, .filterArg, .filterName, .filterName, .filterArg])
    }

    func testMCPConfigManagerJSONOpenCodeAndCodexTOMLRoundTrip() throws {
        try withTempDir { root in
            // Standard mcpServers JSON (Claude Code / Antigravity / Cursor)
            let claudeURL = root.appendingPathComponent("claude.json")
            try Data("{\"existing\":true}".utf8).write(to: claudeURL)
            XCTAssertFalse(MCPConfigManager.isEnabled(for: .claudeCode, at: claudeURL))
            MCPConfigManager.setEnabled(true, for: .claudeCode, at: claudeURL)
            XCTAssertTrue(MCPConfigManager.isEnabled(for: .claudeCode, at: claudeURL))
            MCPConfigManager.setEnabled(false, for: .claudeCode, at: claudeURL)
            XCTAssertFalse(MCPConfigManager.isEnabled(for: .claudeCode, at: claudeURL))
            let preserved = try JSONSerialization.jsonObject(with: Data(contentsOf: claudeURL)) as? [String: Any]
            XCTAssertEqual(preserved?["existing"] as? Bool, true)

            // OpenCode mcp JSON
            let ocURL = root.appendingPathComponent("opencode.json")
            XCTAssertFalse(MCPConfigManager.isEnabled(for: .opencode, at: ocURL))
            MCPConfigManager.setEnabled(true, for: .opencode, at: ocURL)
            XCTAssertTrue(MCPConfigManager.isEnabled(for: .opencode, at: ocURL))
            MCPConfigManager.setEnabled(false, for: .opencode, at: ocURL)
            XCTAssertFalse(MCPConfigManager.isEnabled(for: .opencode, at: ocURL))

            // Codex TOML preserving unrelated sections
            let codexURL = root.appendingPathComponent("config.toml")
            try Data("model = \"gpt-5\"\n\n[mcp_servers.other]\ncommand = \"other-mcp\"\n".utf8).write(to: codexURL)
            XCTAssertFalse(MCPConfigManager.isEnabled(for: .codex, at: codexURL))
            MCPConfigManager.setEnabled(true, for: .codex, at: codexURL)
            XCTAssertTrue(MCPConfigManager.isEnabled(for: .codex, at: codexURL))
            let enabledTOML = try String(contentsOf: codexURL, encoding: .utf8)
            XCTAssertTrue(enabledTOML.contains("[mcp_servers.everything]"))
            XCTAssertTrue(enabledTOML.contains("[mcp_servers.other]"))
            MCPConfigManager.setEnabled(false, for: .codex, at: codexURL)
            XCTAssertFalse(MCPConfigManager.isEnabled(for: .codex, at: codexURL))
            let disabledTOML = try String(contentsOf: codexURL, encoding: .utf8)
            XCTAssertFalse(disabledTOML.contains("[mcp_servers.everything]"))
            XCTAssertTrue(disabledTOML.contains("[mcp_servers.other]"))
        }
    }

    func testAITopicPlatformGroupViewAndFolderNavigation() throws {
        try withTempDir { root in
            let indexURL = root.appendingPathComponent("topics.sqlite")
            let index = try AITopicIndex(url: indexURL)
            try index.upsert(
                AITopic(id: "c1", provider: .codex, title: "Codex Thread", project: "/tmp/alpha", modified: 1_770_000_000, transcript: "/tmp/c1.jsonl")
            )
            try index.upsert(
                AITopic(id: "c2", provider: .codex, title: "Other Project Thread", project: "/tmp/beta", modified: 1_770_000_100, transcript: "/tmp/c2.jsonl")
            )
            try index.upsert(
                AITopic(id: "c3", provider: .codex, title: "Standalone Chat", project: "", modified: 1_770_000_050, transcript: "/tmp/c3.jsonl")
            )
            try index.upsert(
                AITopic(id: "cl1", provider: .claude, title: "Flat Chat", project: "", modified: 1_770_000_200, transcript: "/tmp/cl1.jsonl")
            )
            let suite = "maceverything-groups-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let manager = AITopicManager(defaults: defaults, url: indexURL, detectProviders: { [.codex, .claude] })
            let provider = AITopicSearchProvider(manager: manager)

            // Level 0: platform list
            let rootItems = try provider.prepareSearch(Query.parse(""), isAdditionalTabOnly: true, isCancelled: { false })()
            XCTAssertEqual(rootItems.count, 2)
            XCTAssertTrue(rootItems.allSatisfy(\.isFolder))
            XCTAssertFalse(rootItems[0].location.contains("文件夹"))

            // Level 1: entering Codex shows project folders (beta, alpha, then General)
            XCTAssertTrue(provider.enterFolder("codex"))
            XCTAssertNil(provider.activeFolderParentTitle)
            XCTAssertEqual(provider.activeFolderTitle, "Codex")
            let projectFolders = try provider.prepareSearch(Query.parse(""), isAdditionalTabOnly: true, isCancelled: { false })()
            XCTAssertEqual(projectFolders.count, 3)
            XCTAssertTrue(projectFolders.allSatisfy(\.isFolder))
            XCTAssertEqual(projectFolders.map(\.folderScope), ["project:/tmp/beta", "project:/tmp/alpha", "project:"])
            XCTAssertEqual(projectFolders[0].title, "beta")
            XCTAssertEqual(projectFolders[1].title, "alpha")

            // Level 2: entering a project folder shows only its conversations
            XCTAssertTrue(provider.enterFolder("project:/tmp/alpha"))
            XCTAssertEqual(provider.activeFolderParentTitle, "Codex")
            XCTAssertEqual(provider.activeFolderTitle, "alpha")
            let alphaItems = try provider.prepareSearch(Query.parse(""), isAdditionalTabOnly: true, isCancelled: { false })()
            XCTAssertEqual(alphaItems.map(\.title), ["Codex Thread"])
            XCTAssertFalse(alphaItems[0].isFolder)

            // Step back one level -> back to Codex project folders
            XCTAssertTrue(provider.exitFolder())
            XCTAssertNil(provider.activeFolderParentTitle)
            XCTAssertEqual(provider.activeFolderTitle, "Codex")

            // Step back again -> back to AI Topics root
            XCTAssertTrue(provider.exitFolder())
            XCTAssertNil(provider.activeFolderTitle)

            // Platform without named projects skips empty project folder and shows topics directly
            XCTAssertTrue(provider.enterFolder("claude"))
            let flatItems = try provider.prepareSearch(Query.parse(""), isAdditionalTabOnly: true, isCancelled: { false })()
            XCTAssertEqual(flatItems.map(\.title), ["Flat Chat"])
            XCTAssertFalse(flatItems[0].isFolder)
        }
    }

    func testCodexImporterReadsClosedWALDatabasesWithoutSidecars() throws {
        try withTempDir { root in
            let codexDir = root.appendingPathComponent(".codex")
            try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
            let stateURL = codexDir.appendingPathComponent("state_5.sqlite")
            let historyURL = codexDir.appendingPathComponent("thread_history_1.sqlite")

            do {
                let state = try AITopicSQL(stateURL)
                try state.run("""
                PRAGMA journal_mode=WAL;
                CREATE TABLE threads(id TEXT PRIMARY KEY, title TEXT, name TEXT, cwd TEXT, updated_at INTEGER, rollout_path TEXT, archived INTEGER, first_user_message TEXT, thread_source TEXT, source TEXT);
                INSERT INTO threads VALUES ('t-closed-wal', 'Original Title', 'Closed WAL Codex Chat', '/tmp/proj', 1796710598, '', 0, 'hello from codex', '', 'vscode');
                """)
            }
            do {
                let history = try AITopicSQL(historyURL)
                try history.run("""
                PRAGMA journal_mode=WAL;
                CREATE TABLE thread_items(thread_id TEXT, item_id TEXT, item_type TEXT, item_json TEXT, rollout_ordinal INTEGER);
                INSERT INTO thread_items VALUES ('t-closed-wal', 'm1', 'userMessage', '{"type":"userMessage","content":[{"type":"text","text":"closed wal body needle"}]}', 1);
                """)
            }
            // Simulate cleanly closed Codex/ChatGPT SQLite WAL databases with no -wal/-shm sidecars on disk.
            for base in [stateURL, historyURL] {
                try? FileManager.default.removeItem(atPath: base.path + "-wal")
                try? FileManager.default.removeItem(atPath: base.path + "-shm")
            }

            let indexURL = root.appendingPathComponent("topics.sqlite")
            let index = try AITopicIndex(url: indexURL)
            let locations = AITopicLocations(home: root, codex: codexDir)
            let indexer = AITopicIndexer(index: index, locations: locations)
            try indexer.refresh(providers: [.codex])

            let all = try index.search("", provider: .codex).topics
            XCTAssertEqual(all.map(\.title), ["Closed WAL Codex Chat"])
            let bodyHits = try index.search("closed wal body needle", provider: .codex).topics
            XCTAssertEqual(bodyHits.map(\.id), ["t-closed-wal"])
        }
    }

    func testAntigravityImporterSkipsSubagentTranscripts() throws {
        try withTempDir { root in
            let agyRoot = root.appendingPathComponent("antigravity")
            try FileManager.default.createDirectory(at: agyRoot, withIntermediateDirectories: true)

            let topID = UUID().uuidString.lowercased()
            let subID = UUID().uuidString.lowercased()
            let orphanSubID = UUID().uuidString.lowercased()

            let sql = try AITopicSQL(agyRoot.appendingPathComponent("conversation_summaries.db"))
            try sql.run("""
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT,
                preview TEXT,
                last_modified_time TEXT,
                workspace_uris TEXT,
                parent_conversation_id TEXT,
                nesting_depth INTEGER
            );
            INSERT INTO conversation_summaries VALUES ('\(topID)', 'Real User Conversation', 'hello', '1770000000', '["file:///Users/test/app"]', '', 0);
            INSERT INTO conversation_summaries VALUES ('\(subID)', '', '', '1770000001', '[]', '\(topID)', 1);
            """)

            func writeTranscript(_ id: String, line: String) throws {
                let dir = agyRoot.appendingPathComponent("brain/\(id)/.system_generated/logs")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data((line + "\n").utf8).write(to: dir.appendingPathComponent("transcript.jsonl"))
            }
            try writeTranscript(topID, line: "{\"step_index\":0,\"source\":\"USER_EXPLICIT\",\"type\":\"USER_INPUT\",\"content\":\"hello world\"}")
            try writeTranscript(subID, line: "{\"step_index\":0,\"source\":\"SYSTEM\",\"type\":\"SYSTEM_MESSAGE\",\"content\":\"internal task\"}")
            try writeTranscript(orphanSubID, line: "{\"step_index\":0,\"source\":\"SYSTEM\",\"type\":\"SYSTEM_MESSAGE\",\"content\":\"orphan subagent\"}")

            let indexURL = root.appendingPathComponent("topics.sqlite")
            let index = try AITopicIndex(url: indexURL)
            let locations = AITopicLocations(home: root, antigravity: agyRoot)
            let indexer = AITopicIndexer(index: index, locations: locations)
            try indexer.refresh(providers: [.antigravity])

            let topics = try index.search("", providers: [.antigravity]).topics
            XCTAssertEqual(topics.map(\.id), [topID])
            XCTAssertEqual(topics.map(\.title), ["Real User Conversation"])
        }
    }

    func testGitHubReleaseUpdateParserAndComparison() throws {
        let samePayload = Data("""
        {"tag_name":"v1.0.0","html_url":"https://github.com/mali20040111/mac-everything/releases/tag/v1.0.0","published_at":"2026-12-08T07:00:00Z","body":"- Initial release"}
        """.utf8)
        let same = try XCTUnwrap(UpdateManager.parseGitHubRelease(samePayload))
        XCTAssertEqual(same.version, "1.0.0")
        let running = try XCTUnwrap(UpdateVersion("1.0.0", build: 100))
        let prefs = UpdatePreferences(defaults: UserDefaults(suiteName: "maceverything-upd-\(UUID().uuidString)")!)
        XCTAssertFalse(prefs.shouldOffer(same, current: running, system: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0), manual: true))

        let newerPayload = Data("""
        {"tag_name":"v1.1.0","html_url":"https://github.com/mali20040111/mac-everything/releases/tag/v1.1.0","published_at":"2026-12-09T07:00:00Z","body":"- Faster search\\n- New UI"}
        """.utf8)
        let newer = try XCTUnwrap(UpdateManager.parseGitHubRelease(newerPayload))
        XCTAssertEqual(newer.version, "1.1.0")
        XCTAssertEqual(newer.notes.zh, ["Faster search", "New UI"])
        XCTAssertTrue(prefs.shouldOffer(newer, current: running, system: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0), manual: true))
    }
}
