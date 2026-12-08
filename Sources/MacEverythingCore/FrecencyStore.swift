import Foundation

/// Tracks recently and frequently opened paths to boost launcher-grade relevance.
public final class FrecencyStore {
    public struct Entry: Codable, Equatable {
        public var count: Int
        public var lastOpened: Double
        public init(count: Int, lastOpened: Double) {
            self.count = count; self.lastOpened = lastOpened
        }
    }

    private let lock = NSLock()
    private let fileURL: URL?
    private let maxEntries: Int
    private var entries: [String: Entry] = [:]
    private let saveQueue = DispatchQueue(label: "com.mali.maceverything.frecency", qos: .utility)

    public static let defaultURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Mac Everything/frecency.json")

    public init(fileURL: URL? = FrecencyStore.defaultURL, maxEntries: Int = 1000) {
        self.fileURL = fileURL
        self.maxEntries = max(16, maxEntries)
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        }
    }

    public func record(path: String, now: Double = Date().timeIntervalSince1970) {
        let key = path.precomposedStringWithCanonicalMapping
        guard !key.isEmpty else { return }
        let snapshot: [String: Entry] = lock.withLock {
            var entry = entries[key] ?? Entry(count: 0, lastOpened: now)
            entry.count += 1
            entry.lastOpened = now
            entries[key] = entry
            if entries.count > maxEntries {
                let ranked = entries.sorted { score($0.value, now: now) > score($1.value, now: now) }
                entries = Dictionary(uniqueKeysWithValues: ranked.prefix(maxEntries).map { ($0.key, $0.value) })
            }
            return entries
        }
        persist(snapshot)
    }

    public func boost(for path: String, now: Double = Date().timeIntervalSince1970) -> Int32 {
        let key = path.precomposedStringWithCanonicalMapping
        guard let entry = lock.withLock({ entries[key] }) else { return 0 }
        return Int32(min(450, Int(score(entry, now: now).rounded())))
    }

    public func allBoosts(now: Double = Date().timeIntervalSince1970) -> [String: Int32] {
        let copy = lock.withLock { entries }
        var result: [String: Int32] = [:]
        result.reserveCapacity(copy.count)
        for (path, entry) in copy {
            let value = Int32(min(450, Int(score(entry, now: now).rounded())))
            if value > 0 { result[path] = value }
        }
        return result
    }

    private func score(_ entry: Entry, now: Double) -> Double {
        let ageHours = max(0, (now - entry.lastOpened) / 3600)
        // Smooth half-life decay (~7 days) scaled by logarithmic frequency.
        let recency = 1.0 / (1.0 + ageHours / 168.0)
        let freq = log2(Double(entry.count) + 1.0)
        return (80.0 + 110.0 * freq) * recency
    }

    private func persist(_ snapshot: [String: Entry]) {
        guard let fileURL else { return }
        saveQueue.async {
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: fileURL, options: .atomic)
            } catch { }
        }
    }
}
