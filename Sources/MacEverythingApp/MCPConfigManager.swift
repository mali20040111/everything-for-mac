import AppKit
import SwiftUI

enum MCPClient: String, CaseIterable, Identifiable {
    case claudeCode
    case claudeDesktop
    case codex
    case cursor
    case antigravity
    case opencode

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .claudeDesktop: return "Claude Desktop"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
        case .opencode: return "OpenCode"
        }
    }

    var configURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .claudeCode:
            return home.appendingPathComponent(".claude.json")
        case .claudeDesktop:
            return home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        case .codex:
            return home.appendingPathComponent(".codex/config.toml")
        case .cursor:
            return home.appendingPathComponent(".cursor/mcp.json")
        case .antigravity:
            return home.appendingPathComponent(".gemini/config/mcp_config.json")
        case .opencode:
            return home.appendingPathComponent(".config/opencode/opencode.json")
        }
    }

    var isDetectedOnMachine: Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        switch self {
        case .claudeCode:
            return fm.fileExists(atPath: home.appendingPathComponent(".claude.json").path)
                || fm.fileExists(atPath: home.appendingPathComponent(".claude").path)
                || AITopicInstallation.installed().contains(.claude)
        case .claudeDesktop:
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") != nil
        case .codex:
            return fm.fileExists(atPath: home.appendingPathComponent(".codex").path)
                || AITopicInstallation.installed().contains(.codex)
        case .cursor:
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.todesktop.230313mzl4w4u92") != nil
        case .antigravity:
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") != nil
                || fm.fileExists(atPath: home.appendingPathComponent(".gemini/config/mcp_config.json").path)
                || fm.fileExists(atPath: home.appendingPathComponent(".gemini/antigravity").path)
        case .opencode:
            return AITopicInstallation.installed().contains(.opencode)
        }
    }
}

enum MCPConfigManager {
    static let serverKey = "everything"
    private static let legacyServerKeys = ["maceverything", "oilfind"]

