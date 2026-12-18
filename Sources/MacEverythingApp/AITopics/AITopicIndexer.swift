import Foundation
import Darwin
import SQLite3

public struct AITopicLocations {
    public var codex: URL
    public var claude: URL
    public var claudeDesktop: URL
    public var workbuddy: URL
    public var workbuddyAI: URL?
    public var workbuddyRoots: [URL] {
        if let workbuddyAI, workbuddyAI.standardizedFileURL.path != workbuddy.standardizedFileURL.path {
            return [workbuddy, workbuddyAI]
        }
        return [workbuddy]
    }
    public var antigravity: URL
    public var harness: URL
    public var cursor: URL
    public var opencode: URL
    public init(home: URL, codex: URL? = nil, claude: URL? = nil, workbuddy: URL? = nil,
                antigravity: URL? = nil, harness: URL? = nil, cursor: URL? = nil, opencode: URL? = nil) {
        self.codex = codex ?? home.appendingPathComponent(".codex")
        self.claude = claude ?? home.appendingPathComponent(".claude")
        claudeDesktop = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        self.workbuddy = workbuddy ?? home.appendingPathComponent(".workbuddy")
        self.workbuddyAI = workbuddy == nil ? home.appendingPathComponent(".workbuddy-ai") : nil
        self.antigravity = antigravity ?? home.appendingPathComponent(".gemini/antigravity")
        self.harness = harness ?? home.appendingPathComponent(".dsh")
        self.cursor = cursor ?? home.appendingPathComponent("Library/Application Support/Cursor")
        let defaultOpenCode = home.appendingPathComponent(".local/share/opencode")
        let fallbackOpenCode = home.appendingPathComponent("Library/Application Support/opencode")
        if let opencode {
            self.opencode = opencode
        } else if FileManager.default.fileExists(atPath: defaultOpenCode.path) || !FileManager.default.fileExists(atPath: fallbackOpenCode.path) {
            self.opencode = defaultOpenCode
        } else {
            self.opencode = fallbackOpenCode
        }
    }
    private static func envURL(_ environment: [String: String], _ key: String) -> URL? {
        guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath)
    }
    public static func resolved(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> AITopicLocations {
        .init(home: home,
              codex: envURL(environment, "CODEX_HOME"),
              claude: envURL(environment, "CLAUDE_CONFIG_DIR"),
              workbuddy: envURL(environment, "WORKBUDDY_CONFIG_DIR"),
              antigravity: envURL(environment, "ANTIGRAVITY_HOME"),
              harness: envURL(environment, "DSH_HOME"),
              cursor: envURL(environment, "CURSOR_DATA_DIR"),
              opencode: envURL(environment, "OPENCODE_DATA_DIR"))
    }
    public static var local: AITopicLocations {
        resolved()
    }
}

struct AITopicMessage {
    let body: String
    let user: Bool
}

struct AITopicCodexDiscoveryMetrics: Equatable {
    var enumeratedJSONLFiles = 0
    var canonicalHistoryPathsSkipped = 0
    var compressedStreamsOpened = 0
    var unchangedInvalidFramesDeferred = 0
    var cachedHeadersReused = 0
    var headerBytesRead = 0
    var headersParsed = 0
    var codexMetadataRowsRead = 0
    var codexMetadataRowsReused = 0
    var codexMetadataRowsUpserted = 0
    var codexHistorySortDateLookups = 0
}

enum AITopicTranscript {
    private static let dateLock = NSLock()
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    static func modified(_ url: URL) -> Double {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
    }
    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
    static func fnv1aHex<S: Sequence>(_ data: S) -> String where S.Element == UInt8 {
        var value: UInt64 = 14695981039346656037
        for byte in data { value = (value ^ UInt64(byte)) &* 1099511628211 }
        return String(value, radix: 16)
    }
    static func snippet(_ text: String, limit: Int, flatten: Bool = true) -> String {
        let s = String(text.prefix(limit))
        return flatten ? s.replacingOccurrences(of: "\n", with: " ") : s
    }
    static func parseTimestamp(_ value: Any?, allowNumericString: Bool = false) -> Double? {
        if let number = value as? NSNumber { let v = number.doubleValue; return v > 100_000_000_000 ? v / 1000 : v }
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if allowNumericString, let n = Double(trimmed) { return n > 1e12 ? n / 1000 : n }
        let normalized = trimmed.contains(" ") ? trimmed.replacingOccurrences(of: " ", with: "T") : trimmed
        dateLock.lock(); defer { dateLock.unlock() }
        return (isoFractional.date(from: normalized) ?? isoPlain.date(from: normalized))?.timeIntervalSince1970
    }
    static func upsertMerged(byID: [String: AITopic], logFiles: [String: URL], index: AITopicIndex, checkpoint: () throws -> Void) throws -> (topics: [AITopic], seenFiles: Set<String>) {
        var topics: [AITopic] = [], seenFiles = Set<String>()
        topics.reserveCapacity(byID.count)
        try index.transaction {
            for (id, var topic) in byID {
                try checkpoint()
                let cached = try index.topic(topic.key)
                if let log = logFiles[id] {
                    topic.transcript = log.path
                    seenFiles.insert(log.path)
                    topic.modified = max(topic.modified, modified(log))
                }
                if topic.title.isEmpty { topic.title = cached?.title ?? "" }
                if topic.excerpt.isEmpty { topic.excerpt = cached?.excerpt ?? "" }
                try index.upsert(topic)
                topics.append(topic)
            }
        }
        return (topics, seenFiles)
    }
    static func text(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard let blocks = value as? [[String: Any]] else { return "" }
        return blocks.compactMap { block -> String? in
            guard ["text", "input_text", "output_text"].contains(block["type"] as? String ?? "") else { return nil }
            return block["text"] as? String
        }.joined(separator: "\n")
    }
    static func claude(_ object: [String: Any]) -> AITopicMessage? {
        guard object["isMeta"] as? Bool != true,
              let type = object["type"] as? String, type == "user" || type == "assistant",
              let message = object["message"] as? [String: Any] else { return nil }
        let body = text(message["content"])
        return body.isEmpty ? nil : .init(body: body, user: type == "user")
    }
    static func codex(_ object: [String: Any]) -> AITopicMessage? {
        let type = object["type"] as? String
        if type == "userMessage" {
            let body = text(object["content"]); return .init(body: body, user: true)
        }
        if type == "agentMessage", let body = object["text"] as? String { return .init(body: body, user: false) }
        guard type == "response_item", let payload = object["payload"] as? [String: Any],
              payload["type"] as? String == "message", let role = payload["role"] as? String,
              role == "user" || role == "assistant" else { return nil }
        let body = text(payload["content"])
        return body.isEmpty ? nil : .init(body: body, user: role == "user")
    }
}

