import Foundation

/// A user-defined custom alias record bound to an installed application.
public struct AppAliasEntry: Codable, Equatable, Identifiable {
    public var id: String { key }
    /// Preferred stable identifier: lowercased CFBundleIdentifier when available, else canonical app path.
    public let key: String
    public var appName: String
    public var appPath: String
    public var aliases: [String]

    public init(key: String, appName: String, appPath: String, aliases: [String]) {
        self.key = key
        self.appName = appName
        self.appPath = appPath
        self.aliases = aliases
    }
}

/// Persists user-defined search aliases for applications (Layer 3 fallback for niche/custom apps).
public final class AppAliasStore {
    public static let changed = Notification.Name("com.mali.maceverything.appAliasesChanged")
    public static let defaultURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Everything/app-aliases.json")

    private let lock = NSLock()
    private let fileURL: URL?
    private var entriesByKey: [String: AppAliasEntry] = [:]
    private var keyByPath: [String: String] = [:]

    public init(fileURL: URL? = AppAliasStore.defaultURL) {
        self.fileURL = fileURL
        load()
    }

    /// Parses user-entered alias text separated by commas, Chinese commas, semicolons, ideographic commas,
    /// newlines, or spaces. Double quotes preserve multi-word phrases such as `"apple music"`.
    public static func parseAliases(_ raw: String) -> [String] {
        let normalized = raw.precomposedStringWithCanonicalMapping
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        let hardSeparators: Set<Character> = [",", "，", ";", "；", "、", "\n", "\r", "\t"]

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { tokens.append(trimmed) }
            current.removeAll(keepingCapacity: true)
        }

        for ch in normalized {
            if ch == "\"" {
                inQuotes.toggle()
                continue
            }
            if !inQuotes && (hardSeparators.contains(ch) || ch == " ") {
                flush()
            } else {
                current.append(ch)
            }
        }
        flush()

        var seen: Set<String> = []
        var unique: [String] = []
        for token in tokens {
            let folded = token.lowercased()
            if seen.insert(folded).inserted {
                unique.append(token)
            }
        }
        return unique
    }

    public static func formatAliases(_ aliases: [String]) -> String {
        aliases.map { alias in
            alias.contains(" ") ? "\"\(alias)\"" : alias
        }.joined(separator: ", ")
    }

    public static func canonicalKey(bundleID: String?, path: String) -> String {
        if let bundleID {
            let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty { return "bundle:\(trimmed)" }
        }
        return "path:\(canonicalPath(path))"
    }

    public static func canonicalPath(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return standardized.precomposedStringWithCanonicalMapping.lowercased()
    }

    public static func bundleIdentifier(atAppPath path: String) -> String? {
        let plistURL = URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = dict["CFBundleIdentifier"] as? String else { return nil }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func allEntries() -> [AppAliasEntry] {
        lock.lock()
        let values = Array(entriesByKey.values)
        lock.unlock()
        return values.sorted {
            let cmp = $0.appName.localizedCaseInsensitiveCompare($1.appName)
            return cmp == .orderedSame ? $0.key < $1.key : cmp == .orderedAscending
        }
    }

    public func aliases(bundleID: String?, path: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if let bundleID {
            let key = Self.canonicalKey(bundleID: bundleID, path: path)
            if let entry = entriesByKey[key] { return entry.aliases }
        }
        let pathKey = Self.canonicalKey(bundleID: nil, path: path)
        if let entry = entriesByKey[pathKey] { return entry.aliases }
        if let mappedKey = keyByPath[Self.canonicalPath(path)], let entry = entriesByKey[mappedKey] {
            return entry.aliases
        }
        return []
    }

    public func setAliases(_ aliases: [String], bundleID: String?, appName: String, appPath: String) {
        let cleaned = Self.parseAliases(Self.formatAliases(aliases))
        let primaryKey = Self.canonicalKey(bundleID: bundleID, path: appPath)
        let fallbackPathKey = Self.canonicalKey(bundleID: nil, path: appPath)
        let normalizedPath = Self.canonicalPath(appPath)

        lock.lock()
        // Remove stale path-only key if we now have a bundle ID key for the same app.
        if primaryKey != fallbackPathKey, entriesByKey[fallbackPathKey] != nil {
            entriesByKey.removeValue(forKey: fallbackPathKey)
        }
        if cleaned.isEmpty {
            if let removed = entriesByKey.removeValue(forKey: primaryKey) {
                keyByPath.removeValue(forKey: Self.canonicalPath(removed.appPath))
            }
            keyByPath.removeValue(forKey: normalizedPath)
        } else {
            let displayName = appName.hasSuffix(".app") ? String(appName.dropLast(4)) : appName
            let entry = AppAliasEntry(key: primaryKey, appName: displayName, appPath: appPath, aliases: cleaned)
            entriesByKey[primaryKey] = entry
            keyByPath[normalizedPath] = primaryKey
        }
        let snapshot = Array(entriesByKey.values)
        lock.unlock()

        persist(snapshot)
        notifyChange()
    }

    public func removeEntry(key: String) {
        lock.lock()
        if let removed = entriesByKey.removeValue(forKey: key) {
            keyByPath.removeValue(forKey: Self.canonicalPath(removed.appPath))
        }
        let snapshot = Array(entriesByKey.values)
        lock.unlock()

        persist(snapshot)
        notifyChange()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([AppAliasEntry].self, from: data) else { return }
        lock.lock()
        entriesByKey.removeAll()
        keyByPath.removeAll()
        for entry in decoded where !entry.aliases.isEmpty {
            entriesByKey[entry.key] = entry
            if !entry.appPath.isEmpty {
                keyByPath[Self.canonicalPath(entry.appPath)] = entry.key
            }
        }
        lock.unlock()
    }

    private func persist(_ entries: [AppAliasEntry]) {
        guard let fileURL else { return }
        let sorted = entries.sorted { $0.key < $1.key }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sorted) else { return }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    private func notifyChange() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: Self.changed, object: self)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.changed, object: self)
            }
        }
    }
}
