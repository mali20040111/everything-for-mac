import Foundation

/// The desktop database owns visibility. Orphan logs and nested subagents are never imported.
final class WorkBuddyTopicImporter {
    private struct Log { let url: URL; let sessionID: String }
    private struct LoadedTopic { var topic: AITopic; let log: Log?; let listingComplete: Bool }
    private let index: AITopicIndex
    private let roots: [URL]
    private let checkpoint: () throws -> Void
    private let files = FileManager.default

    convenience init(index: AITopicIndex, root: URL, checkpoint: @escaping () throws -> Void) {
        self.init(index: index, roots: [root], checkpoint: checkpoint)
    }

    init(index: AITopicIndex, roots: [URL], checkpoint: @escaping () throws -> Void) {
        self.index = index; self.roots = roots; self.checkpoint = checkpoint
    }

    private func children(_ url: URL, complete: inout Bool) -> [URL] {
        do { return try files.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]) }
        catch {
            let error = error as NSError
            if error.domain != NSCocoaErrorDomain || ![NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { complete = false }
            return []
        }
    }

    static func account(in root: URL) -> String? {
        // This is WorkBuddy's small, noncredential UI cache, not its encrypted authentication store.
        let url = root.appendingPathComponent("storage/skeleton/account-snapshot.json")
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4096,
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let primary = object["primary"] as? [String: Any], primary["version"] as? Int == 1,
              let uid = primary["uid"] as? String, !uid.isEmpty,
              primary["nickname"] is String, primary["type"] is String,
              let saved = primary["savedAt"] as? Double, saved.isFinite,
              Date().timeIntervalSince1970 * 1000 - saved <= 30 * 86400 * 1000 else { return nil }
        return uid
    }

    static func desktopScheme(
        for root: URL,
        application: ((String) -> URL?)? = nil
    ) -> String {
        let name = root.lastPathComponent.lowercased()
        if name.contains("workbuddy-ai") { return "workbuddy-ai" }
        if name == ".workbuddy" { return "" }
        // Custom WORKBUDDY_CONFIG_DIR: infer international edition when only WorkBuddy AI is installed.
        let hasCN: Bool
        let hasAI: Bool
        if let application {
            hasCN = AITopicInstallation.applicationURL(forBundleID: "com.tencent.workbuddy.mac", application: application) != nil
            hasAI = AITopicInstallation.applicationURL(forBundleID: "com.workbuddy.workbuddy-ai", application: application) != nil
        } else {
            hasCN = AITopicInstallation.applicationURL(forBundleID: "com.tencent.workbuddy.mac") != nil
            hasAI = AITopicInstallation.applicationURL(forBundleID: "com.workbuddy.workbuddy-ai") != nil
        }
        return (!hasCN && hasAI) ? "workbuddy-ai" : ""
    }

    static func accountScope(in roots: [URL]) -> String? {
        var entries: [String] = []
        for root in roots {
            if let uid = account(in: root) {
                entries.append(root.standardizedFileURL.path + "=" + uid)
            }
        }
        return entries.isEmpty ? nil : entries.joined(separator: "\n")
    }

    func refresh(metadataOnly: Bool = false, progress: () -> Void) throws {
        try checkpoint()
        let activeRoots: [(root: URL, uid: String)] = roots.compactMap { root in
            guard let uid = Self.account(in: root) else { return nil }
            return (root, uid)
        }
        let scope = activeRoots.map { $0.root.standardizedFileURL.path + "=" + $0.uid }.joined(separator: "\n")
        try index.synchronizeScope(scope, provider: .workbuddy)
        guard !activeRoots.isEmpty else {
            // Logout, expired account hints and damaged snapshots must not expose another account's cache.
            try index.reconcile(provider: .workbuddy, topics: [], files: [])
            return
        }
        var loadedByKey: [String: LoadedTopic] = [:]
        var orderedKeys: [String] = []
        var databaseError: Error?
        var failedEditions = Set<String>(), editionOrder: [String: Int] = [:]
        var allListingsComplete = true
        for (order, entry) in activeRoots.enumerated() {
            let (root, uid) = entry
            try checkpoint()
            let database = root.appendingPathComponent("workbuddy.db")
            let desktopID = Self.desktopScheme(for: root)
            editionOrder[desktopID] = order
            var rootTopics: [AITopic] = []
            do {
                // Absence means no sessions; a permissions/I/O failure is not proof of deletion.
                do { _ = try database.resourceValues(forKeys: [.isRegularFileKey]) }
                catch let e as NSError where e.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(e.code) { continue }
                let source = try AITopicSQL.openReadOnlySource(database)
                let columns = try source.columns("sessions")
                guard ["id", "cwd", "user_id", "title", "status", "created_at", "updated_at", "deleted_at"].allSatisfy(columns.contains) else {
                    throw AITopicError.database("Unsupported WorkBuddy session database")
                }
                let column: (String, String) -> String = { columns.contains($0) ? "COALESCE(\($0),\($1))" : $1 }
                // Local desktop conversations only. Cloud tombstones have different semantics and are not logs.
                let transport = columns.contains("transport") ? "AND transport='local'" : ""
                let statement = try source.prepare("""
                    SELECT id,cwd,COALESCE(NULLIF(\(column("custom_title", "''")),''),title,''),
                      MAX(updated_at,\(column("last_activity_at", "0")),created_at),status,\(column("session_settings", "''"))
                    FROM sessions WHERE deleted_at IS NULL AND (user_id=? OR user_id='') \(transport)
                    ORDER BY updated_at DESC
                    """)
                statement.bind([uid])
                while try statement.next() {
                    try checkpoint()
                    let id = statement.text(0)
                    guard id.range(of: "^[A-Za-z0-9_-]{1,256}$", options: .regularExpression) != nil else { continue }
                    let settings = statement.text(5)
                    if !settings.isEmpty {
                        guard let value = try? JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: Any] else { continue }
                        if (value["conversationTags"] as? [String: Any])?["wbQuickAsk"] as? String == "1" { continue }
                    }
                    rootTopics.append(AITopic(id: id, provider: .workbuddy,
                        title: String(statement.text(2).prefix(120)).replacingOccurrences(of: "\n", with: " "),
                        project: statement.text(1), modified: statement.double(3) / 1000,
                        desktopID: desktopID,
                        archived: statement.text(4).lowercased() == "archived"))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedEditions.insert(desktopID)
                databaseError = databaseError ?? error
                continue
            }
            var listingComplete = true
            var logs: [String: Log] = [:], aliases: [String: Log] = [:], quickAsk = Set<String>()
            for project in children(root.appendingPathComponent("projects"), complete: &listingComplete) where (try? project.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                for url in children(project, complete: &listingComplete) {
                    try checkpoint()
                    if url.pathExtension == "quickask" { quickAsk.insert(url.deletingPathExtension().lastPathComponent) }
                    if url.lastPathComponent.hasSuffix(".acp-session.json"),
                       let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4096,
                       let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let alias = object["acpSessionId"] as? String,
                       alias.range(of: "^[A-Za-z0-9_-]{1,256}$", options: .regularExpression) != nil {
                        let file = project.appendingPathComponent(alias + ".jsonl")
                        if Self.isRegularLog(file) {
                            let id = String(url.lastPathComponent.dropLast(".acp-session.json".count))
                            aliases[id] = Log(url: file, sessionID: alias)
                        }
                    }
                    guard url.pathExtension == "jsonl" else { continue }
                    guard Self.isRegularLog(url) else { continue }
                    let id = url.deletingPathExtension().lastPathComponent
                    if let old = logs[id], Self.modified(old.url) >= Self.modified(url) { continue }
                    logs[id] = Log(url: url, sessionID: id)
                }
            }
            if !listingComplete { allListingsComplete = false }
            for (id, alias) in aliases where logs[id] == nil { logs[id] = alias }
            rootTopics.removeAll { quickAsk.contains($0.id) }
            for topic in rootTopics {
                let entry = LoadedTopic(topic: topic, log: logs[topic.id], listingComplete: listingComplete)
                if let existing = loadedByKey[topic.key] {
                    if topic.modified >= existing.topic.modified {
                        loadedByKey[topic.key] = entry
                    }
                } else {
                    orderedKeys.append(topic.key)
                    loadedByKey[topic.key] = entry
                }
            }
        }
        var liveKeys = Set(loadedByKey.keys), seen = Set<String>()
        // Keep only the failed edition's last good view, including title-only rows that have
        // no cursor. The stored desktop scheme identifies the edition even after restart.
        for edition in failedEditions {
            let previous = try index.sql.prepare("""
                SELECT t.id,t.modified,c.path FROM topics t LEFT JOIN topic_cursors c ON c.topic=t.pk AND c.kind='file'
                WHERE t.provider='workbuddy' AND t.desktop=?
                """)
            previous.bind([edition])
            while try previous.next() {
                try checkpoint()
                let key = previous.text(0)
                if let healthy = loadedByKey[key] {
                    // If both editions contain the same session ID, respect the normal newest-wins rule.
                    let oldModified = previous.double(1)
                    if healthy.topic.modified > oldModified ||
                        (healthy.topic.modified == oldModified && editionOrder[healthy.topic.desktopID, default: 0] >= editionOrder[edition, default: 0]) { continue }
                    loadedByKey.removeValue(forKey: key)
                }
                liveKeys.insert(key)
                let path = previous.text(2)
                if !path.isEmpty { seen.insert(path) }
            }
        }
        var items = orderedKeys.compactMap { loadedByKey[$0] }
        try index.transaction {
            for i in items.indices {
                try checkpoint()
                var topic = items[i].topic
                // A title-only record with a complete directory listing needs no cache lookup.
                let cached = items[i].log != nil || !items[i].listingComplete ? try index.topic(topic.key) : nil
                if let log = items[i].log {
                    topic.transcript = log.url.path; seen.insert(log.url.path)
                    if cached?.desktopID == topic.desktopID { topic.excerpt = cached?.excerpt ?? "" }
                } else if !items[i].listingComplete, let cached, cached.desktopID == topic.desktopID {
                    // A partial file listing only protects visible sessions from this specific root.
                    topic.transcript = cached.transcript; topic.excerpt = cached.excerpt
                    if !topic.transcript.isEmpty { seen.insert(topic.transcript) }
                }
                items[i].topic = topic
                try index.upsert(topic)
            }
            try index.reconcile(provider: .workbuddy, topics: liveKeys, files: seen)
        }
        progress()
        if metadataOnly {
            if let databaseError { throw databaseError }
            if !allListingsComplete { throw AITopicError.database("Cannot read some WorkBuddy conversation files") }
            return
        }
        var damaged = !allListingsComplete
        for item in items {
            try checkpoint()
            guard let log = item.log else { continue }
            var topic = item.topic
            do { try importLog(log.url, sessionID: log.sessionID, topic: &topic) }
            catch is CancellationError { throw CancellationError() }
            catch { damaged = true }
            progress()
        }
        if let databaseError { throw databaseError }
        if damaged { throw AITopicError.database("Cannot read some WorkBuddy conversation files") }
    }

    private func importLog(_ url: URL, sessionID: String, topic: inout AITopic) throws {
        let attributes = try files.attributesOfItem(atPath: url.path)
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.stringValue ?? "0"
        let stamp = String((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        let previous = try index.cursor(url.path)
        var offset = 0
        var matchedEmpty = false
        if let cursor = previous {
            let fields = cursor.identity.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if fields.count == 7, fields[0] == "workbuddy3", fields[1] == inode,
               let head = Int(fields[2]), let tail = Int(fields[4]), let end = Int(exactly: cursor.offset),
               head >= 0, tail >= 0, end >= tail, data.count >= end, data.count >= head,
               Self.hash(data.prefix(head)) == fields[3], Self.hash(data[(end - tail)..<end]) == fields[5],
               data.count > end || fields[6] == stamp {
                offset = end
                if end == 0 && data.isEmpty { matchedEmpty = true }
            }
        }
        guard !matchedEmpty && (offset != data.count || offset == 0) else { return }
        func records(from start: Int) throws -> (objects: [[String: Any]], end: Int) {
            var objects: [[String: Any]] = [], position = start
            while position < data.count, let end = data[position...].firstIndex(of: 10) {
                try checkpoint()
                let line = data[position..<end]
                if !line.isEmpty {
                    guard let object = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], object["type"] is String else {
                        throw AITopicError.database("Invalid WorkBuddy conversation record")
                    }
                    let savedSession = object["sessionId"] as? String
                    if savedSession == nil || savedSession == topic.id || savedSession == sessionID {
                        var node = object.filter { ["type", "id", "parentId", "logicalParentId", "role", "sessionId", "status", "providerData", "isMeta"].contains($0.key) }
                        if object["type"] as? String == "message" { node["content"] = AITopicTranscript.text(object["content"]) }
                        objects.append(node)
                    }
                }
                position = end + 1
            }
            return (objects, position)
        }
        var parsed = try records(from: offset)
        if offset > 0, parsed.objects.contains(where: {
            $0["type"] as? String == "resend-fork-notice" ||
                ($0["type"] as? String == "message" && $0["role"] as? String == "user") ||
                ($0["providerData"] as? [String: Any])?["contentFilterNotice"] as? Bool == true
        }) {
            // New user branches and tombstones can invalidate older keys; ordinary assistant appends stay incremental.
            offset = 0; parsed = try records(from: 0)
        }
        let position = parsed.end
        try index.transaction {
            if offset == 0 { try index.removeMessages(topic.key, prefix: "file:"); topic.excerpt = "" }
            let active = offset == 0 ? WorkBuddyReplay.activeIndices(parsed.objects) : Set(parsed.objects.indices)
            for i in parsed.objects.indices where active.contains(i) {
                try checkpoint()
                let object = parsed.objects[i]
                guard object["type"] as? String == "message", let id = object["id"] as? String, !id.isEmpty,
                      let savedSession = object["sessionId"] as? String, savedSession == topic.id || savedSession == sessionID else { continue }
                let body = WorkBuddyReplay.text(object)
                try index.message(topic.key, key: "file:" + id, body: body)
                if topic.excerpt.isEmpty { topic.excerpt = String(body.prefix(220)) }
            }
            if offset == 0, previous != nil, position < data.count {
                throw AITopicError.database("Incomplete replacement WorkBuddy conversation log")
            }
            try index.upsert(topic)
            let head = min(512, position), tail = min(512, position)
            let identity = ["workbuddy3", inode, String(head), Self.hash(data.prefix(head)), String(tail), Self.hash(data[(position - tail)..<position]), stamp].joined(separator: ":")
            try index.cursor(url.path, identity: identity, offset: Int64(position), topic: topic.key, kind: "file")
        }
    }

    private static func hash(_ data: Data.SubSequence) -> String { AITopicTranscript.fnv1aHex(data) }
    private static func modified(_ url: URL) -> Double { AITopicTranscript.modified(url) }
    private static func isRegularLog(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }
}
