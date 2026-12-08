import AppKit

/// Opens folders in a detected terminal app and files/folders in a detected code editor.
enum DeveloperActions {
    private static let terminalBundleIDs = [
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "com.googlecode.iterm2",
        "com.apple.Terminal"
    ]
    private static let editorBundleIDs = [
        "com.google.antigravity",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.microsoft.VSCode",
        "dev.zed.Zed",
        "com.exafunction.windsurf",
        "com.apple.dt.Xcode"
    ]

    static func terminalAppURL() -> URL? {
        if let preferred = UserDefaults.standard.string(forKey: "preferredTerminal"), !preferred.isEmpty, preferred != "auto",
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: preferred) {
            return url
        }
        for id in terminalBundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        }
        return nil
    }

    static func editorAppURL() -> URL? {
        if let preferred = UserDefaults.standard.string(forKey: "preferredEditor"), !preferred.isEmpty, preferred != "auto",
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: preferred) {
            return url
        }
        for id in editorBundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        }
        return nil
    }

    @discardableResult
    static func openInTerminal(path: String, isDirectory: Bool) -> Bool {
        let target = isDirectory ? URL(fileURLWithPath: path) : URL(fileURLWithPath: path).deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: target.path), let app = terminalAppURL() else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([target], withApplicationAt: app, configuration: config, completionHandler: nil)
        return true
    }

    @discardableResult
    static func openInEditor(urls: [URL]) -> Bool {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty, let app = editorAppURL() else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(existing, withApplicationAt: app, configuration: config, completionHandler: nil)
        return true
    }
}