/// Imports only saved local data. No login, model calls, or writes to either application's storage.
public final class AITopicIndexer {
    private struct CodexFileStamp: Equatable {
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64
        var compressedCursorPrefix: String {
            "zstd1:\(device):\(inode):\(size):\(modifiedSeconds):\(modifiedNanoseconds):\(changedSeconds):\(changedNanoseconds)|"
        }
    }
    private struct CodexHeader {
        let stamp: CodexFileStamp
        let sessionID: String?
        let project: String
        let isSubagent: Bool
        var transcriptImported: Bool
    }
    private struct CodexMetadataSourceIdentity: Equatable {
        let path: String
        let device: UInt64
        let inode: UInt64
        let changedSeconds: Int64
        let changedNanoseconds: Int64
        let columns: Set<String>
    }
    private struct CodexMetadataRowSignature: Equatable {
        let title: String
        let project: String
        let modified: Double
        let transcript: String
        let archived: Int64
        let excerpt: String
        let threadSource: String
        let source: String
    }
    private struct CodexMetadataCacheEntry {
        let signature: CodexMetadataRowSignature
        let topic: AITopic
    }
    private struct CodexMetadataCache {
        let identity: CodexMetadataSourceIdentity
        let rows: [String: CodexMetadataCacheEntry]
    }
    private struct CodexDatabasePairStamp: Equatable {
        let path: String
        let db: CodexFileStamp
        let dbHeader: Data
        let wal: CodexFileStamp?
        let walHeader: Data
    }
    private struct CodexHistoryCache {
        let stamp: CodexDatabasePairStamp
        let metadataSignature: [CodexHistoryMetaKey]
        let imported: Set<String>
        let canonicalHistoryPaths: Set<String>
    }
    private struct CodexHistoryMetaKey: Equatable {
        let id: String
        let modified: Double
        let transcript: String
    }
    private struct ClaudeHistoryPlan {
        let paths: [URL]
        var nextIndex = 0
        var imported = Set<String>()
    }
    private struct CodexHistoryPlan {
        let metadata: [AITopic]
        let metadataByKey: [String: AITopic]
        let hasMetadata: Bool
        var nextMetadataIndex = 0
        var imported = Set<String>()
        var canonicalHistoryPaths = Set<String>()
        var historyScanned = false
        var paths: [URL]?
        var nextPathIndex = 0
        var currentPaths = Set<String>()
        var enumerationComplete = true
        init(metadata: [AITopic], hasMetadata: Bool) {
            self.metadata = metadata
            metadataByKey = Dictionary(metadata.map { ($0.key, $0) }, uniquingKeysWith: { _, latest in latest })
            self.hasMetadata = hasMetadata
        }
    }
    private enum CodexStampResult {
        case success(CodexFileStamp)
        case failure(Int32)
    }

    private let index: AITopicIndex
    private let locations: AITopicLocations
    private let files = FileManager.default
    private var topics: [String: AITopic] = [:]
    private var completeProviders = Set(AITopicProvider.allCases)
    private var seenFiles: [AITopicProvider: Set<String>] = [:]
    private var hasCodexMetadata = false
    private var codexHeaders: [String: CodexHeader] = [:]
    private var invalidCodexFrames: [String: (stamp: CodexFileStamp, retryAfter: TimeInterval)] = [:]
    var codexRetryTime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private(set) var lastCodexDiscoveryMetrics = AITopicCodexDiscoveryMetrics()
    private var stagedProviders = Set<AITopicProvider>()
    private var metadataTopicKeys: [AITopicProvider: Set<String>] = [:]
    private var metadataFailures: [AITopicProvider: Error] = [:]
    private var activeHistoryProviders = Set<AITopicProvider>()
    private var codexMetadataSnapshot: [AITopic] = []
    private var codexMetadataCache: CodexMetadataCache?
    private var codexMetadataDirtyKeys = Set<String>()
    private var codexMetadataUsingRolloutDisplay = Set<String>()
    private var codexHistoryCache: CodexHistoryCache?
    private var claudeHistoryPlan: ClaudeHistoryPlan?
    private var codexHistoryPlan: CodexHistoryPlan?
    public init(index: AITopicIndex, locations: AITopicLocations = .local) { self.index = index; self.locations = locations }

    private var cancellation: () -> Bool = { false }
    private var yieldWork: () -> Void = { }
    private func checkCancellation() throws {
        if cancellation() { throw CancellationError() }
        yieldWork()
        if cancellation() { throw CancellationError() }
    }
    static func isExternalProvider(_ provider: AITopicProvider) -> Bool {
        provider != .claude && provider != .codex
    }
    func stageExternalProvider(_ provider: AITopicProvider) {
        guard Self.isExternalProvider(provider) else { return }
        stagedProviders.insert(provider)
        completeProviders.insert(provider)
        metadataFailures.removeValue(forKey: provider)
    }
    public func refresh(providers: Set<AITopicProvider> = Set(AITopicProvider.allCases), isCancelled: @escaping () -> Bool = { false }, yieldHistoricalWork: @escaping () -> Void = { }, progress: () -> Void = {}, metadataAlreadyRefreshed: Bool = false) throws {
        cancellation = isCancelled
        defer { cancellation = { false }; yieldWork = { } }
        yieldWork = yieldHistoricalWork
        if !metadataAlreadyRefreshed {
            // External importers perform metadata + history in a single pass inside refreshHistory;
            // only stage them here so they are not executed twice back-to-back.
            let nativeProviders = providers.filter { !Self.isExternalProvider($0) }
            if !nativeProviders.isEmpty {
                try refreshMetadata(providers: nativeProviders, isCancelled: isCancelled, progress: progress)
            }
            for provider in providers where Self.isExternalProvider(provider) {
                stageExternalProvider(provider)
            }
        }
        var firstFailure: Error?
        for provider in AITopicProvider.allCases where providers.contains(provider) {
            do {
                while !(try refreshHistory(provider: provider, isCancelled: isCancelled, shouldYield: { false },
                                           yieldHistoricalWork: yieldHistoricalWork, progress: progress)) { }
            } catch is CancellationError { throw CancellationError() }
            catch { if firstFailure == nil { firstFailure = error } }
        }
        if let firstFailure { throw firstFailure }
    }

