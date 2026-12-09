import Foundation
import SQLite3

/// Reads Cursor local composer conversations from globalStorage/state.vscdb read-only.
final class CursorTopicImporter {
    private struct SessionMeta {
        var topic: AITopic
        var bubbleIDs: [String]
        var inlineMessages: [(key: String, body: String, user: Bool)]
        var stamp: String
    }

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
        let dbURL = root.appendingPathComponent("User/globalStorage/state.vscdb")
        guard files.fileExists(atPath: dbURL.path) else {
            try index.reconcile(provider: .cursor, topics: [], files: [])
            return
        }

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
        guard tables.contains("cursorDiskKV") else {
            if complete { try index.reconcile(provider: .cursor, topics: [], files: []) }
            return
        }

        var sessions: [SessionMeta] = []
        do {
            let stmt = try sql.prepare("SELECT key, value FROM cursorDiskKV WHERE key >= 'composerData:' AND key < 'composerData;'")
            while try stmt.next() {
                try checkpoint()
                let key = stmt.text(0)
                guard key.hasPrefix("composerData:") else { continue }
                let fallbackID = String(key.dropFirst("composerData:".count))
                guard let valueBytes = sqlite3_column_blob(stmt.handle, 1) else { continue }
                let valueLen = Int(sqlite3_column_bytes(stmt.handle, 1))
                guard valueLen > 0 else { continue }
                let data = Data(bytes: valueBytes, count: valueLen)
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let id = (json["composerId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackID
                guard !id.isEmpty else { continue }

                let rawName = (json["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let modified = AITopicTranscript.parseTimestamp(json["lastUpdatedAt"], allowNumericString: true)
                    ?? AITopicTranscript.parseTimestamp(json["createdAt"], allowNumericString: true)
                    ?? AITopicTranscript.modified(dbURL)
                let archived = (json["isArchived"] as? Bool) == true
                let project = Self.extractProjectPath(from: json)

                var bubbleIDs: [String] = []
                if let headers = json["fullConversationHeadersOnly"] as? [[String: Any]] {
                    bubbleIDs.reserveCapacity(headers.count)
                    for header in headers {
                        if let bid = header["bubbleId"] as? String, !bid.isEmpty {
                            bubbleIDs.append(bid)
                        }
                    }
                }
                var inlineMessages: [(key: String, body: String, user: Bool)] = []
                if bubbleIDs.isEmpty, let conv = json["conversation"] as? [[String: Any]] {
                    for (idx, item) in conv.enumerated() {
                        let text = Self.extractBubbleText(item)
                        guard !text.isEmpty else { continue }
                        let bid = (item["bubbleId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? String(idx)
                        let typeCode = (item["type"] as? NSNumber)?.intValue ?? 0
                        inlineMessages.append((key: "cur:\(bid)", body: text, user: typeCode == 1))
                    }
                }

                // Skip completely empty draft sessions that have neither title nor messages.
                if rawName.isEmpty && bubbleIDs.isEmpty && inlineMessages.isEmpty { continue }

                let topic = AITopic(
                    id: id,
                    provider: .cursor,
                    title: AITopicTranscript.snippet(rawName, limit: 120),
                    project: project,
                    modified: modified,
                    transcript: dbURL.path,
                    archived: archived,
                    excerpt: ""
                )
                let stamp = "cur2:\(id):\(Int64((modified * 1000).rounded())):\(bubbleIDs.count):\(inlineMessages.count)"
                sessions.append(SessionMeta(topic: topic, bubbleIDs: bubbleIDs, inlineMessages: inlineMessages, stamp: stamp))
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
            try index.reconcile(provider: .cursor, topics: liveKeys, files: [])
        }
        progress()
        if metadataOnly { return }

        sessions.sort { $0.topic.modified > $1.topic.modified }
        let bubbleStmt: AITopicStatement?
        do {
            bubbleStmt = try sql.prepare("SELECT value FROM cursorDiskKV WHERE key = ?")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            bubbleStmt = nil
        }
        for var session in sessions {
            try checkpoint()
            let cursorPath = "cursor:\(session.topic.id)"
            if let existing = try index.cursor(cursorPath), existing.identity == session.stamp {
                continue
            }
            var messages: [(key: String, body: String, user: Bool)] = []
            if !session.bubbleIDs.isEmpty {
                guard let bubbleStmt else { continue }
                var readFailed = false
                for bid in session.bubbleIDs {
                    try checkpoint()
                    sqlite3_reset(bubbleStmt.handle)
                    bubbleStmt.bind(["bubbleId:\(session.topic.id):\(bid)"])
                    let hasRow: Bool
                    do {
                        hasRow = try bubbleStmt.next()
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        readFailed = true
                        break
                    }
                    guard hasRow,
                          let raw = sqlite3_column_blob(bubbleStmt.handle, 0) else { continue }
                    let len = Int(sqlite3_column_bytes(bubbleStmt.handle, 0))
                    guard len > 0 else { continue }
                    let data = Data(bytes: raw, count: len)
                    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    let text = Self.extractBubbleText(obj)
                    guard !text.isEmpty else { continue }
                    let typeCode = (obj["type"] as? NSNumber)?.intValue ?? 0
                    messages.append((key: "cur:\(bid)", body: text, user: typeCode == 1))
                }
                if readFailed { continue }
            } else {
                messages = session.inlineMessages
            }

            try index.transaction {
                try index.removeMessages(session.topic.key, prefix: "cur:")
                for msg in messages {
                    try index.message(session.topic.key, key: msg.key, body: msg.body)
                    if session.topic.title.isEmpty && msg.user {
                        session.topic.title = AITopicTranscript.snippet(msg.body, limit: 120)
                    }
                    if session.topic.excerpt.isEmpty {
                        session.topic.excerpt = AITopicTranscript.snippet(msg.body, limit: 220)
                    }
                }
                if session.topic.title.isEmpty, let first = messages.first {
                    session.topic.title = AITopicTranscript.snippet(first.body, limit: 120)
                }
                try index.upsert(session.topic)
                try index.cursor(cursorPath, identity: session.stamp, offset: Int64(messages.count), topic: session.topic.key, kind: "cursor")
            }
            progress()
        }
    }

    private static func extractBubbleText(_ object: [String: Any]) -> String {
        for field in ["text", "rawText"] {
            if let s = object[field] as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        if let rich = object["richText"] as? String, !rich.isEmpty,
           let data = rich.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let extracted = extractLexicalText(parsed).trimmingCharacters(in: .whitespacesAndNewlines)
            if !extracted.isEmpty { return extracted }
        }
        return ""
    }

    private static func extractLexicalText(_ node: Any) -> String {
        if let dict = node as? [String: Any] {
            if let text = dict["text"] as? String { return text }
            if let root = dict["root"] { return extractLexicalText(root) }
            if let children = dict["children"] as? [Any] {
                return children.map(extractLexicalText).filter { !$0.isEmpty }.joined(separator: "\n")
            }
        } else if let array = node as? [Any] {
            return array.map(extractLexicalText).filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return ""
    }

    private static func extractProjectPath(from json: [String: Any]) -> String {
        for key in ["workspacePath", "workspaceUri", "projectPath", "cwd"] {
            if let path = json[key] as? String, !path.isEmpty {
                if let url = URL(string: path), url.isFileURL { return url.path }
                if path.hasPrefix("/") { return path }
            }
        }
        if let uris = json["workspaceUris"] as? [String], let first = uris.first {
            if let url = URL(string: first), url.isFileURL { return url.path }
            if first.hasPrefix("/") { return first }
        }
        return ""
    }
}
