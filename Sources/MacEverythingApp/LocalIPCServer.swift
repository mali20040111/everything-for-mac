import Foundation
import Darwin
import MacEverythingCore

/// Owner-only (0600) Unix Domain Socket IPC server powering `maceverything-mcp` and local automation.
/// Exposes zero network ports and never accepts connections from other local users.
final class LocalIPCServer {
    static var defaultSocketPath: String {
        if let override = ProcessInfo.processInfo.environment["MACEVERYTHING_IPC_SOCKET"], !override.isEmpty {
            return override
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Everything/ipc.sock").path
    }

    private let socketPath: String
    private let sourcesProvider: () -> [SearchSource]
    private let topics: AITopicManager
    private let queue = DispatchQueue(label: "com.mali.maceverything.ipc", qos: .userInitiated, attributes: .concurrent)
    private let acceptQueue = DispatchQueue(label: "com.mali.maceverything.ipc.accept", qos: .utility)
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let lock = NSLock()
    private(set) var isRunning = false

    init(socketPath: String = LocalIPCServer.defaultSocketPath,
         sourcesProvider: @escaping () -> [SearchSource],
         topics: AITopicManager) {
        self.socketPath = socketPath
        self.sourcesProvider = sourcesProvider
        self.topics = topics
    }

    deinit { stop() }

    @discardableResult
    func start() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !isRunning else { return true }

        let dir = (socketPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        var nosig: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags >= 0 { _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            Darwin.close(fd)
            return false
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                for (idx, b) in pathBytes.enumerated() { dst[idx] = CChar(bitPattern: b) }
                dst[pathBytes.count] = 0
            }
        }

        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, addrLen)
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return false
        }
        _ = chmod(socketPath, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            unlink(socketPath)
            return false
        }

        listenFD = fd
        isRunning = true

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptClients() }
        source.setCancelHandler { [fd] in Darwin.close(fd) }
        acceptSource = source
        source.resume()
        return true
    }

    func stop() {
        lock.lock()
        let source = acceptSource
        acceptSource = nil
        listenFD = -1
        let wasRunning = isRunning
        isRunning = false
        lock.unlock()
        source?.cancel()
        if wasRunning { unlink(socketPath) }
    }

    private func acceptClients() {
        while true {
            var clientAddr = sockaddr()
            var clientLen = socklen_t(MemoryLayout<sockaddr>.size)
            let fd: Int32 = lock.withLock { listenFD }
            guard fd >= 0 else { return }
            let clientFD = Darwin.accept(fd, &clientAddr, &clientLen)
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }
            var nosig: Int32 = 1
            _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
            var tv = timeval(tv_sec: 10, tv_usec: 0)
            _ = setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            queue.async { [weak self] in
                self?.handleClient(clientFD)
            }
        }
    }

    private func handleClient(_ fd: Int32) {
        defer { Darwin.close(fd) }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let maxRequestBytes = 64 * 1024
        while data.count < maxRequestBytes {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            let foundNewline = buf[0..<n].firstIndex(of: 10)
            if let nl = foundNewline {
                data.append(buf, count: nl)
                break
            }
            data.append(buf, count: n)
        }
        let responseObj = processRequest(data)
        guard var out = try? JSONSerialization.data(withJSONObject: responseObj) else { return }
        out.append(10)
        out.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < out.count {
                let n = Darwin.write(fd, base.advanced(by: sent), out.count - sent)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private func processRequest(_ data: Data) -> [String: Any] {
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = json["method"] as? String else {
            return ["ok": false, "error": "Invalid JSON request"]
        }
        let params = json["params"] as? [String: Any] ?? [:]
        switch method {
        case "index_status":
            return ["ok": true, "result": handleStatus()]
        case "search_files":
            return handleSearchFiles(params, recentOnly: false)
        case "recent_files":
            return handleSearchFiles(params, recentOnly: true)
        case "search_ai_topics":
            return handleSearchAITopics(params)
        case "read_ai_topic":
            return handleReadAITopic(params)
        default:
            return ["ok": false, "error": "Unknown method: \(method)"]
        }
    }

    private func handleStatus() -> [String: Any] {
        let sources = sourcesProvider()
        var totalEntries = 0
        var sourceList: [[String: Any]] = []
        for source in sources {
            let live = source.store.read { source.store.liveCount }
            totalEntries += live
            sourceList.append([
                "id": source.id,
                "name": source.displayName.isEmpty ? "Startup Disk" : source.displayName,
                "root": source.store.rootPath,
                "online": source.isOnline,
                "entries": live
            ])
        }
        let summaries = (try? topics.readProviderSummaries()) ?? [:]
        let installed = topics.installedProvidersSnapshot
        let providers: [[String: Any]] = AITopicProvider.allCases.compactMap { provider in
            let count = summaries[provider]?.count ?? 0
            guard installed.contains(provider) || count > 0 else { return nil }
            return [
                "id": provider.rawValue,
                "name": provider.name,
                "installed": installed.contains(provider),
                "enabled": topics.isProviderEnabled(provider),
                "count": count
            ]
        }
        return [
            "indexed_entries": totalEntries,
            "sources": sourceList,
            "ai_topics_enabled": topics.isEnabled,
            "ai_topics_count": summaries.values.reduce(0) { $0 + $1.count },
            "ai_providers": providers
        ]
    }

    private func handleSearchFiles(_ params: [String: Any], recentOnly: Bool) -> [String: Any] {
        let sources = sourcesProvider()
        guard !sources.isEmpty else {
            return ["ok": true, "result": ["total": 0, "elapsed_ms": 0.0, "items": []]]
        }
        let queryString = recentOnly ? "" : (params["query"] as? String ?? "")
        let limit = max(1, min(200, (params["limit"] as? Int) ?? (recentOnly ? 30 : 50)))
        var options = SearchOptions()
        options.pinyin = UserDefaults.standard.object(forKey: "pinyinEnabled") as? Bool ?? true
        if let kindStr = params["kind"] as? String {
            let normalizedKind = kindStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalizedKind == "file" || normalizedKind == "files" {
                options.filter = .files
            } else if !normalizedKind.isEmpty, let k = Query.kindValue(normalizedKind) {
                options.kind = k
            }
        }
        if let sortStr = params["sort"] as? String {
            switch sortStr.lowercased() {
            case "modified", "dm": options.sort = .modified
            case "size": options.sort = .size
            case "name": options.sort = .name; options.ascending = true
            default: options.sort = .relevance
            }
        } else if recentOnly {
            options.sort = .modified
        }

        let query = Query.parse(queryString, store: sources.first?.store)
        var items: [[String: Any]] = []
        let total: Int
        let elapsedMs: Double

        func makeFileItem(source: SearchSource, id: UInt32) -> [String: Any]? {
            let store = source.store
            guard Int(id) < store.count, store.isLive(id) else { return nil }
            let isDir = (store.flags[Int(id)] & SiftFlag.dir) != 0 && (store.flags[Int(id)] & SiftFlag.package) == 0
            return [
                "name": store.name(id),
                "path": store.path(id),
                "size": store.size(id),
                "modified": store.mtime[Int(id)],
                "kind": Self.kindName(store.kind[Int(id)]),
                "is_dir": isDir,
                "source": source.displayName.isEmpty ? "Startup Disk" : source.displayName
            ]
        }

        if sources.count == 1 {
            let source = sources[0]
            guard let res = Searcher.search(query, options: options, in: source.store) else {
                return ["ok": false, "error": "Search cancelled"]
            }
            total = res.total
            elapsedMs = res.elapsedMs
            let slice = res.items.prefix(limit)
            source.store.read {
                for id in slice {
                    if let entry = makeFileItem(source: source, id: id) { items.append(entry) }
                }
            }
        } else {
            guard let res = MultiSearcher.search(query, options: options, in: sources) else {
                return ["ok": false, "error": "Search cancelled"]
            }
            total = res.total
            elapsedMs = res.elapsedMs
            let slice = Array(res.items.prefix(limit))
            var materialized = [[String: Any]?](repeating: nil, count: slice.count)
            var bySource: [Int: [(pos: Int, id: UInt32)]] = [:]
            for (pos, hit) in slice.enumerated() {
                bySource[hit.sourceIndex, default: []].append((pos, hit.entryID))
            }
            for (sourceIndex, entries) in bySource {
                let source = res.sources[sourceIndex]
                source.store.read {
                    for (pos, id) in entries {
                        materialized[pos] = makeFileItem(source: source, id: id)
                    }
                }
            }
            items = materialized.compactMap { $0 }
        }

        return [
            "ok": true,
            "result": [
                "total": total,
                "returned": items.count,
                "elapsed_ms": (elapsedMs * 100).rounded() / 100,
                "items": items
            ]
        ]
    }

    private func handleSearchAITopics(_ params: [String: Any]) -> [String: Any] {
        guard topics.isEnabled else {
            return ["ok": true, "result": ["elapsed_ms": 0.0, "topics": []]]
        }
        let query = (params["query"] as? String) ?? ""
        let limit = max(1, min(100, (params["limit"] as? Int) ?? 30))
        let provider = (params["provider"] as? String).flatMap { AITopicProvider(rawValue: $0.lowercased()) }
        do {
            let found = try topics.readSearch(query, provider: provider, limit: limit, isCancelled: { false })
            let list: [[String: Any]] = found.topics.map { topic in
                [
                    "key": topic.key,
                    "id": topic.id,
                    "provider": topic.provider.rawValue,
                    "provider_name": topic.provider.name,
                    "title": topic.title,
                    "project": topic.project,
                    "modified": topic.modified,
                    "excerpt": topic.excerpt,
                    "resume_command": topic.resumeCommand
                ]
            }
            return [
                "ok": true,
                "result": [
                    "elapsed_ms": (found.elapsedMs * 100).rounded() / 100,
                    "returned": list.count,
                    "topics": list
                ]
            ]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private func handleReadAITopic(_ params: [String: Any]) -> [String: Any] {
        guard topics.isEnabled else {
            return ["ok": false, "error": "AI Topics search is disabled"]
        }
        guard let key = params["key"] as? String, !key.isEmpty else {
            return ["ok": false, "error": "Missing required parameter: key"]
        }
        let limit = max(1, min(100, (params["limit"] as? Int) ?? 20))
        let (topic, messages) = topics.readTopicPreview(for: key, limit: limit)
        guard let topic else {
            return ["ok": false, "error": "Topic not found: \(key)"]
        }
        return [
            "ok": true,
            "result": [
                "key": topic.key,
                "provider": topic.provider.rawValue,
                "provider_name": topic.provider.name,
                "title": topic.title,
                "project": topic.project,
                "modified": topic.modified,
                "resume_command": topic.resumeCommand,
                "messages": messages
            ]
        ]
    }

    private static func kindName(_ kind: UInt8) -> String {
        if kind >= 1 && Int(kind) <= Query.kindNames.count {
            return Query.kindNames[Int(kind) - 1]
        }
        return "other"
    }
}