    public func refreshMetadata(providers: Set<AITopicProvider> = Set(AITopicProvider.allCases), isCancelled: @escaping () -> Bool = { false }, progress: () -> Void = {}) throws {
        cancellation = isCancelled
        var completed = false
        defer {
            cancellation = { false }
            if !completed { codexMetadataCache = nil }
        }
        try checkCancellation()
        lastCodexDiscoveryMetrics = AITopicCodexDiscoveryMetrics()
        stagedProviders.formUnion(providers)
        completeProviders.formUnion(providers)
        if providers.contains(.codex) {
            hasCodexMetadata = false
            codexMetadataUsingRolloutDisplay.removeAll(keepingCapacity: true)
        }
        metadataFailures = metadataFailures.filter { !providers.contains($0.key) }
        // Keep legacy topics already committed by a history plan that is being resumed. Current
        // descriptors below replace stale metadata rows for those providers.
        topics = topics.filter { provider, keyTopic in
            !providers.contains(keyTopic.provider) || (activeHistoryProviders.contains(keyTopic.provider) && !metadataTopicKeys[keyTopic.provider, default: []].contains(provider))
        }
        for provider in providers where !activeHistoryProviders.contains(provider) { seenFiles[provider] = [] }
        if providers.contains(.claude) {
            do { metadataTopicKeys[.claude] = try claudeDescriptors() }
            catch is CancellationError { throw CancellationError() }
            catch {
                completeProviders.remove(.claude)
                metadataFailures[.claude] = error
                throw error
            }
        }
        if providers.contains(.codex) {
            do {
                codexMetadataSnapshot = try codexMetadata(progress: progress)
                metadataTopicKeys[.codex] = Set(codexMetadataSnapshot.map(\.key))
            } catch is CancellationError { throw CancellationError() }
            catch {
                completeProviders.remove(.codex)
                metadataFailures[.codex] = error
                throw error
            }
        }
        progress()
        for provider in [AITopicProvider.workbuddy, .antigravity, .harness, .cursor, .opencode] where providers.contains(provider) {
            do { try runExternalImporter(provider, metadataOnly: true, progress: progress) }
            catch is CancellationError { throw CancellationError() }
            catch { completeProviders.remove(provider); metadataFailures[provider] = error }
        }
        completed = true
    }

    private func runExternalImporter(_ provider: AITopicProvider, metadataOnly: Bool, progress: () -> Void) throws {
        switch provider {
        case .workbuddy: try WorkBuddyTopicImporter(index: index, roots: locations.workbuddyRoots, checkpoint: checkCancellation).refresh(metadataOnly: metadataOnly, progress: progress)
        case .antigravity: try AntigravityTopicImporter(index: index, root: locations.antigravity, checkpoint: checkCancellation).refresh(metadataOnly: metadataOnly, progress: progress)
        case .harness: try HarnessTopicImporter(index: index, root: locations.harness, checkpoint: checkCancellation).refresh(metadataOnly: metadataOnly, progress: progress)
        case .cursor: try CursorTopicImporter(index: index, root: locations.cursor, checkpoint: checkCancellation).refresh(metadataOnly: metadataOnly, progress: progress)
        case .opencode: try OpenCodeTopicImporter(index: index, root: locations.opencode, checkpoint: checkCancellation).refresh(metadataOnly: metadataOnly, progress: progress)
        default: break
        }
    }

