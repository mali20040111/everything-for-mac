import Foundation
import Darwin

/// Everything MCP Server — lightweight stdio JSON-RPC 2.0 proxy forwarding to Everything.app
/// over an owner-only (0600) Unix Domain Socket.
private let protocolVersion = "2025-03-26"
private let serverName = "everything-mcp"
private let serverVersion = "1.0.6"

private var customSocketPath: String? {
    if let env = ProcessInfo.processInfo.environment["MACEVERYTHING_IPC_SOCKET"], !env.isEmpty {
        return env
    }
    return nil
}

private var socketPath: String {
    if let custom = customSocketPath { return custom }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Everything/ipc.sock").path
}

private func connectUnixSocket(path: String) -> Int32 {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }

    var nosig: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
    var tv = timeval(tv_sec: 15, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count < maxLen else {
        Darwin.close(fd)
        return -1
    }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
            for (i, b) in pathBytes.enumerated() { dst[i] = CChar(bitPattern: b) }
            dst[pathBytes.count] = 0
        }
    }
    let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
    let connected = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, addrLen)
        }
    }
    guard connected == 0 else {
        Darwin.close(fd)
        return -1
    }
    return fd
}

private func locateEverythingApp() -> String? {
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let candidate = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    if candidate.pathExtension == "app", FileManager.default.fileExists(atPath: candidate.path) {
        return candidate.path
    }
    let fallback = "/Applications/Everything.app"
    return FileManager.default.fileExists(atPath: fallback) ? fallback : nil
}

private func tryAutoLaunchAndConnect(path: String) -> Int32 {
    guard customSocketPath == nil else { return -1 }
    if let prefs = UserDefaults(suiteName: "com.mali.maceverything"),
       let enabled = prefs.object(forKey: "mcpServerEnabled") as? Bool, !enabled {
        return -1
    }
    guard let appPath = locateEverythingApp() else { return -1 }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    task.arguments = ["-g", "-a", appPath]
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return -1 }
    for _ in 0..<30 {
        usleep(100_000)
        let fd = connectUnixSocket(path: path)
        if fd >= 0 { return fd }
    }
    return -1
}

