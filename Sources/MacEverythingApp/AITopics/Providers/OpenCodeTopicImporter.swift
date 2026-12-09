import Foundation
import SQLite3

/// Reads OpenCode local sessions and messages read-only from opencode.db (or legacy JSON storage).
final class OpenCodeTopicImporter {
    private let index: AITopicIndex
    private let root: URL
    private let checkpoint: () throws -> Void
    private let files = FileManager.default
    private var complete = true

    init(index: AITopicIndex, root: URL, checkpoint: @escaping () throws -> Void) {
        self.index = index; self.root = root; self.checkpoint = checkpoint
    }

    func refresh(metadataOnly: Bool = false, progress: () -> Void) throws {
        try checkpoint()
        guard files.fileExists(atPath: root.path) else {
            try index.reconcile(provider: .opencode, topics: [], files: [])
            return
        }

        let dbURL = root.appendingPathComponent("opencode.db")
        if files.fileExists(atPath: dbURL.path) {
            try refreshSQLite(dbURL, metadataOnly: metadataOnly, progress: progress)
            return
        }

        let legacySessions = root.appendingPathComponent("storage/session")
        if files.fileExists(atPath: legacySessions.path) {
            try refreshLegacyJSON(storageRoot: root.appendingPathComponent("storage"), metadataOnly: metadataOnly, progress: progress)
            return
        }

        try index.reconcile(provider: .opencode, topics: [], files: [])
    }

