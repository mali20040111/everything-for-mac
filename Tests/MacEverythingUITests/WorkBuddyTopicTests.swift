import AppKit
import XCTest
@testable import MacEverythingApp

final class WorkBuddyTopicTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("maceverything-workbuddy-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }; return url
    }
    private func account(_ home: URL, dir: String = ".workbuddy", uid: String = "owner", age: Double = 0) throws {
        let url = home.appendingPathComponent("\(dir)/storage/skeleton/account-snapshot.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["primary":["version":1,"uid":uid,"nickname":"Test","type":"private","savedAt":(Date().timeIntervalSince1970 - age) * 1000]]).write(to: url, options: .atomic)
    }
    private func database(_ home: URL, dir: String = ".workbuddy", uid: String = "owner") throws -> AITopicSQL {
        try account(home, dir: dir, uid: uid)
        let db = try AITopicSQL(home.appendingPathComponent("\(dir)/workbuddy.db"))
        try db.run("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE sessions(id TEXT PRIMARY KEY,cwd TEXT,user_id TEXT,title TEXT,custom_title TEXT,status TEXT,
                created_at INTEGER,updated_at INTEGER,last_activity_at INTEGER,deleted_at INTEGER,transport TEXT,session_settings TEXT);
            """)
        return db
    }
    private func session(_ source: AITopicSQL, id: String = "topic-demo", user: String = "owner", status: String = "completed", settings: String = "", transport: String = "local") throws {
        let s = try source.prepare("INSERT INTO sessions VALUES(?,'/demo',?,?,'Custom title',?,1000,2000,3000,NULL,?,?)")
        s.bind([id,user,"Original title",status,transport,settings]); _ = try s.next()
    }
    private func rows(_ objects: [[String: Any]]) throws -> Data {
        try objects.reduce(into: Data()) { data, object in
            data.append(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])); data.append(10)
        }
    }
    private func message(_ text: String, id: String = "message-one", session: String = "topic-demo", type: String = "message", role: String = "user") -> [String: Any] {
        ["type":type,"id":id,"sessionId":session,"role":role,"content":[["type":role == "user" ? "input_text" : "output_text","text":text]]]
    }
    private func fixture(_ home: URL, dir: String = ".workbuddy", id: String = "topic-demo", userText: String = "humanfindword", assistantText: String = "assistantfindword") throws -> URL {
        let file = home.appendingPathComponent("\(dir)/projects/demo/" + id + ".jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try rows([
            message(userText, session: id),
            message(assistantText, id:"message-two", session:id, role:"assistant"),
            message("reasoningprivateword", id:"message-three", session:id, type:"reasoning"),
            message("toolprivateword", id:"message-four", session:id, type:"function_call_result"),
            message("wrongsessionword", id:"message-five", session:"wrong-session")
        ]).write(to: file)
        return file
    }

    func testAuthoritativeMetadataVisibilityArchivesAndDeletion() throws {
        let root = try directory(), home = root.appendingPathComponent("home"), source = try database(home)
        try session(source); _ = try fixture(home)
        try session(source, id:"archived", status:"archived"); _ = try fixture(home, id:"archived")
        try session(source, id:"other-user", user:"other"); _ = try fixture(home, id:"other-user")
        try session(source, id:"deleted"); _ = try fixture(home, id:"deleted"); try source.run("UPDATE sessions SET deleted_at=1 WHERE id='deleted'")
        try session(source, id:"quick", settings:"{\"conversationTags\":{\"wbQuickAsk\":\"1\"}}"); _ = try fixture(home, id:"quick")
        try session(source, id:"marker"); let marker = try fixture(home, id:"marker"); try Data().write(to: marker.deletingPathExtension().appendingPathExtension("quickask"))
        try session(source, id:"cloud", transport:"cloud"); _ = try fixture(home, id:"cloud")
        try session(source, id:"title-only"); _ = try fixture(home, id:"orphan")
        let nested = home.appendingPathComponent(".workbuddy/projects/demo/topic-demo/subagents/child.jsonl")
        try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try rows([message("childprivateword", session:"topic-demo")]).write(to: nested)
        let index = try AITopicIndex(url: root.appendingPathComponent("index.sqlite")), importer = AITopicIndexer(index:index,locations:.init(home:home))
        try importer.refresh(providers:[.workbuddy])
        XCTAssertEqual(Set(try index.search("").topics.map(\.id)), ["topic-demo","title-only"])
        XCTAssertEqual(try index.search("humanfindword").topics.map(\.id), ["topic-demo"])
        XCTAssertEqual(try index.search("assistantfindword").topics.first?.title, "Custom title")
        XCTAssertEqual(try index.topic("workbuddy:topic-demo")?.modified, 3)
        for text in ["reasoningprivateword","toolprivateword","wrongsessionword","childprivateword"] { XCTAssertTrue(try index.search(text).topics.isEmpty) }
        try source.run("UPDATE sessions SET status='archived' WHERE id='topic-demo'"); try importer.refresh(providers:[.workbuddy])
        XCTAssertTrue(try index.search("humanfindword").topics.isEmpty)
        try source.run("UPDATE sessions SET status='completed' WHERE id='topic-demo'"); try importer.refresh(providers:[.workbuddy])
        XCTAssertEqual(try index.search("humanfindword").topics.count, 1)
        try source.run("DELETE FROM sessions WHERE id='topic-demo'"); try importer.refresh(providers:[.workbuddy])
        XCTAssertTrue(try index.search("humanfindword").topics.isEmpty)
    }

    func testIncrementalAppendReplacementAndMissingBody() throws {
        let root = try directory(), home = root.appendingPathComponent("home"), source = try database(home)
        try session(source); let file = try fixture(home)
        let index = try AITopicIndex(url:root.appendingPathComponent("index.sqlite")), importer = AITopicIndexer(index:index,locations:.init(home:home))
        try importer.refresh(providers:[.workbuddy])
        let append = try rows([message("appendfindword",id:"new-message",role:"assistant")])
        let handle = try FileHandle(forWritingTo:file); try handle.seekToEnd(); try handle.write(contentsOf:append.prefix(20))
        try importer.refresh(providers:[.workbuddy]); XCTAssertTrue(try index.search("appendfindword").topics.isEmpty)
        try handle.write(contentsOf:append.dropFirst(20)); try handle.close(); try importer.refresh(providers:[.workbuddy])
        XCTAssertEqual(try index.search("appendfindword").topics.count,1)
        try rows([message("replacementword")]).write(to:file); try importer.refresh(providers:[.workbuddy])
        XCTAssertTrue(try index.search("humanfindword").topics.isEmpty); XCTAssertEqual(try index.search("replacementword").topics.count,1)
        try Data("{\"type\":".utf8).write(to:file)
        XCTAssertThrowsError(try importer.refresh(providers:[.workbuddy])); XCTAssertEqual(try index.search("replacementword").topics.count,1)
        try source.run("UPDATE sessions SET status='archived'")
        XCTAssertThrowsError(try importer.refresh(providers:[.workbuddy])); XCTAssertTrue(try index.search("replacementword").topics.isEmpty)
        try source.run("UPDATE sessions SET status='completed'"); try FileManager.default.removeItem(at:file)
        try importer.refresh(providers:[.workbuddy]); XCTAssertTrue(try index.search("replacementword").topics.isEmpty)
        XCTAssertEqual(try index.search("Custom title").topics.count,1)
    }

    func testAccountScopeFailClosedAndProviderToggleActions() throws {
        let root = try directory(), home = root.appendingPathComponent("home"), source = try database(home)
        try session(source); _ = try fixture(home)
        let url = root.appendingPathComponent("index.sqlite"), index = try AITopicIndex(url:url), importer = AITopicIndexer(index:index,locations:.init(home:home))
        try importer.refresh(providers:[.workbuddy])
        let suite = "maceverything-workbuddy-settings-" + UUID().uuidString, defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let manager = AITopicManager(defaults:defaults,url:url,locations:.init(home:home), detectProviders: { Set(AITopicProvider.allCases) }); manager.installSnapshot(url:url); defer { manager.stop() }
        let provider = AITopicSearchProvider(manager:manager)
        let result = try XCTUnwrap(provider.prepareSearch(.parse("humanfindword"),isCancelled:{false})().first)
        XCTAssertTrue(result.location.hasPrefix("WorkBuddy")); XCTAssertEqual(result.actions.map(\.kind),[.open,.copy,.copyName])
        let topic = try XCTUnwrap(index.topic("workbuddy:topic-demo"))
        XCTAssertEqual(AITopicActions.desktopURL(topic)?.absoluteString,"workbuddy://chat/topic-demo")
        XCTAssertEqual(topic.resumeCommand,"open 'workbuddy://chat/topic-demo'")
        XCTAssertNil(AITopic(id:"../unsafe",provider:.workbuddy,title:"").workbuddyURL)
        manager.setProviderEnabled(.workbuddy,enabled:false)
        XCTAssertTrue(try provider.prepareSearch(.parse("humanfindword"),isCancelled:{false})().isEmpty)
        XCTAssertFalse(AITopicManager(defaults:defaults, detectProviders: { Set(AITopicProvider.allCases) }).isProviderEnabled(.workbuddy))
        try importer.refresh(providers:[.codex]); XCTAssertEqual(try index.search("humanfindword").topics.count,1)
        try account(home,uid:"different-owner"); try importer.refresh(providers:[.workbuddy]); XCTAssertEqual(try index.count(providers:[.workbuddy]),0)
        try account(home); try importer.refresh(providers:[.workbuddy]); XCTAssertEqual(try index.search("humanfindword").topics.count,1)
        try account(home,age:31*86400); try importer.refresh(providers:[.workbuddy]); XCTAssertEqual(try index.count(),0)
        try account(home); try importer.refresh(providers:[.workbuddy]); XCTAssertEqual(try index.count(),1)
        try FileManager.default.removeItem(at:home.appendingPathComponent(".workbuddy/storage/skeleton/account-snapshot.json"))
        try importer.refresh(providers:[.workbuddy]); XCTAssertEqual(try index.count(),0)
    }

    func testEditedBranchesHiddenMetadataAndLegacyACPBinding() throws {
        let root = try directory(), home = root.appendingPathComponent("home"), source = try database(home)
        try session(source)
        let file = try fixture(home), index = try AITopicIndex(url:root.appendingPathComponent("index.sqlite"))
        let importer = AITopicIndexer(index:index,locations:.init(home:home))
        try importer.refresh(providers:[.workbuddy])
        var user = message("editedpromptword",id:"edited-user"); user["parentId"] = "message-two"
        var answer = message("editedanswerword",id:"edited-answer",role:"assistant"); answer["parentId"] = "edited-user"
        var meta = message("hiddenmetaword",id:"meta"); meta["providerData"] = ["isMeta":true]; meta["parentId"] = "edited-answer"
        var compact = message("hiddencompactword",id:"compact",role:"assistant"); compact["providerData"] = ["isCompactInternal":true]; compact["parentId"] = "meta"
        let handle = try FileHandle(forWritingTo:file); try handle.seekToEnd()
        try handle.write(contentsOf:rows([
            ["type":"resend-fork-notice","id":"fork","sessionId":"topic-demo"], user, answer, meta, compact
        ])); try handle.close()
        try importer.refresh(providers:[.workbuddy])
        XCTAssertTrue(try index.search("humanfindword").topics.isEmpty)
        XCTAssertTrue(try index.search("assistantfindword").topics.isEmpty)
        XCTAssertEqual(try index.search("editedpromptword").topics.count,1)
        XCTAssertEqual(try index.search("editedanswerword").topics.count,1)
        XCTAssertTrue(try index.search("hiddenmetaword").topics.isEmpty)
        XCTAssertTrue(try index.search("hiddencompactword").topics.isEmpty)
        try FileManager.default.removeItem(at:file)
        let alias = file.deletingLastPathComponent().appendingPathComponent("acp-legacy.jsonl")
        try rows([message("legacyacpword",session:"acp-legacy")]).write(to:alias)
        let binding = file.deletingLastPathComponent().appendingPathComponent("topic-demo.acp-session.json")
        try JSONSerialization.data(withJSONObject:["acpSessionId":"acp-legacy"]).write(to:binding)
        try importer.refresh(providers:[.workbuddy])
        let result = try XCTUnwrap(index.search("legacyacpword").topics.first)
        XCTAssertEqual(result.id,"topic-demo"); XCTAssertEqual(result.workbuddyURL?.absoluteString,"workbuddy://chat/topic-demo")
        XCTAssertTrue(try index.search("editedpromptword").topics.isEmpty)
    }

    func testAccountChangeClearsCacheEvenWhenSourceDatabaseIsUnavailable() throws {
        let root = try directory(), home = root.appendingPathComponent("home"), source = try database(home)
        try session(source); _ = try fixture(home)
        let index = try AITopicIndex(url:root.appendingPathComponent("index.sqlite")), importer = AITopicIndexer(index:index,locations:.init(home:home))
        try importer.refresh(providers:[.workbuddy]); XCTAssertEqual(try index.count(),1)
        let manager = AITopicManager(url:root.appendingPathComponent("index.sqlite"),locations:.init(home:home), detectProviders: { Set(AITopicProvider.allCases) })
        XCTAssertEqual(try manager.readSearch("humanfindword",isCancelled:{false}).topics.count,1)
        try source.run("ALTER TABLE sessions RENAME TO unavailable")
        try account(home,uid:"different-owner")
        XCTAssertTrue(try manager.readSearch("humanfindword",isCancelled:{false}).topics.isEmpty)
        let claude = home.appendingPathComponent(".claude/projects/demo/" + UUID().uuidString + ".jsonl")
        try FileManager.default.createDirectory(at:claude.deletingLastPathComponent(),withIntermediateDirectories:true)
        try rows([["type":"user","message":["content":"independentsourceword"]]]).write(to:claude)
        XCTAssertThrowsError(try importer.refresh(providers:[.workbuddy,.claude]))
        XCTAssertEqual(try index.count(providers:[.workbuddy]),0)
        XCTAssertEqual(try index.search("independentsourceword").topics.first?.provider,.claude)
    }

    func testWatchUpdatesDatabaseArchivesAndNewMessages() throws {
        if ProcessInfo.processInfo.environment["CI"] != nil { throw XCTSkip("FSEvents delivery is verified locally") }
        let root = try directory(), home = root.appendingPathComponent("home"), source = try database(home)
        try session(source); let file = try fixture(home)
        let suite = "maceverything-workbuddy-watch-" + UUID().uuidString, defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let manager = AITopicManager(defaults:defaults,url:root.appendingPathComponent("index/index.sqlite"),locations:.init(home:home), detectProviders: { Set(AITopicProvider.allCases) })
        for provider in AITopicProvider.allCases where provider != .workbuddy { manager.setProviderEnabled(provider,enabled:false) }
        func eventually(_ body: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while !body() && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }; return body()
        }
        manager.start(); defer { manager.stop() }
        XCTAssertTrue(eventually { manager.count == 1 && !manager.indexing })
        try source.run("UPDATE sessions SET status='archived'")
        XCTAssertTrue(eventually { manager.count == 0 && !manager.indexing })
        try source.run("UPDATE sessions SET status='completed'")
        XCTAssertTrue(eventually { manager.count == 1 && !manager.indexing })
        var found = false
        manager.onChange = { manager.search("watchedappendword",provider:.workbuddy) { if case .success(let result) = $0 { found = !result.topics.isEmpty } } }
        let handle = try FileHandle(forWritingTo:file); try handle.seekToEnd()
        try handle.write(contentsOf:rows([message("watchedappendword",id:"watched")])); try handle.close()
        XCTAssertTrue(eventually { found })
        try FileManager.default.removeItem(at:home.appendingPathComponent(".workbuddy/storage/skeleton/account-snapshot.json"))
        XCTAssertTrue(eventually { manager.count == 0 && !manager.indexing })
    }

    func testWorkBuddyAIRootAndDualEditionDeepLinks() throws {
        let root = try directory(), home = root.appendingPathComponent("home")
        // Simulate WorkBuddy AI installed while ~/.workbuddy exists with only a logs directory.
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".workbuddy/logs"), withIntermediateDirectories: true)
        let aiDB = try database(home, dir: ".workbuddy-ai", uid: "ai-owner")
        try session(aiDB, id: "ai-session", user: "ai-owner")
        _ = try fixture(home, dir: ".workbuddy-ai", id: "ai-session", userText: "workbuddyaiqueryword", assistantText: "workbuddyaianswerword")
        let indexURL = root.appendingPathComponent("index.sqlite")
        let index = try AITopicIndex(url: indexURL)
        let importer = AITopicIndexer(index: index, locations: .init(home: home))
        try importer.refresh(providers: [.workbuddy])
        let aiTopic = try XCTUnwrap(index.search("workbuddyaiqueryword").topics.first)
        XCTAssertEqual(aiTopic.id, "ai-session")
        XCTAssertEqual(aiTopic.desktopID, "workbuddy-ai")
        XCTAssertEqual(aiTopic.workbuddyURL?.absoluteString, "workbuddy-ai://chat/ai-session")
        XCTAssertEqual(AITopicActions.desktopURL(aiTopic)?.absoluteString, "workbuddy-ai://chat/ai-session")
        XCTAssertEqual(aiTopic.resumeCommand, "open 'workbuddy-ai://chat/ai-session'")

        // Verify AITopicManager exposes WorkBuddy AI topics through searchableProviders scope validation.
        let manager = AITopicManager(url: indexURL, locations: .init(home: home), detectProviders: { [.workbuddy] })
        XCTAssertEqual(try manager.readSearch("workbuddyaianswerword", isCancelled: { false }).topics.map(\.id), ["ai-session"])

        // When both ~/.workbuddy and ~/.workbuddy-ai have active accounts, both editions are indexed with their respective deep link schemes.
        let cnDB = try database(home, dir: ".workbuddy", uid: "cn-owner")
        try session(cnDB, id: "cn-session", user: "cn-owner")
        _ = try fixture(home, dir: ".workbuddy", id: "cn-session", userText: "workbuddycnqueryword", assistantText: "workbuddycnanswerword")
        try importer.refresh(providers: [.workbuddy])
        let cnTopic = try XCTUnwrap(index.search("workbuddycnqueryword").topics.first)
        let aiTopicAgain = try XCTUnwrap(index.search("workbuddyaiqueryword").topics.first)
        XCTAssertEqual(cnTopic.workbuddyURL?.absoluteString, "workbuddy://chat/cn-session")
        XCTAssertEqual(aiTopicAgain.workbuddyURL?.absoluteString, "workbuddy-ai://chat/ai-session")
        XCTAssertEqual(try index.count(providers: [.workbuddy]), 2)
    }

    func testWorkBuddyAIWatchUpdatesDatabaseAndNewMessages() throws {
        if ProcessInfo.processInfo.environment["CI"] != nil { throw XCTSkip("FSEvents delivery is verified locally") }
        let root = try directory(), home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".workbuddy/logs"), withIntermediateDirectories: true)
        let source = try database(home, dir: ".workbuddy-ai", uid: "ai-owner")
        try session(source, id: "ai-watch", user: "ai-owner")
        let file = try fixture(home, dir: ".workbuddy-ai", id: "ai-watch", userText: "initialaiword")
        let suite = "maceverything-workbuddy-ai-watch-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = AITopicManager(defaults: defaults, url: root.appendingPathComponent("index/index.sqlite"), locations: .init(home: home), detectProviders: { [.workbuddy] })
        for provider in AITopicProvider.allCases where provider != .workbuddy { manager.setProviderEnabled(provider, enabled: false) }
        func eventually(_ body: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while !body() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }; return body()
        }
        manager.start(); defer { manager.stop() }
        XCTAssertTrue(eventually { manager.count == 1 && !manager.indexing })
        var found = false
        manager.onChange = { manager.search("watchedaiappendword", provider: .workbuddy) { if case .success(let result) = $0 { found = !result.topics.isEmpty } } }
        let handle = try FileHandle(forWritingTo: file); try handle.seekToEnd()
        try handle.write(contentsOf: rows([message("watchedaiappendword", id: "watched-ai", session: "ai-watch")])); try handle.close()
        XCTAssertTrue(eventually { found })
    }

    func testMultiRootPartialDatabaseFailureAndBlankEnvAndCustomScheme() throws {
        let root = try directory(), home = root.appendingPathComponent("home")
        let brokenCN = try database(home, dir: ".workbuddy", uid: "cn-owner")
        try brokenCN.run("ALTER TABLE sessions RENAME TO broken_sessions")
        let healthyAI = try database(home, dir: ".workbuddy-ai", uid: "ai-owner")
        try session(healthyAI, id: "healthy-ai", user: "ai-owner")
        _ = try fixture(home, dir: ".workbuddy-ai", id: "healthy-ai", userText: "partialsurvivorword")

        let index = try AITopicIndex(url: root.appendingPathComponent("index.sqlite"))
        let importer = AITopicIndexer(index: index, locations: .init(home: home))
        XCTAssertThrowsError(try importer.refresh(providers: [.workbuddy]))
        XCTAssertEqual(try index.search("partialsurvivorword").topics.map(\.id), ["healthy-ai"])

        let resolved = AITopicLocations.resolved(home: home, environment: ["WORKBUDDY_CONFIG_DIR": "   "])
        XCTAssertEqual(resolved.workbuddy.standardizedFileURL.path, home.appendingPathComponent(".workbuddy").standardizedFileURL.path)

        let aiApp = root.appendingPathComponent("WorkBuddy AI.app")
        let contents = aiApp.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = ["CFBundleIdentifier": "com.workbuddy.workbuddy-ai", "CFBundleName": "WorkBuddy AI", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let customDir = root.appendingPathComponent("custom-wb-dir")
        let scheme = WorkBuddyTopicImporter.desktopScheme(for: customDir) { id in
            id == "com.workbuddy.workbuddy-ai" ? aiApp : nil
        }
        XCTAssertEqual(scheme, "workbuddy-ai")
    }

    func testLocalWorkBuddyReadOnlySmoke() throws {
        guard ProcessInfo.processInfo.environment["MACEVERYTHING_WORKBUDDY_SMOKE"] == "1" else { throw XCTSkip("Opt-in local WorkBuddy data") }
        let root = try directory(), index = try AITopicIndex(url:root.appendingPathComponent("index.sqlite"))
        let importer = AITopicIndexer(index:index)
        let start = Date(); try importer.refresh(providers:[.workbuddy]); let initial = Date().timeIntervalSince(start)
        let found = try index.search("",providers:[.workbuddy],limit:Int.max)
        XCTAssertFalse(found.topics.isEmpty); XCTAssertTrue(found.topics.allSatisfy { !$0.archived && $0.workbuddyURL != nil })
        let count = try index.sql.prepare("SELECT SUM(archived),SUM(transcript!='') FROM topics WHERE provider='workbuddy'"); _ = try count.next()
        let next = Date(); try importer.refresh(providers:[.workbuddy]); let unchanged = Date().timeIntervalSince(next)
        print("WorkBuddy read-only smoke: active=\(found.topics.count), archived=\(count.int(0)), transcripts=\(count.int(1)), initialSeconds=\(initial), unchangedSeconds=\(unchanged)")
        let suite = "maceverything-workbuddy-smoke-" + UUID().uuidString, defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let manager = AITopicManager(defaults:defaults,url:root.appendingPathComponent("manager/index.sqlite"), detectProviders: { Set(AITopicProvider.allCases) })
        for provider in AITopicProvider.allCases where provider != .workbuddy { manager.setProviderEnabled(provider,enabled:false) }
        manager.start(); defer { manager.stop() }
        let deadline = Date().addingTimeInterval(15)
        while (manager.count != found.topics.count || manager.indexing) && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(manager.count,found.topics.count); XCTAssertFalse(manager.indexing); XCTAssertFalse(manager.failed)
        var refreshes = 0
        manager.onChange = { if manager.indexing { refreshes += 1 } }
        RunLoop.main.run(until:Date().addingTimeInterval(1.2))
        XCTAssertLessThan(refreshes,4,"Read-only synchronization must settle without retriggering itself")
    }
}

extension WorkBuddyTopicTests {
    func testReviewPartialDelete() throws {
        let root = try directory(), home = root.appendingPathComponent("home")
        let cn = try database(home), ai = try database(home, dir: ".workbuddy-ai")
        try session(ai, id: "ai")
        _ = try fixture(home, dir: ".workbuddy-ai", id: "ai")
        let index = try AITopicIndex(url: root.appendingPathComponent("index.sqlite"))
        let importer = AITopicIndexer(index: index, locations: .init(home: home))
        try importer.refresh(providers: [.workbuddy])
        try cn.run("ALTER TABLE sessions RENAME TO broken_sessions")
        try ai.run("UPDATE sessions SET deleted_at=4000")
        XCTAssertThrowsError(try importer.refresh(providers: [.workbuddy]))
        XCTAssertEqual(try index.search("humanfindword").topics.map(\.id), [])
    }
}

extension WorkBuddyTopicTests {
    func testFailingEditionPreservesItsBodiesAndTitleOnlyRowsWhileHealthyEditionReconciles() throws {
        for failed in [".workbuddy", ".workbuddy-ai"] {
            let root = try directory(), home = root.appendingPathComponent("home")
            let healthy = failed == ".workbuddy" ? ".workbuddy-ai" : ".workbuddy"
            let bad = try database(home, dir: failed), good = try database(home, dir: healthy)
            try session(bad, id: "kept")
            try session(bad, id: "no-log")
            try session(good, id: "deleted")
            try session(good, id: "removed-log")
            _ = try fixture(home, dir: failed, id: "kept", userText: "keepcachedword")
            _ = try fixture(home, dir: healthy, id: "deleted", userText: "removedsessionword")
            let removedLog = try fixture(home, dir: healthy, id: "removed-log", userText: "removedlogword")
            let url = root.appendingPathComponent("index.sqlite")
            do {
                let first = try AITopicIndex(url: url)
                try AITopicIndexer(index: first, locations: .init(home: home)).refresh(providers: [.workbuddy])
                XCTAssertEqual(try first.search("removedsessionword").topics.map(\.id), ["deleted"])
            }
            try bad.run("ALTER TABLE sessions RENAME TO unavailable")
            try good.run("UPDATE sessions SET deleted_at=4000 WHERE id='deleted'")
            try FileManager.default.removeItem(at: removedLog)
            let index = try AITopicIndex(url: url)
            let reader = WorkBuddyTopicImporter(index: index, roots: AITopicLocations(home: home).workbuddyRoots, checkpoint: {})
            for metadataOnly in [true, false] {
                XCTAssertThrowsError(try reader.refresh(metadataOnly: metadataOnly, progress: {}))
                XCTAssertEqual(try index.search("keepcachedword").topics.map(\.id), ["kept"])
                XCTAssertNotNil(try index.topic("workbuddy:no-log"))
                XCTAssertNil(try index.topic("workbuddy:deleted"))
                XCTAssertEqual(try index.topic("workbuddy:removed-log")?.transcript, "")
                XCTAssertTrue(try index.search("removedlogword").topics.isEmpty)
            }
            try bad.run("ALTER TABLE unavailable RENAME TO sessions; UPDATE sessions SET deleted_at=4000")
            try reader.refresh(progress: {})
            XCTAssertTrue(try index.search("keepcachedword").topics.isEmpty)
            XCTAssertNil(try index.topic("workbuddy:no-log"))
        }
    }

    func testOlderDuplicateFromHealthyEditionDoesNotReplaceNewerFailedOwner() throws {
        let root = try directory(), home = root.appendingPathComponent("home")
        let cn = try database(home), ai = try database(home, dir: ".workbuddy-ai")
        for db in [cn, ai] { try session(db, id: "shared") }
        try cn.run("UPDATE sessions SET updated_at=8000")
        _ = try fixture(home, id: "shared", userText: "newerbodyword")
        _ = try fixture(home, dir: ".workbuddy-ai", id: "shared", userText: "olderbodyword")
        let index = try AITopicIndex(url: root.appendingPathComponent("topics.sqlite"))
        let reader = AITopicIndexer(index: index, locations: .init(home: home))
        try reader.refresh(providers: [.workbuddy])
        XCTAssertEqual(try index.search("newerbodyword").topics.map(\.id), ["shared"])
        try cn.run("ALTER TABLE sessions RENAME TO unavailable")
        XCTAssertThrowsError(try reader.refresh(providers: [.workbuddy]))
        XCTAssertEqual(try index.search("newerbodyword").topics.map(\.id), ["shared"])
        XCTAssertTrue(try index.search("olderbodyword").topics.isEmpty)
        try ai.run("UPDATE sessions SET updated_at=9000")
        XCTAssertThrowsError(try reader.refresh(providers: [.workbuddy]))
        XCTAssertTrue(try index.search("newerbodyword").topics.isEmpty)
        XCTAssertEqual(try index.search("olderbodyword").topics.map(\.id), ["shared"])
        // Equal timestamps normally select the last configured root (AI); a partial read must not flip it.
        try cn.run("ALTER TABLE unavailable RENAME TO sessions; UPDATE sessions SET updated_at=9000")
        try ai.run("ALTER TABLE sessions RENAME TO unavailable")
        XCTAssertThrowsError(try reader.refresh(providers: [.workbuddy]))
        XCTAssertTrue(try index.search("newerbodyword").topics.isEmpty)
        XCTAssertEqual(try index.search("olderbodyword").topics.map(\.id), ["shared"])
    }
}

extension WorkBuddyTopicTests {
    func testWatchIgnoresNestedSubagentBurstsButStillIndexesDirectTranscript() throws {
        if ProcessInfo.processInfo.environment["CI"] != nil { throw XCTSkip("FSEvents delivery is verified locally") }
        let root = try directory(), home = root.appendingPathComponent("home"), db = try database(home)
        try session(db)
        let file = try fixture(home)
        let noise = file.deletingLastPathComponent().appendingPathComponent("topic-demo/subagents/child.jsonl")
        try FileManager.default.createDirectory(at: noise.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: noise)
        let suite = "workbuddy-nested-events-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = AITopicManager(defaults: defaults, url: root.appendingPathComponent("index/topics.sqlite"),
                                     locations: .init(home: home), detectProviders: { [.workbuddy] })
        func eventually(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline && !condition() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            return condition()
        }
        var passes = 0
        manager.onStatusChange = { if manager.indexing { passes += 1 } }
        manager.start(); defer { manager.stop() }
        XCTAssertTrue(eventually { manager.count == 1 && !manager.indexing })
        // Let setup-related WAL and directory notifications settle before measuring noise.
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        let start = passes
        for i in 0..<4 {
            let h = try FileHandle(forWritingTo: noise); try h.seekToEnd()
            try h.write(contentsOf: rows([message("nestedignorenonsense", id: "ignored-\(i)")]))
            try h.close()
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(2.4))
        XCTAssertEqual(passes - start, 0, "Excluded nested transcripts must not cause a new provider sweep")
        let h = try FileHandle(forWritingTo: file); try h.seekToEnd()
        try h.write(contentsOf: rows([message("directlyobservedword", id: "direct", role: "assistant")]))
        try h.close()
        XCTAssertTrue(eventually { (try? manager.readSearch("directlyobservedword", isCancelled: { false }).topics.count) == 1 })
        XCTAssertTrue(try manager.readSearch("nestedignorenonsense", isCancelled: { false }).topics.isEmpty)
    }
}

extension WorkBuddyTopicTests {
    func testWatchProjectPathMatrixPreservesCoarseAndVisibilityEvents() {
        for path in ["", "project", "project/", "project/file.jsonl", "project/topic.quickask", "project/topic.acp-session.json"] {
            XCTAssertTrue(AITopicManager.isWorkBuddyProjectEvent(path[...]), path)
        }
        for path in ["project/notes.txt", "project/Sessions/file.jsonl", "project/topic/subagents/child.jsonl", "project/shared/arbitrary.quickask"] {
            XCTAssertFalse(AITopicManager.isWorkBuddyProjectEvent(path[...]), path)
        }
    }
}