    static var mcpBinaryPath: String {
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let bundled = execDir.appendingPathComponent("everything-mcp").path
            if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        }
        return "/Applications/Everything.app/Contents/MacOS/everything-mcp"
    }

    static var detectedClients: [MCPClient] {
        MCPClient.allCases.filter(\.isDetectedOnMachine)
    }

    static func isEnabled(for client: MCPClient) -> Bool {
        isEnabled(for: client, at: client.configURL)
    }

    static func isEnabled(for client: MCPClient, at url: URL) -> Bool {
        if client == .codex {
            return isCodexTOMLEnabled(at: url)
        }
        guard let root = readJSON(at: url) else { return false }
        if client == .opencode {
            let mcp = root["mcp"] as? [String: Any]
            return mcp?[serverKey] != nil
        }
        let servers = root["mcpServers"] as? [String: Any]
        return servers?[serverKey] != nil
    }

    static func setEnabled(_ enabled: Bool, for client: MCPClient) {
        setEnabled(enabled, for: client, at: client.configURL)
    }

    static func setEnabled(_ enabled: Bool, for client: MCPClient, at url: URL) {
        if client == .codex {
            setCodexTOMLEnabled(enabled, at: url)
            return
        }
        if enabled { enable(for: client, at: url) } else { disable(for: client, at: url) }
    }

    private static let codexSectionHeader = "[mcp_servers.\(serverKey)]"
    private static let removableCodexHeaders = Set([codexSectionHeader] + legacyServerKeys.map { "[mcp_servers.\($0)]" })

    private static func isCodexTOMLEnabled(at url: URL) -> Bool {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .contains { $0.trimmingCharacters(in: .whitespaces) == codexSectionHeader }
    }

    private static func setCodexTOMLEnabled(_ enabled: Bool, at url: URL) {
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let lines = existing.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var cleaned: [String] = []
        var skipping = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if removableCodexHeaders.contains(trimmed) {
                skipping = true
                continue
            }
            if skipping && trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                skipping = false
            }
            if !skipping { cleaned.append(line) }
        }
        while cleaned.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            cleaned.removeLast()
        }
        if enabled {
            if !cleaned.isEmpty { cleaned.append("") }
            let escaped = mcpBinaryPath
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            cleaned.append(codexSectionHeader)
            cleaned.append("command = \"\(escaped)\"")
            cleaned.append("args = []")
        }
        let output = cleaned.isEmpty ? "" : cleaned.joined(separator: "\n") + "\n"
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? output.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func enable(for client: MCPClient, at url: URL) {
        var root = readJSON(at: url) ?? [:]
        if client == .opencode {
            var mcp = root["mcp"] as? [String: Any] ?? [:]
            for legacy in legacyServerKeys { mcp.removeValue(forKey: legacy) }
            mcp[serverKey] = [
                "type": "local",
                "command": [mcpBinaryPath],
                "enabled": true
            ] as [String: Any]
            root["mcp"] = mcp
        } else {
            var servers = root["mcpServers"] as? [String: Any] ?? [:]
            for legacy in legacyServerKeys { servers.removeValue(forKey: legacy) }
            servers[serverKey] = [
                "command": mcpBinaryPath,
                "args": [String]()
            ] as [String: Any]
            root["mcpServers"] = servers
        }
        writeJSON(root, to: url)
    }

    private static func disable(for client: MCPClient, at url: URL) {
        guard var root = readJSON(at: url) else { return }
        if client == .opencode {
            guard var mcp = root["mcp"] as? [String: Any] else { return }
            mcp.removeValue(forKey: serverKey)
            for legacy in legacyServerKeys { mcp.removeValue(forKey: legacy) }
            if mcp.isEmpty { root.removeValue(forKey: "mcp") } else { root["mcp"] = mcp }
        } else {
            guard var servers = root["mcpServers"] as? [String: Any] else { return }
            servers.removeValue(forKey: serverKey)
            for legacy in legacyServerKeys { servers.removeValue(forKey: legacy) }
            if servers.isEmpty { root.removeValue(forKey: "mcpServers") } else { root["mcpServers"] = servers }
        }
        writeJSON(root, to: url)
    }

    private static func readJSON(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func writeJSON(_ dict: [String: Any], to url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

struct MCPSettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var copied = false
    @State private var detectedClients: [MCPClient] = []
    @State private var clientStates: [MCPClient: Bool] = [:]

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Toggle(L10n.text("mcp.enabled"), isOn: Binding(get: { model.mcpEnabled }, set: model.setMCPEnabled))
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(nsColor: model.mcpRunning ? .systemGreen : .tertiaryLabelColor))
                        .frame(width: 7, height: 7)
                    Text(L10n.text(model.mcpRunning ? "mcp.statusRunning" : "mcp.statusStopped"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text(L10n.text("mcp.hint"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if detectedClients.isEmpty {
                Text(L10n.text("mcp.noClients"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 3)
            } else {
                Text(L10n.text("mcp.clientsHint"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(detectedClients) { client in
                    Toggle(client.displayName, isOn: Binding(
                        get: { clientStates[client] ?? MCPConfigManager.isEnabled(for: client) },
                        set: { value in
                            MCPConfigManager.setEnabled(value, for: client)
                            clientStates[client] = MCPConfigManager.isEnabled(for: client)
                        }
                    ))
                    .padding(.vertical, 3)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.text("mcp.binaryLabel"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.text(copied ? "mcp.copied" : "mcp.copyPath")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(MCPConfigManager.mcpBinaryPath, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    }
                    .controlSize(.small)
                }
                Text(MCPConfigManager.mcpBinaryPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(MCPConfigManager.mcpBinaryPath)
            }
            .padding(.vertical, 2)
        }
        .onAppear {
            let clients = MCPConfigManager.detectedClients
            detectedClients = clients
            for client in clients {
                clientStates[client] = MCPConfigManager.isEnabled(for: client)
            }
        }
    }
}