    private func refreshSQLite(_ dbURL: URL, metadataOnly: Bool, progress: () -> Void) throws {
        let sql: AITopicSQL
        do {
            sql = try AITopicSQL.openReadOnlySource(dbURL)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            complete = false
            return
        }

        let tables: Set<String>
        do {
            tables = try sql.tables()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            complete = false
            return
        }
        guard tables.contains("session") else {
            if complete { try index.reconcile(provider: .opencode, topics: [], files: []) }
            return
        }

        // Optional project id -> worktree mapping.
        var projectPaths: [String: String] = [:]
        if tables.contains("project"), let projCols = try? sql.columns("project"), projCols.contains("id") {
            let pathCol = projCols.contains("worktree") ? "worktree" : (projCols.contains("directory") ? "directory" : "''")
            if let stmt = try? sql.prepare("SELECT id, COALESCE(\(pathCol), '') FROM project") {
                while (try? stmt.next()) == true {
                    let pid = stmt.text(0), path = stmt.text(1)
                    if !pid.isEmpty && !path.isEmpty { projectPaths[pid] = path }
                }
            }
        }

        let cols: Set<String>
        do {
            cols = try sql.columns("session")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            complete = false
            return
        }
        guard cols.contains("id") else { return }
        let col: (String, String) -> String = { cols.contains($0) ? "COALESCE(\($0), \($1))" : $1 }

        var sessions: [(topic: AITopic, stamp: String)] = []
        do {
            let query = """
                SELECT id,
                       \(col("title", "''")),
                       \(col("directory", "''")),
                       \(col("project_id", "''")),
                       \(col("parent_id", "''")),
                       \(col("time_updated", "0")),
                       \(col("time_created", "0")),
                       \(col("time_archived", "0"))
                FROM session
                """
            let stmt = try sql.prepare(query)
            while try stmt.next() {
                try checkpoint()
                let id = stmt.text(0)
                guard !id.isEmpty else { continue }
                let parentID = stmt.text(4)
                if !parentID.isEmpty { continue } // Skip subagent sessions.

                let title = AITopicTranscript.snippet(stmt.text(1), limit: 120)
                let directory = stmt.text(2)
                let projectID = stmt.text(3)
                let project = !directory.isEmpty ? directory : (projectPaths[projectID] ?? "")
                let updatedRaw = stmt.double(5)
                let createdRaw = stmt.double(6)
                let archivedRaw = stmt.double(7)
                let tsRaw = updatedRaw > 0 ? updatedRaw : createdRaw
                let modified = tsRaw > 100_000_000_000 ? tsRaw / 1000.0 : (tsRaw > 0 ? tsRaw : AITopicTranscript.modified(dbURL))
                let archived = archivedRaw > 0

                let topic = AITopic(
                    id: id,
                    provider: .opencode,
                    title: title,
                    project: project,
                    modified: modified,
                    transcript: dbURL.path,
                    archived: archived,
                    excerpt: ""
                )
                let stamp = "oc1:\(id):\(Int64(tsRaw))"
                sessions.append((topic, stamp))
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            complete = false
        }

        var liveKeys = Set<String>()
        try index.transaction {
            for i in sessions.indices {
                try checkpoint()
                let cached = try index.topic(sessions[i].topic.key)
                if sessions[i].topic.title.isEmpty { sessions[i].topic.title = cached?.title ?? "" }
                if sessions[i].topic.excerpt.isEmpty { sessions[i].topic.excerpt = cached?.excerpt ?? "" }
                try index.upsert(sessions[i].topic)
                liveKeys.insert(sessions[i].topic.key)
            }
        }
        if complete {
            try index.reconcile(provider: .opencode, topics: liveKeys, files: [])
        }
        progress()
        if metadataOnly { return }

        let partTable = tables.contains("part") ? "part" : (tables.contains("session_part") ? "session_part" : nil)
        let msgTable = tables.contains("message") ? "message" : (tables.contains("session_message") ? "session_message" : nil)
        guard partTable != nil || msgTable != nil else { return }

        enum MessageQueryMode { case part(AITopicStatement), message(AITopicStatement) }
        let queryMode: MessageQueryMode?
        do {
            if let partTable {
                let partCols = try sql.columns(partTable)
                if partCols.contains("session_id"), partCols.contains("data") {
                    let idExpr = partCols.contains("id") ? "id" : "rowid"
                    let orderCol = partCols.contains("time_created") ? "time_created ASC, \(idExpr) ASC" : "\(idExpr) ASC"
                    queryMode = .part(try sql.prepare("SELECT \(idExpr), data FROM \(partTable) WHERE session_id = ? ORDER BY \(orderCol)"))
                } else { queryMode = nil }
            } else if let msgTable {
                let msgCols = try sql.columns(msgTable)
                if msgCols.contains("session_id"), msgCols.contains("data") {
                    let idExpr = msgCols.contains("id") ? "id" : "rowid"
                    let orderCol = msgCols.contains("time_created") ? "time_created ASC, \(idExpr) ASC" : "\(idExpr) ASC"
                    queryMode = .message(try sql.prepare("SELECT \(idExpr), data FROM \(msgTable) WHERE session_id = ? ORDER BY \(orderCol)"))
                } else { queryMode = nil }
            } else { queryMode = nil }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return
        }
        guard let queryMode else { return }

        sessions.sort { $0.topic.modified > $1.topic.modified }
        for var entry in sessions {
            try checkpoint()
            let cursorPath = "opencode:\(entry.topic.id)"
            if let existing = try index.cursor(cursorPath), existing.identity == entry.stamp {
                continue
            }

            var messages: [(key: String, body: String, user: Bool)] = []
            var readFailed = false
            switch queryMode {
            case .part(let stmt):
                sqlite3_reset(stmt.handle); sqlite3_clear_bindings(stmt.handle)
                stmt.bind([entry.topic.id])
                do {
                    while try stmt.next() {
                        try checkpoint()
                        let pid = stmt.text(0)
                        let raw = stmt.text(1)
                        guard let data = raw.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              (obj["type"] as? String) == "text",
                              let text = obj["text"] as? String else { continue }
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }
                        let role = (obj["role"] as? String) ?? ""
                        messages.append((key: "oc:\(pid)", body: trimmed, user: role == "user"))
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { readFailed = true }
            case .message(let stmt):
                sqlite3_reset(stmt.handle); sqlite3_clear_bindings(stmt.handle)
                stmt.bind([entry.topic.id])
                do {
                    while try stmt.next() {
                        try checkpoint()
                        let mid = stmt.text(0)
                        let raw = stmt.text(1)
                        guard let data = raw.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        let role = obj["role"] as? String ?? ""
                        let body = AITopicTranscript.text(obj["content"] ?? obj["text"]).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !body.isEmpty else { continue }
                        messages.append((key: "oc:\(mid)", body: body, user: role == "user"))
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { readFailed = true }
            }
            if readFailed { continue }

            try index.transaction {
                try index.removeMessages(entry.topic.key, prefix: "oc:")
                for msg in messages {
                    try index.message(entry.topic.key, key: msg.key, body: msg.body)
                    if entry.topic.title.isEmpty && msg.user {
                        entry.topic.title = AITopicTranscript.snippet(msg.body, limit: 120)
                    }
                    if entry.topic.excerpt.isEmpty {
                        entry.topic.excerpt = AITopicTranscript.snippet(msg.body, limit: 220)
                    }
                }
                if entry.topic.title.isEmpty, let first = messages.first {
                    entry.topic.title = AITopicTranscript.snippet(first.body, limit: 120)
                }
                try index.upsert(entry.topic)
                try index.cursor(cursorPath, identity: entry.stamp, offset: Int64(messages.count), topic: entry.topic.key, kind: "opencode")
            }
            progress()
        }
    }

    private func refreshLegacyJSON(storageRoot: URL, metadataOnly: Bool, progress: () -> Void) throws {
        let sessionRoot = storageRoot.appendingPathComponent("session")
        var sessions: [(topic: AITopic, url: URL, stamp: String)] = []
        var enumFailed = false
        if let enumerator = files.enumerator(at: sessionRoot, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles], errorHandler: { _, _ in
            enumFailed = true
            return true
        }) {
            for case let url as URL in enumerator where url.pathExtension == "json" {
                try checkpoint()
                guard let data = try? Data(contentsOf: url),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let id = obj["id"] as? String, !id.isEmpty else { continue }
                if let parent = obj["parentID"] as? String, !parent.isEmpty { continue }
                let title = AITopicTranscript.snippet(obj["title"] as? String ?? "", limit: 120)
                let project = (obj["directory"] as? String) ?? ""
                let timeObj = obj["time"] as? [String: Any]
                let modified = AITopicTranscript.parseTimestamp(timeObj?["updated"], allowNumericString: true)
                    ?? AITopicTranscript.parseTimestamp(timeObj?["created"], allowNumericString: true)
                    ?? AITopicTranscript.modified(url)
                let archived = timeObj?["archived"] != nil
                let topic = AITopic(id: id, provider: .opencode, title: title, project: project, modified: modified, transcript: url.path, archived: archived)
                sessions.append((topic, url, "ocjson2:\(id):\(Int64((modified * 1000).rounded()))"))
            }
        }

        var liveKeys = Set<String>()
        try index.transaction {
            for i in sessions.indices {
                try checkpoint()
                let cached = try index.topic(sessions[i].topic.key)
                if sessions[i].topic.title.isEmpty { sessions[i].topic.title = cached?.title ?? "" }
                if sessions[i].topic.excerpt.isEmpty { sessions[i].topic.excerpt = cached?.excerpt ?? "" }
                try index.upsert(sessions[i].topic)
                liveKeys.insert(sessions[i].topic.key)
            }
        }
        if !enumFailed {
            try index.reconcile(provider: .opencode, topics: liveKeys, files: [])
        }
        progress()
        if metadataOnly { return }

        let msgRoot = storageRoot.appendingPathComponent("message")
        let partRoot = storageRoot.appendingPathComponent("part")
        sessions.sort { $0.topic.modified > $1.topic.modified }
        for var entry in sessions {
            try checkpoint()
            let cursorPath = "opencode:\(entry.topic.id)"
            if let existing = try index.cursor(cursorPath), existing.identity == entry.stamp { continue }
            let msgDir = msgRoot.appendingPathComponent(entry.topic.id)
            let msgFiles = ((try? files.contentsOfDirectory(at: msgDir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            var messages: [(key: String, body: String, user: Bool)] = []
            for mURL in msgFiles {
                try checkpoint()
                guard let data = try? Data(contentsOf: mURL),
                      let mObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let mid = mObj["id"] as? String else { continue }
                let isUser = (mObj["role"] as? String) == "user"
                let pDir = partRoot.appendingPathComponent(mid)
                let pFiles = ((try? files.contentsOfDirectory(at: pDir, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.pathExtension == "json" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                var chunks: [String] = []
                for pURL in pFiles {
                    guard let pData = try? Data(contentsOf: pURL),
                          let pObj = try? JSONSerialization.jsonObject(with: pData) as? [String: Any],
                          (pObj["type"] as? String) == "text",
                          let text = pObj["text"] as? String else { continue }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { chunks.append(trimmed) }
                }
                let joined = chunks.joined(separator: "\n")
                if !joined.isEmpty { messages.append((key: "oc:\(mid)", body: joined, user: isUser)) }
            }
            try index.transaction {
                try index.removeMessages(entry.topic.key, prefix: "oc:")
                for msg in messages {
                    try index.message(entry.topic.key, key: msg.key, body: msg.body)
                    if entry.topic.title.isEmpty && msg.user { entry.topic.title = AITopicTranscript.snippet(msg.body, limit: 120) }
                    if entry.topic.excerpt.isEmpty { entry.topic.excerpt = AITopicTranscript.snippet(msg.body, limit: 220) }
                }
                if entry.topic.title.isEmpty, let first = messages.first {
                    entry.topic.title = AITopicTranscript.snippet(first.body, limit: 120)
                }
                try index.upsert(entry.topic)
                try index.cursor(cursorPath, identity: entry.stamp, offset: Int64(messages.count), topic: entry.topic.key, kind: "opencode")
            }
            progress()
        }
    }
}