private func sendIPC(method: String, params: [String: Any] = [:]) -> Result<[String: Any], Error> {
    let path = socketPath
    var fd = connectUnixSocket(path: path)
    if fd < 0 {
        fd = tryAutoLaunchAndConnect(path: path)
    }
    guard fd >= 0 else {
        return .failure(NSError(domain: "maceverything-mcp", code: Int(errno), userInfo: [
            NSLocalizedDescriptionKey: "Cannot connect to Everything.app (\(path)). Make sure Everything is running and Local MCP Service is enabled in Settings."
        ]))
    }
    defer { Darwin.close(fd) }

    let payload: [String: Any] = ["method": method, "params": params]
    guard var encoded = try? JSONSerialization.data(withJSONObject: payload) else {
        return .failure(NSError(domain: "maceverything-mcp", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode IPC request"]))
    }
    encoded.append(10)

    let written = encoded.withUnsafeBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return false }
        var sent = 0
        while sent < encoded.count {
            let n = Darwin.write(fd, base.advanced(by: sent), encoded.count - sent)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
    guard written else {
        return .failure(NSError(domain: "maceverything-mcp", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed writing IPC request"]))
    }

    var responseData = Data()
    var buf = [UInt8](repeating: 0, count: 8192)
    let maxResponseBytes = 16 * 1024 * 1024
    while responseData.count < maxResponseBytes {
        let n = Darwin.read(fd, &buf, buf.count)
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { break }
        if let nl = buf[0..<n].firstIndex(of: 10) {
            responseData.append(buf, count: nl)
            break
        }
        responseData.append(buf, count: n)
    }
    guard let parsed = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] else {
        return .failure(NSError(domain: "maceverything-mcp", code: 4, userInfo: [NSLocalizedDescriptionKey: "Invalid response from Everything.app"]))
    }
    if parsed["ok"] as? Bool == true, let result = parsed["result"] as? [String: Any] {
        return .success(result)
    }
    let message = (parsed["error"] as? String) ?? "Unknown IPC error"
    return .failure(NSError(domain: "maceverything-mcp", code: 5, userInfo: [NSLocalizedDescriptionKey: message]))
}

private let toolDefinitions: [[String: Any]] = [
    [
        "name": "search_files",
        "description": "Search indexed files and folders across the Mac in milliseconds using Everything query syntax (supports ext:, kind:, music:, video:, application:, size:, dm:, path:, parent:, depth:, len:, ww:, wfn:, case:, regex:, glob *, !exclude, | OR, and Pinyin).",
        "inputSchema": [
            "type": "object",
            "properties": [
                "query": ["type": "string", "description": "Everything search query string"],
                "kind": ["type": "string", "description": "Optional kind filter: file, folder, app, doc, image, video, audio, code, archive (file excludes folders and apps)"],
                "sort": ["type": "string", "description": "Optional sort order: relevance (default), modified, size, name"],
                "limit": ["type": "integer", "description": "Maximum number of results to return (default 50, max 200)"]
            ],
            "required": ["query"]
        ]
    ],
    [
        "name": "recent_files",
        "description": "List the most recently modified files indexed by Everything.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "kind": ["type": "string", "description": "Optional kind filter: file, folder, app, doc, image, video, audio, code, archive (file excludes folders and apps)"],
                "limit": ["type": "integer", "description": "Maximum number of results to return (default 30, max 200)"]
            ]
        ]
    ],
    [
        "name": "index_status",
        "description": "Get Everything index statistics: indexed file counts, online volumes, and installed local AI topic providers.",
        "inputSchema": [
            "type": "object",
            "properties": [:]
        ]
    ],
    [
        "name": "search_ai_topics",
        "description": "Full-text search across local AI coding conversations indexed on this Mac (only installed platforms such as Claude Code, Codex, WorkBuddy, Antigravity, DeepSeek Harness, Cursor, OpenCode).",
        "inputSchema": [
            "type": "object",
            "properties": [
                "query": ["type": "string", "description": "Search keywords (empty string lists most recent conversations)"],
                "provider": ["type": "string", "description": "Optional platform filter: claude, codex, workbuddy, antigravity, harness, cursor, opencode"],
                "limit": ["type": "integer", "description": "Maximum topics to return (default 30, max 100)"]
            ]
        ]
    ],
    [
        "name": "read_ai_topic",
        "description": "Read recent messages and metadata from a specific local AI conversation topic key (returned by search_ai_topics).",
        "inputSchema": [
            "type": "object",
            "properties": [
                "key": ["type": "string", "description": "Topic key in '<provider>:<id>' format from search_ai_topics"],
                "limit": ["type": "integer", "description": "Maximum number of recent messages to return (default 20, max 100)"]
            ],
            "required": ["key"]
        ]
    ]
]

private func writeJSONLine(_ object: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
    data.append(10)
    FileHandle.standardOutput.write(data)
}

private func handleToolCall(name: String, arguments: [String: Any]) -> [String: Any] {
    let ipcResult: Result<[String: Any], Error>
    switch name {
    case "search_files", "recent_files", "index_status", "search_ai_topics", "read_ai_topic":
        ipcResult = sendIPC(method: name, params: arguments)
    default:
        return [
            "content": [["type": "text", "text": "Unknown tool: \(name)"]],
            "isError": true
        ]
    }
    switch ipcResult {
    case .success(let payload):
        let pretty = (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return [
            "content": [["type": "text", "text": pretty]],
            "isError": false
        ]
    case .failure(let error):
        return [
            "content": [["type": "text", "text": error.localizedDescription]],
            "isError": true
        ]
    }
}

private func handleRequest(_ line: String) {
    guard let data = line.data(using: .utf8),
          let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let method = req["method"] as? String else { return }

    let id = req["id"]
    let isNotification = (id == nil)

    switch method {
    case "initialize":
        guard let id else { return }
        writeJSONLine([
            "jsonrpc": "2.0",
            "id": id,
            "result": [
                "protocolVersion": protocolVersion,
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": serverName, "version": serverVersion]
            ]
        ])
    case "notifications/initialized":
        return
    case "ping":
        guard let id else { return }
        writeJSONLine(["jsonrpc": "2.0", "id": id, "result": [:]])
    case "tools/list":
        guard let id else { return }
        writeJSONLine(["jsonrpc": "2.0", "id": id, "result": ["tools": toolDefinitions]])
    case "tools/call":
        guard let id else { return }
        let params = req["params"] as? [String: Any] ?? [:]
        let name = params["name"] as? String ?? ""
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        writeJSONLine(["jsonrpc": "2.0", "id": id, "result": handleToolCall(name: name, arguments: arguments)])
    default:
        if !isNotification, let id {
            writeJSONLine([
                "jsonrpc": "2.0",
                "id": id,
                "error": ["code": -32601, "message": "Method not found: \(method)"]
            ])
        }
    }
}

while let line = readLine(strippingNewline: true) {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { handleRequest(trimmed) }
}
