import Foundation

/// Persists pinned / saved search queries in UserDefaults.
final class SavedSearches {
    private let defaults: UserDefaults
    private let key = "savedQueries"
    private let seededKey = "savedQueriesSeeded"
    static let starterQueries = ["dm:today", "size:>100mb", "ext:pdf dm:month"]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if !defaults.bool(forKey: seededKey) {
            if defaults.stringArray(forKey: key) == nil {
                defaults.set(Self.starterQueries, forKey: key)
            }
            defaults.set(true, forKey: seededKey)
        }
    }

    var entries: [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    func contains(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && entries.contains(trimmed)
    }

    @discardableResult
    func toggle(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var list = entries
        if let idx = list.firstIndex(of: trimmed) {
            list.remove(at: idx)
            defaults.set(list, forKey: key)
            return false
        } else {
            list.insert(trimmed, at: 0)
            if list.count > 20 { list = Array(list.prefix(20)) }
            defaults.set(list, forKey: key)
            return true
        }
    }

    func remove(_ query: String) {
        var list = entries
        list.removeAll { $0 == query }
        defaults.set(list, forKey: key)
    }
}
