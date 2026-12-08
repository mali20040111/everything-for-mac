import Foundation
import SQLite3

/// Reads Antigravity local conversation summaries and transcript logs read-only.
final class AntigravityTopicImporter {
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
            try index.reconcile(provider: .antigravity, topics: [], files: [])
            return
        }

        var byID: [String: AITopic] = [:]
        var excludedSubagents = Set<String>()
        let summariesDB = root.appendingPathComponent("conversation_summaries.db")
        if files.fileExists(atPath: summariesDB.path) {
            do {
                try loadSummariesDB(summariesDB, into: &byID, excludedSubagents: &excludedSubagents)
            } catch is CancellationError { throw CancellationError() }
            catch { complete = false }
        }

        // Supplement with annotation pbtxt files when summaries DB is absent or incomplete.
        let annotationsDir = root.appendingPathComponent("annotations")
        if byID.isEmpty, let items = try? files.contentsOfDirectory(at: annotationsDir, includingPropertiesForKeys: [.contentModificationDateKey], options: []) {
            for url in items where url.pathExtension == "pbtxt" {
                try checkpoint()
                let id = url.deletingPathExtension().lastPathComponent
                guard UUID(uuidString: id) != nil else { continue }
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                let title = Self.extractPbtxtTitle(text)
                let modified = Self.extractPbtxtSeconds(text) ?? AITopicTranscript.modified(url)
                byID[id] = AITopic(id: id, provider: .antigravity, title: title, project: "", modified: modified)
            }
        }

        // Discover transcript files in brain/<conversation-id>/.system_generated/logs/transcript.jsonl.
        let brainDir = root.appendingPathComponent("brain")
        var transcriptMap: [String: URL] = [:]
        if files.fileExists(atPath: brainDir.path) {
            do {
                let dirs = try files.contentsOfDirectory(at: brainDir, includingPropertiesForKeys: [.isDirectoryKey], options: [])
                for dir in dirs {
                    try checkpoint()
                    guard AITopicTranscript.isDirectory(dir) else { continue }
                    let id = dir.lastPathComponent
                    guard UUID(uuidString: id) != nil, !excludedSubagents.contains(id) else { continue }
                    let log = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                    if files.fileExists(atPath: log.path) {
                        if byID[id] == nil {
                            if Self.looksLikeSubagentTranscript(log) { continue }
                            byID[id] = AITopic(id: id, provider: .antigravity, title: "", project: "", modified: AITopicTranscript.modified(log), transcript: log.path)
                        }
                        transcriptMap[id] = log
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { complete = false }
        }

        var (topics, seenFiles) = try AITopicTranscript.upsertMerged(byID: byID, logFiles: transcriptMap, index: index, checkpoint: checkpoint)

        if complete {
            try index.reconcile(provider: .antigravity, topics: Set(topics.map(\.key)), files: seenFiles)
        }
        progress()
        if metadataOnly { return }

        topics.sort { $0.modified > $1.modified }
        for var topic in topics {
            try checkpoint()
            guard let log = transcriptMap[topic.id] else { continue }
            do { try importTranscript(log, topic: &topic) }
            catch is CancellationError { throw CancellationError() }
            catch { complete = false }
            progress()
        }
    }

    private func loadSummariesDB(_ url: URL, into byID: inout [String: AITopic], excludedSubagents: inout Set<String>) throws {
        // Antigravity may hold an active WAL lock; immutable read-only URI avoids lock contention.
        let sql: AITopicSQL
        if let direct = try? AITopicSQL(url, readOnly: true), (try? direct.tables().contains("conversation_summaries")) == true {
            sql = direct
        } else {
            let escaped = url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path
            sql = try AITopicSQL(uri: "file:\(escaped)?mode=ro&immutable=1")
        }
        guard try sql.tables().contains("conversation_summaries") else { return }
        let columns = try sql.columns("conversation_summaries")
        guard columns.contains("conversation_id") else { return }

        var archivedIDs = Set<String>()
        if (try? sql.tables().contains("conversations_fts")) == true,
           let archStmt = try? sql.prepare("SELECT DISTINCT conversation_id FROM conversations_fts WHERE archived != 0") {
            while (try? archStmt.next()) == true { archivedIDs.insert(archStmt.text(0)) }
        }

        let col: (String, String) -> String = { columns.contains($0) ? "COALESCE(\($0),\($1))" : $1 }
        let stmt = try sql.prepare("""
            SELECT conversation_id,\(col("title", "''")),\(col("preview", "''")),
                   \(col("last_modified_time", "''")),\(col("workspace_uris", "''")),
                   \(col("parent_conversation_id", "''")),\(col("nesting_depth", "0"))
            FROM conversation_summaries
            """)
        while try stmt.next() {
            try checkpoint()
            let id = stmt.text(0)
            guard !id.isEmpty else { continue }
            let parentID = stmt.text(5)
            let depth = stmt.int(6)
            // Skip nested subagent conversations and remember their IDs so brain/ scanning won't resurrect them.
            if !parentID.isEmpty || depth > 0 {
                excludedSubagents.insert(id)
                continue
            }
            let title = AITopicTranscript.snippet(stmt.text(1), limit: 120)
            let preview = AITopicTranscript.snippet(stmt.text(2), limit: 220)
            let modified = AITopicTranscript.parseTimestamp(stmt.text(3), allowNumericString: true) ?? 0
            let project = Self.extractWorkspacePath(stmt.text(4))
            byID[id] = AITopic(id: id, provider: .antigravity, title: title, project: project,
                               modified: modified, archived: archivedIDs.contains(id), excerpt: preview)
        }
    }

    private func importTranscript(_ url: URL, topic: inout AITopic) throws {
        guard let attributes = try? files.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.stringValue ?? "0"
        let stamp = String((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        var offset: Int64 = 0
        if let cursor = try index.cursor(url.path) {
            let fields = cursor.identity.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if fields.count == 3, fields[0] == "agy1", fields[1] == inode, size.int64Value >= cursor.offset {
                if size.int64Value == cursor.offset && fields[2] == stamp { return }
                if size.int64Value > cursor.offset { offset = cursor.offset }
            }
        }
        try handle.seek(toOffset: UInt64(offset))
        var buffer = Data(), position = offset
        try index.transaction {
            if offset == 0 { try index.removeMessages(topic.key, prefix: "file:") }
            while true {
                let remaining = size.int64Value - position - Int64(buffer.count)
                guard remaining > 0 else { break }
                let readCount = Int(min(Int64(256 * 1024), remaining))
                guard let chunk = try handle.read(upToCount: readCount), !chunk.isEmpty else { break }
                try checkpoint()
                buffer.append(chunk)
                var start = buffer.startIndex
                while let end = buffer[start...].firstIndex(of: 10) {
                    let line = buffer[start..<end]
                    try consumeLine(line, offset: position, topic: &topic)
                    position += Int64(line.count + 1); start = end + 1
                }
                if start > buffer.startIndex { buffer.removeSubrange(buffer.startIndex..<start) }
            }
            // Retry an unfinished append from the last complete JSON record.
            if !buffer.isEmpty, (try? JSONSerialization.jsonObject(with: buffer)) != nil {
                try consumeLine(buffer[...], offset: position, topic: &topic)
                position += Int64(buffer.count)
            }
            try index.upsert(topic)
            let identity = ["agy1", inode, stamp].joined(separator: ":")
            try index.cursor(url.path, identity: identity, offset: position, topic: topic.key, kind: "file")
        }
    }

    private func consumeLine(_ line: Data.SubSequence, offset: Int64, topic: inout AITopic) throws {
        guard !line.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let type = object["type"] as? String else { return }
        guard type == "USER_INPUT" || type == "PLANNER_RESPONSE" else { return }
        let content = (object["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        try index.message(topic.key, key: "file:\(offset)", body: content)
        if topic.title.isEmpty && type == "USER_INPUT" { topic.title = AITopicTranscript.snippet(content, limit: 120) }
        if topic.excerpt.isEmpty { topic.excerpt = AITopicTranscript.snippet(content, limit: 220) }
    }

    private static func looksLikeSubagentTranscript(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4096), !head.isEmpty else { return false }
        let firstLine = head.firstIndex(of: 10).map { head[..<$0] } ?? head[...]
        guard let object = try? JSONSerialization.jsonObject(with: Data(firstLine)) as? [String: Any] else { return false }
        if (object["type"] as? String) == "SYSTEM_MESSAGE" { return true }
        if let source = object["source"] as? String, source.hasPrefix("SYSTEM") { return true }
        return false
    }

    private static func extractWorkspacePath(_ json: String) -> String {
        guard !json.isEmpty, let data = json.data(using: .utf8),
              let uris = try? JSONSerialization.jsonObject(with: data) as? [String],
              let first = uris.first else { return "" }
        if let url = URL(string: first), url.isFileURL { return url.path }
        return first.hasPrefix("/") ? first : ""
    }

    private static func extractPbtxtTitle(_ text: String) -> String {
        guard let range = text.range(of: "title:\""),
              let end = text[range.upperBound...].firstIndex(of: "\"") else { return "" }
        return String(text[range.upperBound..<end])
    }

    private static func extractPbtxtSeconds(_ text: String) -> Double? {
        guard let range = text.range(of: "seconds:") else { return nil }
        let digits = text[range.upperBound...].prefix { $0 >= "0" && $0 <= "9" }
        return Double(digits)
    }
}