    @discardableResult
    public func refreshHistory(provider: AITopicProvider, isCancelled: @escaping () -> Bool = { false }, shouldYield: () -> Bool = { false }, yieldHistoricalWork: @escaping () -> Void = { }, progress: () -> Void = {}) throws -> Bool {
        guard stagedProviders.contains(provider) else { return true }
        cancellation = isCancelled
        yieldWork = yieldHistoricalWork
        defer { cancellation = { false }; yieldWork = { } }
        try checkCancellation()
        if let failure = metadataFailures.removeValue(forKey: provider) { throw failure }
        if !activeHistoryProviders.contains(provider) {
            activeHistoryProviders.insert(provider)
            seenFiles[provider] = []
            if provider == .claude { claudeHistoryPlan = nil }
            if provider == .codex { codexHistoryPlan = nil }
        }
        switch provider {
        case .claude:
            guard try claudeTranscripts(shouldYield: shouldYield, progress: progress) else { return false }
        case .codex:
            guard try codexTranscripts(shouldYield: shouldYield, progress: progress) else { return false }
        case .workbuddy, .antigravity, .harness, .cursor, .opencode:
            try runExternalImporter(provider, metadataOnly: false, progress: progress)
            activeHistoryProviders.remove(provider)
        }
        if (provider == .claude || provider == .codex), completeProviders.contains(provider) {
            let live = Set(topics.values.filter { $0.provider == provider }.map(\.key))
            try index.reconcile(provider: provider, topics: live, files: seenFiles[provider] ?? [])
        }
        if provider == .claude { claudeHistoryPlan = nil }
        if provider == .codex { codexHistoryPlan = nil }
        activeHistoryProviders.remove(provider)
        return true
    }
    private func children(_ root: URL) -> [URL] {
        do { return try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey], options: []) }
        catch {
            let error = error as NSError
            if error.domain != NSCocoaErrorDomain || ![NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                completeProviders.remove(root.path.hasPrefix(locations.codex.path) ? .codex : .claude)
            }
            return []
        }
    }
    private func database(_ root: URL, prefix: String) -> URL? {
        children(root).filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "sqlite" }
            .max { a, b in
                let version: (URL) -> Int = { Int($0.deletingPathExtension().lastPathComponent.dropFirst(prefix.count)) ?? 0 }
                return version(a) < version(b)
            }
    }
    private func claudeDescriptors() throws -> Set<String> {
        guard !children(locations.claudeDesktop).isEmpty,
              let enumerator = files.enumerator(at: locations.claudeDesktop, includingPropertiesForKeys: nil, errorHandler: { [self] _, _ in completeProviders.remove(.claude); return true }) else { return [] }
        var descriptors: [AITopic] = []
        for case let url as URL in enumerator where url.pathExtension == "json" {
            try checkCancellation()
            guard let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { completeProviders.remove(.claude); continue }
            guard let desktopID = object["sessionId"] as? String else { continue }
            let id = object["cliSessionId"] as? String ?? desktopID
            let modified = Self.date(object["lastActivityAt"]) ?? Self.date(object["createdAt"]) ?? 0
            var topic = AITopic(id: id, provider: .claude, title: object["title"] as? String ?? "",
                                project: object["cwd"] as? String ?? "", modified: modified, desktopID: desktopID,
                                archived: object["isArchived"] as? Bool ?? false, excerpt: String((object["postTurnSummary"] as? String ?? "").prefix(220)))
            if let persisted = try index.topic(topic.key) {
                if topic.title.isEmpty { topic.title = persisted.title }
                if topic.project.isEmpty { topic.project = persisted.project }
                if topic.excerpt.isEmpty { topic.excerpt = persisted.excerpt }
            }
            topics[topic.key] = topic
            descriptors.append(topic)
        }
        try index.transaction { for topic in descriptors { try index.upsert(topic) } }
        return Set(descriptors.map(\.key))
    }
    private func codexMetadata(progress: () -> Void) throws -> [AITopic] {
        guard let url = database(locations.codex, prefix: "state_") else {
            codexMetadataCache = nil
            return []
        }
        let initialStamp: CodexFileStamp?
        if case .success(let stamp) = Self.codexFileStamp(url) { initialStamp = stamp }
        else { initialStamp = nil }
        let source = try AITopicSQL.openReadOnlySource(url)
        let columns = try source.columns("threads")
        guard columns.contains("id"), columns.contains("title") else { throw AITopicError.database("Unsupported Codex thread database") }
        let sourceIdentity = initialStamp.map {
            CodexMetadataSourceIdentity(path: url.standardizedFileURL.path, device: $0.device, inode: $0.inode,
                                        changedSeconds: $0.changedSeconds, changedNanoseconds: $0.changedNanoseconds,
                                        columns: columns)
        }
        let reusableRows = sourceIdentity.flatMap { identity in
            codexMetadataCache?.identity == identity ? codexMetadataCache?.rows : nil
        } ?? [:]
        let column: (String, String) -> String = { columns.contains($0) ? "COALESCE(\($0),\($1))" : $1 }
        hasCodexMetadata = true
        let time = columns.contains("updated_at_ms") ? "COALESCE(updated_at_ms/1000.0,\(column("updated_at", "0")),0)" : column("updated_at", "0")
        let title = columns.contains("name") ? "COALESCE(NULLIF(name,''),title,'')" : "COALESCE(title,'')"
        let s = try source.prepare("SELECT id,\(title),\(column("cwd", "''")),\(time) AS effective_time,\(column("rollout_path", "''")),\(column("archived", "0")),\(column("first_user_message", "''")),\(column("thread_source", "''")),\(column("source", "''")) FROM threads ORDER BY effective_time DESC")
        var result: [AITopic] = []
        var nextRows: [String: CodexMetadataCacheEntry] = [:]
        var pendingUpserts: [AITopic] = []
        var newStateSessions: [String] = []
        func flushPendingUpserts() throws {
            guard !pendingUpserts.isEmpty else { return }
            let count = pendingUpserts.count
            try index.transaction { for topic in pendingUpserts { try index.upsert(topic) } }
            lastCodexDiscoveryMetrics.codexMetadataRowsUpserted += count
            pendingUpserts.removeAll(keepingCapacity: true)
        }
        while try s.next() {
            try checkCancellation()
            lastCodexDiscoveryMetrics.codexMetadataRowsRead += 1
            if reusableRows["codex:" + s.text(0)] == nil { newStateSessions.append(s.text(0)) }
            if ["subagent", "guardian_review"].contains(s.text(7)) || s.text(8).contains("subagent") || s.text(8).contains("guardian") { continue }
            let id = s.text(0), sourceTitle = s.text(1), project = s.text(2), modified = s.double(3)
            let transcript = s.text(4), archived = s.int(5), sourceExcerpt = s.text(6)
            let threadSource = s.text(7), source = s.text(8)
            let topic = AITopic(id: id, provider: .codex, title: String(sourceTitle.prefix(120)).replacingOccurrences(of: "\n", with: " "), project: project, modified: modified,
                                transcript: transcript, archived: archived != 0, excerpt: String(sourceExcerpt.prefix(220)))
            let signature = CodexMetadataRowSignature(title: sourceTitle, project: project, modified: modified,
                                                      transcript: transcript, archived: archived, excerpt: sourceExcerpt,
                                                      threadSource: threadSource, source: source)
            let cacheEntry = CodexMetadataCacheEntry(signature: signature, topic: topic)
            let hasAuthoritativeDisplayText = !topic.title.isEmpty && !topic.project.isEmpty && !topic.excerpt.isEmpty
            let canReuse = hasAuthoritativeDisplayText && !codexMetadataDirtyKeys.contains(topic.key)
                && reusableRows[topic.key].map { $0.signature == signature && $0.topic == topic } == true
            if canReuse {
                lastCodexDiscoveryMetrics.codexMetadataRowsReused += 1
            } else {
                // Metadata and history are published in separate stages. Don't erase a known
                // transcript-derived label while the history pass is pending.
                var display = topic
                if display.title.isEmpty || display.excerpt.isEmpty, !transcript.isEmpty {
                    let url = URL(fileURLWithPath: Self.normalizedPath(transcript, relativeTo: locations.codex))
                    let path = CodexZstdRollout.isCompressed(url) ? url : url.appendingPathExtension("zst")
                    if let derived = try index.codexRolloutDisplay(path: path.path, owner: topic.key, allowLastKnown: true),
                       files.fileExists(atPath: path.path), url == path || !files.fileExists(atPath: url.path) {
                        if display.title.isEmpty { display.title = derived.title }
                        if display.excerpt.isEmpty { display.excerpt = derived.excerpt }
                        if display != topic { codexMetadataUsingRolloutDisplay.insert(topic.key) }
                    }
                }
                pendingUpserts.append(display)
            }
            nextRows[topic.key] = cacheEntry
            result.append(topic); topics[topic.key] = topic
            if result.count % 100 == 0 {
                try flushPendingUpserts()
                progress()
            }
        }
        try index.rememberCodexSessions(newStateSessions, source: locations.codex.standardizedFileURL.path)
        try flushPendingUpserts()
        if result.count % 100 != 0 { progress() }
        try checkCancellation()
        if let sourceIdentity, let initialStamp, case .success(let finalStamp) = Self.codexFileStamp(url),
           initialStamp.device == finalStamp.device, initialStamp.inode == finalStamp.inode,
           initialStamp.changedSeconds == finalStamp.changedSeconds, initialStamp.changedNanoseconds == finalStamp.changedNanoseconds {
            codexMetadataCache = CodexMetadataCache(identity: sourceIdentity, rows: nextRows)
        } else {
            codexMetadataCache = nil
        }
        codexMetadataDirtyKeys.removeAll()
        return result
    }
    private func claudeTranscripts(shouldYield: () -> Bool, progress: () -> Void) throws -> Bool {
        if claudeHistoryPlan == nil {
            let projectRoot = locations.claude.appendingPathComponent("projects")
            let transcripts = children(projectRoot).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.flatMap(children).filter { $0.pathExtension == "jsonl" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
                .sorted { Self.modified($0) > Self.modified($1) }
            claudeHistoryPlan = ClaudeHistoryPlan(paths: transcripts)
        }
        guard var plan = claudeHistoryPlan else { return true }
        while plan.nextIndex < plan.paths.count {
            if shouldYield() { claudeHistoryPlan = plan; return false }
            try checkCancellation()
            let i = plan.nextIndex, url = plan.paths[i]
            let id = url.deletingPathExtension().lastPathComponent
            if !plan.imported.insert(id).inserted {
                plan.nextIndex += 1; claudeHistoryPlan = plan
                continue
            }
            let persisted = try index.topic("claude:" + id)
            var topic = topics["claude:" + id] ?? persisted ?? AITopic(id: id, provider: .claude, title: "", modified: Self.modified(url), transcript: url.path)
            if topics[topic.key] == nil { topic.desktopID = "" }
            seenFiles[.claude, default: []].insert(url.path)
            topic.transcript = url.path; topic.modified = max(topic.modified, Self.modified(url))
            try index.upsert(topic)
            try transcript(url, topic: &topic)
            topics[topic.key] = topic
            plan.nextIndex += 1; claudeHistoryPlan = plan
            if i % 8 == 0 { progress() }
        }
        return true
    }
    private func codexTranscripts(shouldYield: () -> Bool, progress: () -> Void) throws -> Bool {
        if codexHistoryPlan == nil {
            codexHistoryPlan = CodexHistoryPlan(metadata: codexMetadataSnapshot, hasMetadata: hasCodexMetadata)
        }
        guard var plan = codexHistoryPlan else { return true }
        if !plan.historyScanned {
            if let url = database(locations.codex, prefix: "thread_history_") {
                let metaSig = plan.metadata.map { CodexHistoryMetaKey(id: $0.id, modified: $0.modified, transcript: $0.transcript) }
                let pairStamp = Self.codexDatabasePairStamp(url)
                if let pairStamp, let cached = codexHistoryCache, cached.stamp == pairStamp, cached.metadataSignature == metaSig {
                    plan.imported.formUnion(cached.imported)
                    plan.canonicalHistoryPaths.formUnion(cached.canonicalHistoryPaths)
                    plan.nextMetadataIndex = plan.metadata.count
                } else if let source = try? AITopicSQL.openReadOnlySource(url),
                   (try source.tables()).contains("thread_items") {
                    let columns = try source.columns("thread_items")
                    if ["thread_id", "item_id", "item_type", "item_json", "rollout_ordinal"].allSatisfy(columns.contains) {
                        let ordinal = columns.contains("updated_at_ordinal") ? "COALESCE(updated_at_ordinal,rollout_ordinal)" : "rollout_ordinal"
                        let identity = Self.fileIdentity(url)
                        let summary = try source.prepare("SELECT COUNT(*),MAX(rollout_ordinal) FROM thread_items WHERE thread_id=?")
                        let latestUpdate = columns.contains("updated_at_ordinal") ? try source.prepare("SELECT updated_at_ordinal FROM thread_items WHERE thread_id=? ORDER BY updated_at_ordinal DESC LIMIT 1") : nil
                        while plan.nextMetadataIndex < plan.metadata.count {
                            if shouldYield() { codexHistoryPlan = plan; return false }
                            try checkCancellation()
                            let i = plan.nextMetadataIndex, topic = plan.metadata[i]
                            let path = url.path + ":" + topic.id
                            let cursor = try index.cursor(path)
                            sqlite3_reset(summary.handle); summary.bind([topic.id]); _ = try summary.next()
                            let count = summary.int(0), lastOrdinal = summary.int(1)
                            sqlite3_reset(summary.handle)
                            var update = lastOrdinal
                            if let latestUpdate {
                                sqlite3_reset(latestUpdate.handle); latestUpdate.bind([topic.id])
                                if try latestUpdate.next() { update = max(update, latestUpdate.int(0)) }
                                sqlite3_reset(latestUpdate.handle)
                            }
                            // Covering source indexes detect updates/deletions without rereading every message ID.
                            let fingerprint = identity + ":" + String(topic.modified) + ":" + String(count) + ":" + String(lastOrdinal) + ":" + String(update)
                            if cursor?.identity == fingerprint {
                                plan.imported.insert(topic.id)
                                if !topic.transcript.isEmpty { plan.canonicalHistoryPaths.insert(Self.normalizedPath(topic.transcript, relativeTo: locations.codex)) }
                                plan.nextMetadataIndex += 1; codexHistoryPlan = plan
                                continue
                            }
                            var offset = cursor?.identity.hasPrefix(identity + ":") == true ? cursor!.offset : -1
                            let live = try source.prepare("SELECT item_id FROM thread_items WHERE thread_id=? AND item_type IN ('userMessage','agentMessage')")
                            live.bind([topic.id]); var liveKeys = Set<String>()
                            while try live.next() { try checkCancellation(); liveKeys.insert("history:" + live.text(0)) }
                            if try index.reconcileMessages(topic.key, prefix: "history:", liveKeys: liveKeys) { offset = -1 }
                            let statement = try source.prepare("SELECT item_id,item_json,\(ordinal) FROM thread_items WHERE thread_id=? AND \(ordinal)>=? AND item_type IN ('userMessage','agentMessage') ORDER BY rollout_ordinal")
                            statement.bind([topic.id]); sqlite3_bind_int64(statement.handle, 2, offset)
                            var last = offset, found = false
                            try index.transaction {
                                if offset == -1 { try index.removeMessages(topic.key, prefix: "history:") }
                                while try statement.next() {
                                    try checkCancellation()
                                    found = true; last = max(last, statement.int(2))
                                    guard let object = try? JSONSerialization.jsonObject(with: Data(statement.text(1).utf8)) as? [String: Any], let message = AITopicTranscript.codex(object) else { continue }
                                    try index.message(topic.key, key: "history:" + statement.text(0), body: message.body)
                                }
                                if found || offset >= 0 || cursor != nil { try index.cursor(path, identity: fingerprint, offset: last, topic: topic.key, kind: "history") }
                            }
                            if found || offset >= 0 || cursor != nil {
                                plan.imported.insert(topic.id)
                                if !topic.transcript.isEmpty { plan.canonicalHistoryPaths.insert(Self.normalizedPath(topic.transcript, relativeTo: locations.codex)) }
                                if cursor == nil { try index.removeMessages(topic.key, prefix: "file:") }
                            }
                            plan.nextMetadataIndex += 1; codexHistoryPlan = plan
                            if i % 20 == 0 { progress() }
                        }
                        if let pairStamp, Self.codexDatabasePairStamp(url) == pairStamp {
                            codexHistoryCache = CodexHistoryCache(stamp: pairStamp, metadataSignature: metaSig,
                                                                  imported: plan.imported, canonicalHistoryPaths: plan.canonicalHistoryPaths)
                        } else {
                            codexHistoryCache = nil
                        }
                    }
                }
            } else {
                codexHistoryCache = nil
            }
            plan.historyScanned = true
            codexHistoryPlan = plan
        }
        if plan.paths == nil {
            // State may still reference the plain path after a rollout was compressed.
            var paths = plan.metadata.filter { !plan.imported.contains($0.id) && !$0.transcript.isEmpty }
                .map {
                    let url = URL(fileURLWithPath: Self.normalizedPath($0.transcript, relativeTo: locations.codex))
                    let compressed = url.appendingPathExtension("zst")
                    if url.pathExtension == "jsonl", !files.fileExists(atPath: url.path), files.fileExists(atPath: compressed.path) { return compressed }
                    return url
                }
            for root in ["sessions", "archived_sessions"] {
                let directory = locations.codex.appendingPathComponent(root)
                do {
                    _ = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])
                    guard let enumerator = files.enumerator(at: directory, includingPropertiesForKeys: nil, errorHandler: { [self] _, _ in completeProviders.remove(.codex); return true }) else {
                        completeProviders.remove(.codex); plan.enumerationComplete = false
                        continue
                    }
                    for case let url as URL in enumerator {
                        try checkCancellation()
                        if url.pathExtension == "jsonl" || CodexZstdRollout.isCompressed(url) { paths.append(url) }
                    }
                } catch {
                    let nsError = error as NSError
                    if nsError.domain != NSCocoaErrorDomain || ![NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(nsError.code) {
                        completeProviders.remove(.codex); plan.enumerationComplete = false
                    }
                }
            }
            var datedPaths: [(url: URL, modified: Double)] = []
            let uniquePaths = Set(paths.map(\.standardizedFileURL))
            datedPaths.reserveCapacity(uniquePaths.count)
            for path in uniquePaths {
                // During rotation both siblings can exist. The editable plain file is authoritative.
                if CodexZstdRollout.isCompressed(path), uniquePaths.contains(path.deletingPathExtension()) { continue }
                datedPaths.append((path, Self.modified(path)))
                lastCodexDiscoveryMetrics.codexHistorySortDateLookups += 1
            }
            plan.paths = datedPaths.sorted { $0.modified > $1.modified }.map(\.url)
            codexHistoryPlan = plan
        }
        guard let paths = plan.paths else { return false }
        while plan.nextPathIndex < paths.count {
            if shouldYield() { codexHistoryPlan = plan; return false }
            try checkCancellation()
            let i = plan.nextPathIndex, url = paths[i]
            try processCodexRollout(url, order: i, plan: &plan, progress: progress)
            plan.nextPathIndex += 1
            codexHistoryPlan = plan
        }
        // If canonical SQLite took over, do not leave a retired file-only title in the searchable
        // metadata after its messages and cursor are removed. Touch only actually enriched rows.
        if !plan.canonicalHistoryPaths.isEmpty && !codexMetadataUsingRolloutDisplay.isEmpty {
            try index.transaction {
                for key in codexMetadataUsingRolloutDisplay {
                    try checkCancellation()
                    guard let raw = topics[key], !raw.transcript.isEmpty,
                          plan.canonicalHistoryPaths.contains(Self.normalizedPath(raw.transcript, relativeTo: locations.codex)) else { continue }
                    try index.upsert(raw)
                }
            }
        }
        if plan.enumerationComplete && completeProviders.contains(.codex) {
            codexHeaders = codexHeaders.filter { plan.currentPaths.contains($0.key) }
            if !invalidCodexFrames.isEmpty {
                invalidCodexFrames = invalidCodexFrames.filter { plan.currentPaths.contains($0.key) }
            }
        }
        codexHistoryPlan = nil
        return true
    }

    /// An unreadable file says nothing about any other file. Preserve only its last successful
    /// owner (including a just-rotated plain sibling), and honor explicit state-backed removals.
    private func preserveUnreadableCodexRollout(_ url: URL, hasMetadata: Bool) throws {
        var paths = [url.path]
        if CodexZstdRollout.isCompressed(url) {
            let plain = url.deletingPathExtension().path
            if !files.fileExists(atPath: plain) { paths.append(plain) }
        }
        for path in paths {
            guard let owner = try index.codexRolloutOwner(path) else { continue }
            if hasMetadata, metadataTopicKeys[.codex]?.contains(owner.key) != true,
               try index.wasCodexStateSession(owner.id, source: locations.codex.standardizedFileURL.path) { continue }
            if topics[owner.key] == nil { topics[owner.key] = owner }
            seenFiles[.codex, default: []].insert(path)
            // An exact owner is more authoritative than a now-absent rotation sibling.
            break
        }
    }

    private func processCodexRollout(_ url: URL, order: Int, plan: inout CodexHistoryPlan, progress: () -> Void) throws {
        lastCodexDiscoveryMetrics.enumeratedJSONLFiles += 1
        let path = Self.normalizedPath(url.path, relativeTo: locations.codex)
        plan.currentPaths.insert(path)
        let compressed = CodexZstdRollout.isCompressed(url)
        let siblingPath = compressed ? String(path.dropLast(4)) : path + ".zst"
        if plan.canonicalHistoryPaths.contains(path) || plan.canonicalHistoryPaths.contains(siblingPath) {
            lastCodexDiscoveryMetrics.canonicalHistoryPathsSkipped += 1
            return
        }

        let stamp: CodexFileStamp
        switch Self.codexFileStamp(url) {
        case .success(let value): stamp = value
        case .failure(let code):
            if code != ENOENT && code != ENOTDIR { try preserveUnreadableCodexRollout(url, hasMetadata: plan.hasMetadata) }
            return
        }
        if let rejected = invalidCodexFrames[path] {
            if rejected.stamp != stamp { invalidCodexFrames.removeValue(forKey: path) }
            else if rejected.retryAfter > codexRetryTime() {
                lastCodexDiscoveryMetrics.unchangedInvalidFramesDeferred += 1
                try preserveUnreadableCodexRollout(url, hasMetadata: plan.hasMetadata)
                return
            }
        }
        // One immediate retry is useful if zstd failed transiently. A repeatedly rejected, unchanged
        // frame needn't launch a subprocess on every refresh. Never cache cancellation or a missing
        // decoder. Bound the map and retry periodically even if the file has not changed.
        func noteInvalidFrame(_ error: Error) {
            let prior = invalidCodexFrames[path]
            guard let failure = error as? CodexZstdRollout.Failure, case .invalidFrame = failure,
                  prior != nil || invalidCodexFrames.count < 256,
                  case .success(let after) = Self.codexFileStamp(url), after == stamp else { return }
            invalidCodexFrames[path] = (stamp, prior?.stamp == stamp ? codexRetryTime() + 60 : 0)
        }
        var stream: CodexZstdRollout?
        defer { stream?.close() }
        func decoder() throws -> CodexZstdRollout {
            if let stream { return stream }
            let opened = try CodexZstdRollout(url)
            lastCodexDiscoveryMetrics.compressedStreamsOpened += 1
            stream = opened
            return opened
        }
        let cached = codexHeaders[path]
        let header: CodexHeader
        if let cached, cached.stamp == stamp {
            header = cached
            lastCodexDiscoveryMetrics.cachedHeadersReused += 1
        } else if compressed, let cursor = try index.cursor(url.path),
                  cursor.identity.hasPrefix(stamp.compressedCursorPrefix),
                  let owner = try index.topic("codex:" + String(cursor.identity.dropFirst(stamp.compressedCursorPrefix.count))) {
            // Nothing was appended to this immutable frame. Reopening the app should not spawn
            // a decoder just to recover the same session ID.
            header = CodexHeader(stamp: stamp, sessionID: owner.id, project: owner.project,
                                 isSubagent: false, transcriptImported: true)
            codexHeaders[path] = header
            lastCodexDiscoveryMetrics.cachedHeadersReused += 1
        } else {
            let firstLine: Data
            do {
                let read = try compressed ? decoder().header() : Self.readCodexFirstLine(url)
                firstLine = read.line
                lastCodexDiscoveryMetrics.headerBytesRead += read.bytesRead
            } catch {
                noteInvalidFrame(error)
                let nsError = error as NSError
                if nsError.domain != NSCocoaErrorDomain || ![NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(nsError.code) {
                    try preserveUnreadableCodexRollout(url, hasMetadata: plan.hasMetadata)
                }
                return
            }
            lastCodexDiscoveryMetrics.headersParsed += 1
            let object = (try? JSONSerialization.jsonObject(with: firstLine)) as? [String: Any]
            let payload = object?["type"] as? String == "session_meta" ? object?["payload"] as? [String: Any] : nil
            if compressed, payload?["id"] as? String == nil {
                // Do not reconcile a previously indexed source out of existence on a partial rewrite.
                try preserveUnreadableCodexRollout(url, hasMetadata: plan.hasMetadata); return
            }
            let source = payload?["source"] as? [String: Any]
            header = CodexHeader(stamp: stamp, sessionID: payload?["id"] as? String,
                                 project: payload?["cwd"] as? String ?? "", isSubagent: source?["subagent"] != nil,
                                 transcriptImported: false)
            switch Self.codexFileStamp(url) {
            case .success(let current) where current == stamp: codexHeaders[path] = header
            case .failure(ENOENT), .failure(ENOTDIR): return
            default: try preserveUnreadableCodexRollout(url, hasMetadata: plan.hasMetadata); return
            }
        }
        guard let id = header.sessionID, !header.isSubagent, !plan.imported.contains(id) else { return }
        let inMetadata = metadataTopicKeys[.codex]?.contains("codex:" + id) == true
        if plan.hasMetadata && !inMetadata {
            if try index.wasCodexStateSession(id, source: locations.codex.standardizedFileURL.path) { return }
        }
        let persisted = try index.topic("codex:" + id)
        var topic = topics["codex:" + id] ?? persisted ?? AITopic(id: id, provider: .codex, title: "", project: header.project, modified: Self.modified(url), transcript: url.path, archived: url.path.contains("/archived_sessions/"))
        topic.modified = max(topic.modified, Self.modified(url))
        if !inMetadata {
            if topic.project.isEmpty { topic.project = header.project }
            topic.archived = url.path.contains("/archived_sessions/")
        }
        topic.transcript = url.path
        seenFiles[.codex, default: []].insert(url.path)
        if plan.hasMetadata, plan.metadataByKey[topic.key].map({ $0 != topic }) == true {
            codexMetadataDirtyKeys.insert(topic.key)
        }
        // Reuse only a completed import. Metadata remains authoritative when its title or archive state changes.
        // The metadata pass can write the old uncompressed rollout path back into a topic.
        // A verified immutable cursor is still authoritative if that sibling no longer exists.
        let previousPath = persisted?.transcript
        let matchesSource = previousPath == url.path || (compressed && previousPath.map { Self.normalizedPath($0, relativeTo: locations.codex) == siblingPath } == true && !files.fileExists(atPath: siblingPath))
        var reuse = header.transcriptImported && matchesSource
        if compressed, reuse, inMetadata, topic.title.isEmpty || topic.excerpt.isEmpty {
            if let display = try index.codexRolloutDisplay(path: url.path, owner: topic.key) {
                if topic.title.isEmpty { topic.title = display.title }
                if topic.excerpt.isEmpty { topic.excerpt = display.excerpt }
            } else {
                // Pre-migration cursors had no display provenance. Backfill once from this frame.
                reuse = false
            }
        }
        var fileImported = false
        if compressed && !reuse {
            do {
                let reader = try decoder()
                try index.transaction {
                    try index.upsert(topic)
                    try index.removeMessages(topic.key, prefix: "file:")
                    let metadata = plan.metadataByKey[topic.key]
                    topic.title = ""; topic.excerpt = ""
                    try reader.forEachRecord(checkpoint: checkCancellation) { line, offset in
                        try consume(line, offset: offset, topic: &topic)
                    }
                    guard case .success(let after) = Self.codexFileStamp(url), after == stamp else { throw CodexZstdRollout.Failure.changed }
                    let derived = (title: topic.title, excerpt: topic.excerpt)
                    if let metadata {
                        if !metadata.title.isEmpty { topic.title = metadata.title }
                        if !metadata.excerpt.isEmpty { topic.excerpt = metadata.excerpt }
                    }
                    try index.upsert(topic)
                    try index.cursor(url.path, identity: stamp.compressedCursorPrefix + id, offset: stamp.size, topic: topic.key, kind: "file")
                    try index.saveCodexRolloutDisplay(path: url.path, title: derived.title, excerpt: derived.excerpt)
                }
                fileImported = true
            } catch let error as CodexZstdRollout.Failure {
                noteInvalidFrame(error)
                // The failed transaction was rolled back; retain that file's committed owner only.
                try preserveUnreadableCodexRollout(url, hasMetadata: plan.hasMetadata); return
            }
        } else {
            try index.upsert(topic)
            if !reuse { fileImported = try transcript(url, topic: &topic, clearDerivedFieldsOnRewrite: !plan.hasMetadata) }
        }
        if !reuse, fileImported, var updated = codexHeaders[path] {
            invalidCodexFrames.removeValue(forKey: path)
            updated.transcriptImported = true; codexHeaders[path] = updated
        }
        if plan.hasMetadata, plan.metadataByKey[topic.key].map({ $0 != topic }) == true {
            codexMetadataDirtyKeys.insert(topic.key)
        }
        topics[topic.key] = topic
        plan.imported.insert(id)
        if order % 8 == 0 { progress() }
    }
    @discardableResult
    private func transcript(_ url: URL, topic: inout AITopic, clearDerivedFieldsOnRewrite: Bool = false) throws -> Bool {
        guard let attributes = try? files.attributesOfItem(atPath: url.path), let size = attributes[.size] as? NSNumber,
              let handle = try? FileHandle(forReadingFrom: url) else { completeProviders.remove(topic.provider); return false }
        defer { try? handle.close() }
        let cursor = try index.cursor(url.path)
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.stringValue ?? "0"
        let stamp = String((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        var offset: Int64 = 0
        if let cursor {
            let fields = cursor.identity.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if fields.count == 6, fields[0] == inode, let length = Int(fields[1]), let tailLength = Int(fields[4]), size.int64Value >= cursor.offset {
                let prefix = try handle.read(upToCount: length) ?? Data()
                try handle.seek(toOffset: UInt64(max(0, cursor.offset - Int64(tailLength))))
                let tail = try handle.read(upToCount: tailLength) ?? Data()
                if Self.hash(prefix) == fields[2], Self.hash(tail) == fields[5], size.int64Value > cursor.offset || fields[3] == stamp { offset = cursor.offset }
            }
        }
        if offset == size.int64Value && (size.int64Value > 0 || cursor?.offset == 0) { return true }
        try handle.seek(toOffset: UInt64(offset))
        var buffer = Data(), position = offset
        try index.transaction {
            if offset == 0 {
                try index.removeMessages(topic.key, prefix: "file:")
                if topic.provider == .claude && topic.desktopID.isEmpty {
                    topic.title = ""; topic.project = ""; topic.excerpt = ""
                } else if clearDerivedFieldsOnRewrite {
                    topic.title = ""; topic.excerpt = ""
                }
            }
            while true {
                let remaining = size.int64Value - position - Int64(buffer.count)
                guard remaining > 0 else { break }
                let readCount = Int(min(Int64(256 * 1024), remaining))
                guard let chunk = try handle.read(upToCount: readCount), !chunk.isEmpty else { break }
                try checkCancellation()
                buffer.append(chunk)
                var start = buffer.startIndex
                while let end = buffer[start...].firstIndex(of: 10) {
                    let line = buffer[start..<end]
                    try consume(line, offset: position, topic: &topic)
                    position += Int64(line.count + 1); start = end + 1
                }
                if start > buffer.startIndex { buffer.removeSubrange(buffer.startIndex..<start) }
            }
            // An unfinished append is retried from the last complete JSON record.
            if !buffer.isEmpty, (try? JSONSerialization.jsonObject(with: buffer)) != nil {
                try consume(buffer[...], offset: position, topic: &topic); position += Int64(buffer.count)
            }
            try index.upsert(topic)
            try handle.seek(toOffset: 0)
            let length = min(512, Int(position)), prefix = try handle.read(upToCount: length) ?? Data()
            try handle.seek(toOffset: UInt64(max(0, position - Int64(length))))
            let tail = try handle.read(upToCount: length) ?? Data()
            try index.cursor(url.path, identity: inode + ":" + String(length) + ":" + Self.hash(prefix) + ":" + stamp + ":" + String(length) + ":" + Self.hash(tail), offset: position, topic: topic.key, kind: "file")
        }
        return true
    }
    private func consume(_ line: Data.SubSequence, offset: Int64, topic: inout AITopic) throws {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { return }
        if topic.provider == .claude {
            if topic.project.isEmpty { topic.project = object["cwd"] as? String ?? "" }
            if topic.desktopID.isEmpty {
                if let title = object["customTitle"] as? String ?? object["aiTitle"] as? String { topic.title = title }
            }
        }
        guard let message = topic.provider == .claude ? AITopicTranscript.claude(object) : AITopicTranscript.codex(object) else { return }
        if message.user && topic.title.isEmpty { topic.title = String(message.body.prefix(120)).replacingOccurrences(of: "\n", with: " ") }
        if topic.excerpt.isEmpty { topic.excerpt = String(message.body.prefix(220)) }
        try index.message(topic.key, key: "file:" + String(offset), body: message.body)
    }
    private static func normalizedPath(_ path: String, relativeTo root: URL) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, relativeTo: root).standardizedFileURL.path
    }
    private static func codexFileStamp(_ url: URL) -> CodexStampResult {
        var status = stat()
        let result = url.path.withCString { fstatat(AT_FDCWD, $0, &status, 0) }
        guard result == 0 else { return .failure(errno) }
        return .success(CodexFileStamp(device: UInt64(status.st_dev), inode: UInt64(status.st_ino), size: Int64(status.st_size),
                                       modifiedSeconds: Int64(status.st_mtimespec.tv_sec),
                                       modifiedNanoseconds: Int64(status.st_mtimespec.tv_nsec),
                                       changedSeconds: Int64(status.st_ctimespec.tv_sec),
                                       changedNanoseconds: Int64(status.st_ctimespec.tv_nsec)))
    }
    private static func readHeaderPrefix(_ path: String, count: Int) -> Data {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return Data() }
        defer { Darwin.close(fd) }
        var bytes = [UInt8](repeating: 0, count: count)
        let n = Darwin.pread(fd, &bytes, count, 0)
        return n > 0 ? Data(bytes.prefix(n)) : Data()
    }
    private static func codexDatabasePairStamp(_ url: URL) -> CodexDatabasePairStamp? {
        guard case .success(let dbStamp) = codexFileStamp(url) else { return nil }
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        let walStamp: CodexFileStamp?
        if case .success(let w) = codexFileStamp(walURL) { walStamp = w } else { walStamp = nil }
        let dbHeader = readHeaderPrefix(url.path, count: 100)
        let walHeader = walStamp != nil ? readHeaderPrefix(walURL.path, count: 32) : Data()
        return CodexDatabasePairStamp(path: url.standardizedFileURL.path, db: dbStamp, dbHeader: dbHeader, wal: walStamp, walHeader: walHeader)
    }
    private static func readCodexFirstLine(_ url: URL) throws -> (line: Data, bytesRead: Int) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let maximumHeaderBytes = 128 * 1024
        var line = Data(), bytesRead = 0
        while bytesRead < maximumHeaderBytes {
            let chunk = try handle.read(upToCount: min(4096, maximumHeaderBytes - bytesRead)) ?? Data()
            guard !chunk.isEmpty else { break }
            bytesRead += chunk.count
            if let newline = chunk.firstIndex(of: 10) {
                line.append(contentsOf: chunk[..<newline])
                return (line, bytesRead)
            }
            line.append(chunk)
        }
        return (line, bytesRead)
    }
    private static func fileIdentity(_ url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.systemFileNumber] as? NSNumber)?.stringValue ?? "0"
    }
    private static func modified(_ url: URL) -> Double { AITopicTranscript.modified(url) }
    private static func hash(_ data: Data) -> String { AITopicTranscript.fnv1aHex(data) }
    private static func date(_ value: Any?) -> Double? { AITopicTranscript.parseTimestamp(value) }
}
