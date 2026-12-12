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

    func testLocalIPCServerSupportsFilesKindFilter() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingIPCFiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Editor.app"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("deck.pages"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: root.appendingPathComponent("notes.txt"))
        try Data("all:".utf8).write(to: root.appendingPathComponent("Makefile"))

        let config = IndexConfig(rootPath: root.path)
        let store = IndexStore(scan: try XCTUnwrap(Scanner(config: config).run()), config: config)
        let source = SearchSource(id: "startup", displayName: "", isOnline: true, store: store)

        let suite = "maceverything-ipcfiles-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "aiTopicsEnabled")
        let manager = AITopicManager(defaults: defaults, url: root.appendingPathComponent("topics.sqlite"), locations: .init(home: root), detectProviders: { [] })
        defer { manager.stop() }

        let sockPath = "/tmp/ev-ipc-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(sockPath) }
        let server = LocalIPCServer(socketPath: sockPath, sourcesProvider: { [source] }, topics: manager)
        XCTAssertTrue(server.start())
        defer { server.stop() }

        func request(_ payload: [String: Any]) throws -> Set<String> {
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
            var data = try JSONSerialization.data(withJSONObject: payload)
            data.append(10)
            _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, data.count) }
            var buf = [UInt8](repeating: 0, count: 16_384)
            let n = Darwin.read(fd, &buf, buf.count)
            XCTAssertGreaterThan(n, 0)
            let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(buf.prefix(n))) as? [String: Any])
            XCTAssertEqual(reply["ok"] as? Bool, true)
            let result = try XCTUnwrap(reply["result"] as? [String: Any])
            let items = try XCTUnwrap(result["items"] as? [[String: Any]])
            return Set(items.compactMap { $0["name"] as? String })
        }

        let expectedFiles: Set<String> = ["notes.txt", "Makefile", "deck.pages"]
        XCTAssertEqual(try request(["method": "search_files", "params": ["query": "", "kind": "file"]]), expectedFiles)
        XCTAssertEqual(try request(["method": "search_files", "params": ["query": "e", "kind": "files"]]), expectedFiles)
        XCTAssertEqual(try request(["method": "recent_files", "params": ["kind": "file"]]), expectedFiles)
    }

    func testAITopicFileWatcherIgnoresUnrelatedDirectoryFilesLikeSHM() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingWatcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = root.appendingPathComponent("state_5.sqlite")
        let wal = root.appendingPathComponent("state_5.sqlite-wal")
        let shm = root.appendingPathComponent("state_5.sqlite-shm")
        let unrelated = root.appendingPathComponent("logs_2.sqlite-wal")
        try Data("db".utf8).write(to: db)

        let queue = DispatchQueue(label: "test.watcher.shm")
        let lock = NSLock()
        var fires = 0
        let watcher = AITopicFileWatcher(directories: [root.path], files: [db.path, wal.path], queue: queue) {
            lock.lock(); fires += 1; lock.unlock()
        }
        defer { watcher.stop() }

        // Creating and modifying -shm or unrelated sibling files must NOT fire the watcher.
        try Data("shm1".utf8).write(to: shm)
        try Data("shm2".utf8).write(to: shm)
        try Data("log1".utf8).write(to: unrelated)
        Thread.sleep(forTimeInterval: 0.25)
        lock.lock(); let noisyFires = fires; lock.unlock()
        XCTAssertEqual(noisyFires, 0, "Sibling -shm / log files must not trigger DB watcher")

        // Creating the actual watched -wal file MUST fire the watcher.
        try Data("wal1".utf8).write(to: wal)
        let deadline = Date().addingTimeInterval(2.0)
        var targetFires = 0
        while Date() < deadline {
            lock.lock(); targetFires = fires; lock.unlock()
            if targetFires > 0 { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertGreaterThan(targetFires, 0, "Creating a watched -wal file must fire watcher")
    }

    func testAITopicManagerLiveSyncOffKeepsTopicsSearchableAndAllowsManualSync() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingLiveSync-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let project = home.appendingPathComponent(".claude/projects/demo")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let id1 = UUID().uuidString.lowercased()
        let row1 = try JSONSerialization.data(withJSONObject: ["type": "user", "message": ["content": "initial-topic-alpha"]]) + Data([10])
        try row1.write(to: project.appendingPathComponent("\(id1).jsonl"))

        let suite = "maceverything-livesync-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "aiTopicsLiveSync")

        let dbURL = root.appendingPathComponent("index.sqlite")
        let manager = AITopicManager(defaults: defaults, url: dbURL, locations: .init(home: home), detectProviders: { [.claude] })
        manager.start()
        defer { manager.stop() }
        XCTAssertFalse(manager.liveSync)
        XCTAssertFalse(manager.indexing)

        // Manual sync imports existing topic even while liveSync is OFF.
        manager.syncNow()
        let deadline = Date().addingTimeInterval(4.0)
        while (manager.count != 1 || manager.indexing) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(manager.count, 1)
        let found = try manager.readSearch("initial-topic-alpha", isCancelled: { false })
        XCTAssertEqual(found.topics.map(\.id), [id1])
    }

    func testSettingsWindowTearsDownHostingControllerOnCloseAndReattachesOnPresent() {
        _ = NSApplication.shared
        let suite = "maceverything-settings-close-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = SettingsModel(snapshot: true, languageDefaults: defaults, preferences: defaults)
        let controller = SettingsWindowController(model: model)
        XCTAssertNotNil(controller.window?.contentViewController)

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))
        XCTAssertNil(controller.window?.contentViewController, "Closing Settings must detach SwiftUI hosting view to stop background layout churn")

        controller.present()
        XCTAssertNotNil(controller.window?.contentViewController)
        controller.window?.orderOut(nil)
    }

    func testFooterQuitButtonInvokesQuitAction() throws {
        _ = NSApplication.shared
        let controller = SearchViewController(snapshot: true)
        controller.view.frame = NSRect(x: 0, y: 0, width: 800, height: 560)
        controller.view.layoutSubtreeIfNeeded()
        let quitBtn = try XCTUnwrap(controller.footer.subviews.compactMap { $0 as? QuitButton }.first)
        var quitCount = 0
        controller.onQuit = { quitCount += 1 }
        quitBtn.performClick(nil)
        XCTAssertEqual(quitCount, 1)
    }

    func testPrivacyQuitTriggersRelaunchButExplicitAndScriptQuitsDoNot() {
        let app = "/Applications/Everything.app"
        XCTAssertTrue(AppDelegate.shouldRelaunchAfterQuitEvent(
            explicitQuit: false,
            senderBundleID: "com.apple.settings.PrivacySecurity.extension",
            senderPath: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/MacOS/SecurityPrivacyExtension",
            bundlePath: app
        ))
        XCTAssertTrue(AppDelegate.shouldRelaunchAfterQuitEvent(
            explicitQuit: false,
            senderBundleID: "com.apple.systempreferences",
            senderPath: "/System/Applications/System Settings.app/Contents/MacOS/System Settings",
            bundlePath: app
        ))
        XCTAssertTrue(AppDelegate.shouldRelaunchAfterQuitEvent(
            explicitQuit: false,
            senderBundleID: nil,
            senderPath: "/System/Library/PrivateFrameworks/TCC.framework/Support/tccd",
            bundlePath: app
        ))
        // Explicit user quit, osascript (install.sh), loginwindow (shutdown), and non-.app binaries must never relaunch.
        XCTAssertFalse(AppDelegate.shouldRelaunchAfterQuitEvent(
            explicitQuit: true,
            senderBundleID: "com.apple.systempreferences",
            senderPath: nil,
            bundlePath: app
        ))
        XCTAssertFalse(AppDelegate.shouldRelaunchAfterQuitEvent(
            explicitQuit: false,
            senderBundleID: nil,
            senderPath: "/usr/bin/osascript",
            bundlePath: app
        ))
        XCTAssertFalse(AppDelegate.shouldRelaunchAfterQuitEvent(
            explicitQuit: false,
            senderBundleID: "com.apple.loginwindow",
            senderPath: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow",
            bundlePath: app
        ))
        XCTAssertFalse(AppDelegate.shouldRelaunchAfterQuitEvent(
            explicitQuit: false,
            senderBundleID: "com.apple.systempreferences",
            senderPath: nil,
            bundlePath: "/tmp/maceverything-debug"
        ))
    }

    func testLoginItemManagerLaunchAgentPlistLifecycle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacEverythingLoginAgent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let plistURL = root.appendingPathComponent("com.mali.maceverything.plist")
        try LoginItemManager.writeLaunchAgent(at: plistURL, appPath: "/Applications/Everything.app")
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, "com.mali.maceverything")
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["KeepAlive"] as? Bool, false)
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/usr/bin/open", "-g", "-a", "/Applications/Everything.app"])

        try LoginItemManager.removeLaunchAgent(at: plistURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
    }

    func testPreviewDividerDragClampsPersistsAndResetsOnDoubleClick() {
        _ = NSApplication.shared
        let suite = "maceverything-divider-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let controller = SearchViewController(snapshot: false, preferences: defaults)
        controller.view.frame = NSRect(x: 0, y: 0, width: 1080, height: 620)
        controller.setState(nil)
        controller.setPreviewPaneVisible(true)
        controller.view.layoutSubtreeIfNeeded()

        let defaultListWidth = controller.results.frame.width
        XCTAssertGreaterThan(defaultListWidth, 600)

        // Dragging divider left widens the preview pane beyond the old 400pt cap.
        controller.resizePreviewSplit(toDividerX: 400)
        controller.persistPreviewSplitRatio()
        XCTAssertEqual(controller.results.frame.width, 400, accuracy: 2)
        XCTAssertNotNil(defaults.object(forKey: "previewPaneWidthRatio"))

        // Extreme left drag clamps to minListWidth (280pt).
        controller.resizePreviewSplit(toDividerX: 50)
        XCTAssertEqual(controller.results.frame.width, 280, accuracy: 2)

        // Extreme right drag clamps preview pane to minPreviewWidth (220pt).
        controller.resizePreviewSplit(toDividerX: 1050)
        XCTAssertEqual(controller.results.frame.width, 1080 - 220 - Theme.pixel(controller.view), accuracy: 2)

        // Reloading with persisted ratio restores the saved split width.
        controller.resizePreviewSplit(toDividerX: 460)
        controller.persistPreviewSplitRatio()
        let reloaded = SearchViewController(snapshot: false, preferences: defaults)
        reloaded.view.frame = NSRect(x: 0, y: 0, width: 1080, height: 620)
        reloaded.setState(nil)
        reloaded.setPreviewPaneVisible(true)
        reloaded.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(reloaded.results.frame.width, 460, accuracy: 2)

        // Double-clicking resets back to default and clears the stored preference.
        controller.resetPreviewSplit()
        XCTAssertNil(defaults.object(forKey: "previewPaneWidthRatio"))
        XCTAssertEqual(controller.results.frame.width, defaultListWidth, accuracy: 2)
    }
}
