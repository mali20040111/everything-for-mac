import Foundation
import ServiceManagement

/// Manages Launch at Login using SMAppService with a standard user LaunchAgent fallback
/// so ad-hoc signed open-source builds also reliably launch at login.
enum LoginItemManager {
    static let label = "com.mali.maceverything"

    static var defaultAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled || FileManager.default.fileExists(atPath: defaultAgentURL.path)
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            var smError: Error?
            do {
                try SMAppService.mainApp.register()
            } catch {
                smError = error
            }
            if SMAppService.mainApp.status == .enabled {
                try? removeLaunchAgent(at: defaultAgentURL)
                return
            }
            let appPath = resolvedAppBundlePath()
            if FileManager.default.fileExists(atPath: appPath) {
                try writeLaunchAgent(at: defaultAgentURL, appPath: appPath)
                return
            }
            if let smError { throw smError }
        } else {
            if SMAppService.mainApp.status != .notRegistered && SMAppService.mainApp.status != .notFound {
                try? SMAppService.mainApp.unregister()
            }
            try removeLaunchAgent(at: defaultAgentURL)
        }
    }

    static func resolvedAppBundlePath(bundlePath: String = Bundle.main.bundlePath) -> String {
        if bundlePath.hasSuffix(".app") { return bundlePath }
        return "/Applications/Everything.app"
    }

    static func writeLaunchAgent(at url: URL, appPath: String) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-g", "-a", appPath],
            "RunAtLoad": true,
            "KeepAlive": false
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }

    static func removeLaunchAgent(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
