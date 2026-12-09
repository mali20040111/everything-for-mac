import Foundation

/// Reads DeepSeek Harness (~/.dsh) local session caches and zstd transcripts read-only.
final class HarnessTopicImporter {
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
            try index.reconcile(provider: .harness, topics: [], files: [])
            return
        }

        var byID: [String: AITopic] = [:]
        var fallbackMessages: [String: [String]] = [:]

        // 1. Fast uncompressed metadata from storages/session_projcache/sessions/*.json.
        let projCacheDir = root.appendingPathComponent("storages/session_projcache/sessions")
        if let items = try? files.contentsOfDirectory(at: projCacheDir, includingPropertiesForKeys: [.contentModificationDateKey], options: []) {
            for url in items where url.pathExtension == "json" {
                try checkpoint()
                let id = url.deletingPathExtension().lastPathComponent
                guard !id.isEmpty, let data = try? Data(contentsOf: url),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let record = object["record"] as? [String: Any] else { continue }
                let identity = record["identity"] as? [String: Any]
                let rows = record["rows"] as? [String: Any]
                let cwd = (identity?["cwd"] as? String) ?? ""
                let createdMs = (identity?["createdAt"] as? Double) ?? 0
                let modified = max(createdMs / 1000, AITopicTranscript.modified(url))
                let title = AITopicTranscript.snippet((rows?["title"] as? [String: Any])?["val"] as? String ?? "", limit: 120)
                var excerpt = ""
                var turnsText: [String] = []
                if let outline = (rows?["turnOutline"] as? [String: Any])?["val"] as? [String: Any],
                   let turns = outline["turns"] as? [[String: Any]] {
                    for turn in turns {
                        if let prompt = turn["prompt"] as? String, !prompt.isEmpty {
                            turnsText.append(prompt)
                            if excerpt.isEmpty { excerpt = String(prompt.prefix(220)) }
                        }
                        if let response = turn["response"] as? String, !response.isEmpty {
                            turnsText.append(response)
                        }
                    }
                }
                fallbackMessages[id] = turnsText
                byID[id] = AITopic(id: id, provider: .harness, title: title, project: cwd, modified: modified, excerpt: excerpt)
            }
        }

        // 2. Discover session transcript archives under sessions/<workspace>/<session-id>/.
        let sessionsDir = root.appendingPathComponent("sessions")
        var logFiles: [String: URL] = [:]
        if files.fileExists(atPath: sessionsDir.path) {
            do {
                let workspaces = try files.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: [.isDirectoryKey], options: [])
                for ws in workspaces where AITopicTranscript.isDirectory(ws) {
                    let sessions = (try? files.contentsOfDirectory(at: ws, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
                    for sessionDir in sessions where AITopicTranscript.isDirectory(sessionDir) {
                        try checkpoint()
                        let id = sessionDir.lastPathComponent
                        guard !id.isEmpty else { continue }
                        let zstdLog = sessionDir.appendingPathComponent("session.v4.jsonl.zstd")
                        let plainLog = sessionDir.appendingPathComponent("session.v4.jsonl")
                        let chosen = files.fileExists(atPath: zstdLog.path) ? zstdLog : (files.fileExists(atPath: plainLog.path) ? plainLog : nil)
                        guard let log = chosen else { continue }
                        logFiles[id] = log
                        if byID[id] == nil {
                            byID[id] = AITopic(id: id, provider: .harness, title: "", project: "", modified: AITopicTranscript.modified(log), transcript: log.path)
                        }
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { complete = false }
        }

        var (topics, seenFiles) = try AITopicTranscript.upsertMerged(byID: byID, logFiles: logFiles, index: index, checkpoint: checkpoint)

        if complete {
            try index.reconcile(provider: .harness, topics: Set(topics.map(\.key)), files: seenFiles)
        }
        progress()
        if metadataOnly { return }

        topics.sort { $0.modified > $1.modified }
        let zstdPath = Self.findZstd()
        for var topic in topics {
            try checkpoint()
            if let log = logFiles[topic.id] {
                do {
                    try importLog(log, zstdPath: zstdPath, fallback: fallbackMessages[topic.id] ?? [], topic: &topic)
                } catch is CancellationError { throw CancellationError() }
                catch { complete = false }
            } else if let fallback = fallbackMessages[topic.id], !fallback.isEmpty {
                try importFallback(fallback, topic: &topic)
            }
            progress()
        }
    }

    private func importLog(_ url: URL, zstdPath: String?, fallback: [String], topic: inout AITopic) throws {
        guard let attributes = try? files.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return }
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.stringValue ?? "0"
        let stamp = String((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        let identity = ["dsh1", inode, size.stringValue, stamp].joined(separator: ":")
        if let cursor = try index.cursor(url.path), cursor.identity == identity { return }

        let data: Data
        if url.pathExtension == "zstd" {
            guard let zstdPath, let decoded = Self.decompressZstd(url, executable: zstdPath) else {
                if !fallback.isEmpty { try importFallback(fallback, topic: &topic) }
                return
            }
            data = decoded
        } else {
            guard let decoded = try? Data(contentsOf: url) else { return }
            data = decoded
        }

        try index.transaction {
            try index.removeMessages(topic.key, prefix: "file:")
            try index.removeMessages(topic.key, prefix: "cache:")
            var position = 0, ordinal = 0
            while position < data.count {
                try checkpoint()
                let end = data[position...].firstIndex(of: 10) ?? data.count
                let line = data[position..<end]
                position = end + 1
                guard !line.isEmpty,
                      let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let type = object["type"] as? String else { continue }
                switch type {
                case "session":
                    if topic.project.isEmpty, let cwd = object["cwd"] as? String { topic.project = cwd }
                case "session/title":
                    if let dataObj = object["data"] as? [String: Any], let title = dataObj["title"] as? String, !title.isEmpty {
                        topic.title = AITopicTranscript.snippet(title, limit: 120)
                    }
                case "user/message":
                    if let dataObj = object["data"] as? [String: Any] {
                        let body = AITopicTranscript.text(dataObj["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !body.isEmpty {
                            try index.message(topic.key, key: "file:\(ordinal)", body: body); ordinal += 1
                            if topic.title.isEmpty { topic.title = AITopicTranscript.snippet(body, limit: 120) }
                            if topic.excerpt.isEmpty { topic.excerpt = AITopicTranscript.snippet(body, limit: 220) }
                        }
                    }
                case "assistant/message":
                    if let dataObj = object["data"] as? [String: Any], let msg = dataObj["message"] as? [String: Any] {
                        let body = AITopicTranscript.text(msg["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !body.isEmpty {
                            try index.message(topic.key, key: "file:\(ordinal)", body: body); ordinal += 1
                            if topic.excerpt.isEmpty { topic.excerpt = AITopicTranscript.snippet(body, limit: 220) }
                        }
                    }
                default: break
                }
            }
            try index.upsert(topic)
            try index.cursor(url.path, identity: identity, offset: size.int64Value, topic: topic.key, kind: "file")
        }
    }

    private func importFallback(_ lines: [String], topic: inout AITopic) throws {
        let joined = lines.joined(separator: "\u{1F}")
        let identity = "dshcache1:\(lines.count):\(AITopicTranscript.fnv1aHex(Data(joined.utf8)[...]))"
        let cursorPath = "harness-cache:\(topic.id)"
        if let existing = try index.cursor(cursorPath), existing.identity == identity { return }
        try index.transaction {
            try index.removeMessages(topic.key, prefix: "cache:")
            for (i, body) in lines.enumerated() where !body.isEmpty {
                try index.message(topic.key, key: "cache:\(i)", body: body)
            }
            try index.upsert(topic)
            try index.cursor(cursorPath, identity: identity, offset: Int64(lines.count), topic: topic.key, kind: "cache")
        }
    }

    private static func findZstd() -> String? {
        for path in ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"] {
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    private static func decompressZstd(_ url: URL, executable: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-dc", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}
