import MacEverythingCore
import Foundation
import CMacEverything

/// A submitted query snapshot. The single-store path keeps its original arrays.
final class SearchPresentation {
    let single: SearchResult?
    let multiple: MultiSearchResult?
    private let startupSource: SearchSource?
    private var supplementedRows: [(source: SearchSource, id: UInt32)]?
    private var supplementedScores: [String: [UInt32: Int32]] = [:]
    // Nonnegative offsets refer to the original search arrays. Negative offsets address
    // semantic hits, including promoted apps removed from their original positions.
    private struct RankedApp {
        let source: SearchSource
        let id: UInt32
        var score: Int32
        var ordinal: Int
    }
    private var rankedApps: [RankedApp] = []
    private var appOrder: [Int]?
    private var hasExternalSupplements = false
    private var frecencyPrefix: [(source: SearchSource, id: UInt32, score: Int32)]?
    private var details: [String: [UInt32: SupplementaryHit]] = [:]
    private var additionalItems: [AdditionalSearchItem] = []
    private var mixedRows: [Int]?
    private var additionalElapsedMs: Double = 0
    private var prunedTotal: Int?
    private var prunedSortedCount: Int?
    private let submittedQuery: Query
    let createdAt: Date
    private let searchOptions: SearchOptions?
    private let additionalOnly: Bool

    init(_ result: SearchResult) {
        single = result; multiple = nil; startupSource = SearchSource(id: "startup", displayName: "", isOnline: true, store: result.store)
        submittedQuery = result.query; createdAt = result.createdAt
        searchOptions = result.options; additionalOnly = false
    }
    init(_ result: MultiSearchResult) {
        single = nil; multiple = result; startupSource = nil; submittedQuery = result.query; createdAt = result.createdAt
        searchOptions = result.results.first?.options; additionalOnly = false
    }
    init(query: Query, options: SearchOptions? = nil, additionalOnly: Bool = true) {
        single = nil; multiple = nil; startupSource = nil; submittedQuery = query; createdAt = Date()
        searchOptions = options; self.additionalOnly = additionalOnly
    }

    func matchesSearch(query: Query, options: SearchOptions, additionalOnly: Bool) -> Bool {
        guard submittedQuery.raw == query.raw, self.additionalOnly == additionalOnly, let previous = searchOptions else { return false }
        return previous == options && submittedQuery.clauses == query.clauses
    }

    var query: Query { submittedQuery }
    private var baseCount: Int { single?.items.count ?? multiple?.items.count ?? 0 }
    private var fileCount: Int { supplementedRows?.count ?? appOrder?.count ?? baseCount }
    private var fileTotal: Int { prunedTotal ?? supplementedRows?.count ?? appOrder?.count ?? single?.total ?? multiple?.total ?? 0 }
    private var sortedFiles: Int {
        if let prunedSortedCount { return prunedSortedCount }
        let sorted = single?.sortedCount ?? multiple?.sortedCount ?? 0
        return sorted < baseCount ? sorted : fileCount
    }
    var total: Int { fileTotal + additionalItems.count }
    var sortedCount: Int { sortedFiles + additionalItems.count }
    var elapsedMs: Double { max(single?.elapsedMs ?? multiple?.elapsedMs ?? 0, additionalElapsedMs) }
    var count: Int { mixedRows?.count ?? fileCount }
    var store: IndexStore? { single?.store ?? multiple?.sources.first?.store }
    var sources: [SearchSource] {
        startupSource.map { [$0] } ?? multiple?.sources ?? []
    }
    private var storeVersions: [UInt64] { single.map { [$0.storeVersion] } ?? multiple?.results.map(\.storeVersion) ?? [] }

    private func fileRow(_ index: Int) -> (source: SearchSource, id: UInt32)? {
        guard index >= 0, index < fileCount else { return nil }
        if let supplementedRows { return supplementedRows[index] }
        if let frecencyPrefix, index < frecencyPrefix.count {
            let entry = frecencyPrefix[index]
            return (entry.source, entry.id)
        }
        let offset = appOrder?[index] ?? index
        if offset < 0 {
            let app = rankedApps[~offset]
            return (app.source, app.id)
        }
        if let single, let startupSource { return (startupSource, single.items[offset]) }
        guard let multiple else { return nil }
        let hit = multiple.items[offset]
        return (multiple.sources[hit.sourceIndex], hit.entryID)
    }

    private func rankedScore(_ index: Int) -> Int32 {
        if let frecencyPrefix, index < frecencyPrefix.count { return frecencyPrefix[index].score }
        let offset = appOrder?[index] ?? index
        if offset < 0 { return rankedApps[~offset].score }
        if let single { return offset < single.scores.count ? single.scores[offset] : 0 }
        if let multiple, offset < multiple.scores.count { return multiple.scores[offset] }
        return 0
    }

    func row(_ index: Int) -> (source: SearchSource, id: UInt32)? {
        guard index >= 0, index < count else { return nil }
        return fileRow(mixedRows?[index] ?? index)
    }
    func additional(at index: Int) -> AdditionalSearchItem? {
        guard let mixedRows, mixedRows.indices.contains(index), mixedRows[index] < 0 else { return nil }
        return additionalItems[-mixedRows[index] - 1]
    }
    func index(additionalID: String) -> Int? {
        guard let i = additionalItems.firstIndex(where: { $0.id == additionalID }) else { return nil }
        return mixedRows?.firstIndex(of: -i - 1)
    }

    private func copyFiles() -> SearchPresentation {
        let result = single.map(SearchPresentation.init) ?? multiple.map(SearchPresentation.init) ?? SearchPresentation(query: query, options: searchOptions, additionalOnly: additionalOnly)
        result.supplementedRows = supplementedRows; result.supplementedScores = supplementedScores
        result.appOrder = appOrder; result.rankedApps = rankedApps
        result.hasExternalSupplements = hasExternalSupplements
        result.frecencyPrefix = frecencyPrefix; result.details = details
        result.prunedTotal = prunedTotal; result.prunedSortedCount = prunedSortedCount
        return result
    }

    /// Boosts top relevance-sorted hits by historical launch/open frecency without touching the hot C scan loop or copying the tail.
    func applyingFrecency(_ boosts: [String: Int32], options: SearchOptions) -> SearchPresentation {
        guard !query.isEmpty, options.sort == .relevance, !boosts.isEmpty, fileCount > 1 else { return self }
        let window = min(300, fileCount)
        let captured = sources
        func computeLocked(_ position: Int) -> SearchPresentation {
            if position < captured.count { return captured[position].store.read { computeLocked(position + 1) } }
            var idBoosts: [String: [UInt32: Int32]] = [:]
            var useIDLookup = [String: Bool]()
            for source in captured {
                if source.store.hashReady && boosts.count <= window {
                    var resolved: [UInt32: Int32] = [:]
                    for (path, bonus) in boosts where bonus > 0 {
                        if let id = source.store.resolve(path: path) { resolved[id] = bonus }
                    }
                    idBoosts[source.id] = resolved
                    useIDLookup[source.id] = true
                }
            }
            var ranked: [(ordinal: Int, source: SearchSource, id: UInt32, score: Int32)] = []
            ranked.reserveCapacity(window)
            var anyBoosted = false
            for i in 0..<window {
                guard let row = fileRow(i) else { continue }
                let bonus: Int32
                if useIDLookup[row.source.id] == true {
                    bonus = idBoosts[row.source.id]?[row.id] ?? 0
                } else {
                    let path = Int(row.id) < row.source.store.count ? row.source.store.path(row.id) : ""
                    bonus = boosts[path] ?? 0
                }
                if bonus > 0 { anyBoosted = true }
                let base = supplementedScores[row.source.id]?[row.id] ?? rankedScore(i)
                ranked.append((i, row.source, row.id, base &+ bonus))
            }
            guard anyBoosted else { return self }
            ranked.sort { $0.score == $1.score ? $0.ordinal < $1.ordinal : $0.score > $1.score }
            let copy = copyFiles()
            if var merged = copy.supplementedRows {
                for (pos, entry) in ranked.enumerated() where pos < merged.count {
                    merged[pos] = (entry.source, entry.id)
                    copy.supplementedScores[entry.source.id, default: [:]][entry.id] = entry.score
                }
                copy.supplementedRows = merged
                copy.frecencyPrefix = nil
            } else {
                copy.frecencyPrefix = ranked.map { ($0.source, $0.id, $0.score) }
            }
            return copy
        }
        return computeLocked(0)
    }

    func removingFiles(matching removed: [(sourceID: String, store: IndexStore, id: UInt32)]) -> SearchPresentation? {
        guard !removed.isEmpty else { return nil }
        var bySource: [String: (store: IndexStore, ids: Set<UInt32>)] = [:]
        for entry in removed {
            var bucket = bySource[entry.sourceID] ?? (entry.store, [])
            if bucket.store === entry.store { bucket.ids.insert(entry.id) }
            bySource[entry.sourceID] = bucket
        }
        let allFileRows = (0..<fileCount).compactMap { fileRow($0) }
        let kept = allFileRows.filter { row in
            guard let bucket = bySource[row.source.id], bucket.store === row.source.store else { return true }
            return !bucket.ids.contains(row.id)
        }
        let removedCount = allFileRows.count - kept.count
        guard removedCount > 0 else { return nil }
        let copy = copyFiles()
        copy.supplementedRows = kept
        copy.appOrder = nil
        copy.rankedApps = []
        copy.frecencyPrefix = nil
        for (sourceID, bucket) in bySource {
            for id in bucket.ids { copy.details[sourceID]?.removeValue(forKey: id) }
        }
        copy.prunedTotal = max(kept.count, fileTotal - removedCount)
        let removedFromPrefix = allFileRows.prefix(sortedFiles).filter { row in
            guard let bucket = bySource[row.source.id], bucket.store === row.source.store else { return false }
            return bucket.ids.contains(row.id)
        }.count
        copy.prunedSortedCount = sortedFiles - removedFromPrefix
        if !additionalItems.isEmpty {
            return copy.including(additionalItems, options: searchOptions ?? SearchOptions(), elapsedMs: additionalElapsedMs)
        }
        return copy
    }

    func including(_ items: [AdditionalSearchItem], options: SearchOptions, elapsedMs: Double = 0) -> SearchPresentation {
        let result = copyFiles(); result.additionalElapsedMs = elapsedMs
        guard !items.isEmpty else { return result }
        let sort = (query.isEmpty && options.sort == .relevance) ? SortKey.modified : options.sort
        let ascending = (query.isEmpty && options.sort == .relevance) ? false : options.ascending
        var supplementedScoreMap: [String: [UInt32: Int32]] = [:]
        if sort == .relevance && supplementedRows != nil {
            if let single {
                supplementedScoreMap["startup"] = Dictionary(uniqueKeysWithValues: zip(single.items, single.scores))
            } else if let multiple {
                for (i, source) in multiple.sources.enumerated() {
                    supplementedScoreMap[source.id] = Dictionary(uniqueKeysWithValues: zip(multiple.results[i].items, multiple.results[i].scores))
                }
            }
        }
        func fileScore(_ i: Int) -> Int32 {
            if let supplementedRows {
                let row = supplementedRows[i]
                return supplementedScores[row.source.id]?[row.id] ?? supplementedScoreMap[row.source.id]?[row.id] ?? 0
            }
            return rankedScore(i)
        }
        func extraBefore(_ a: AdditionalSearchItem, _ b: AdditionalSearchItem) -> Bool {
            switch sort {
            case .name:
                let x = Array(a.title.utf8), y = Array(b.title.utf8)
                let cmp = x.withUnsafeBufferPointer { a in y.withUnsafeBufferPointer { b in sift_name_compare(a.baseAddress, a.count, b.baseAddress, b.count) } }
                if cmp != 0 { return ascending ? cmp < 0 : cmp > 0 }
            case .modified, .relevance:
                if sort == .relevance && a.relevance != b.relevance { return a.relevance > b.relevance }
                if a.modified != b.modified { return ascending ? a.modified < b.modified : a.modified > b.modified }
            case .size: break
            }
            return a.id < b.id
        }
        result.additionalItems = items.sorted(by: extraBefore)
        let captured = sources
        func mergeLocked(_ position: Int) {
            if position < captured.count { captured[position].store.read { mergeLocked(position + 1) }; return }
            var rows: [Int] = []; rows.reserveCapacity(fileCount + items.count)
            var file = 0
            for (i, item) in result.additionalItems.enumerated() {
                let titleBytes = sort == .name ? Array(item.title.utf8) : []
                while file < fileCount {
                    guard let row = fileRow(file) else { break }
                    let s = row.source.store
                    let before: Bool
                    if Int(row.id) >= s.count || !s.isLive(row.id) { before = false }
                    else {
                        switch sort {
                        case .name:
                            let b = s.nameBytes(row.id)
                            let cmp = titleBytes.withUnsafeBufferPointer { sift_name_compare($0.baseAddress, $0.count, b.baseAddress, b.count) }
                            before = ascending ? cmp < 0 : cmp > 0
                        case .modified:
                            let time = s.modified(row.id)
                            before = ascending ? item.modified < time : item.modified > time
                        case .size: before = ascending && s.size(row.id) > 0
                        case .relevance: before = item.relevance > fileScore(file)
                        }
                    }
                    if before { break }
                    rows.append(file); file += 1
                }
                rows.append(-i - 1)
            }
            rows.append(contentsOf: file..<fileCount)
            result.mixedRows = rows
        }
        mergeLocked(0)
        return result
    }

    var hasAdditional: Bool { !additionalItems.isEmpty }
    func removingUnavailableAdditionalItems(using provider: AdditionalSearchProvider, options: SearchOptions) -> SearchPresentation? {
        guard hasAdditional else { return nil }
        let available = provider.availableItems(from: additionalItems)
        guard available.count < additionalItems.count else { return nil }
        return including(available, options: options)
    }
    func detail(at index: Int) -> SupplementaryHit? {
        guard let row = row(index) else { return nil }; return details[row.source.id]?[row.id]
    }

    /// Merge only the apps that changed rank. Keep the original ID and score arrays intact.
    func mergingAppHits(_ hits: [SupplementaryHit], options: SearchOptions) -> SearchPresentation {
        guard !hits.isEmpty, options.filter.includes(2) else { return self }
        if options.sort != .relevance {
            let result = supplement(hits, options: options)
            result.hasExternalSupplements = hasExternalSupplements
            return result
        }
        let captured = sources, versions = storeVersions
        func mergeLocked(_ position: Int) -> SearchPresentation {
            if position < captured.count { return captured[position].store.read { mergeLocked(position + 1) } }
            let result = copyFiles()
            let count = baseCount
            var apps: [RankedApp] = []
            var bySource = Array(repeating: [UInt32: Int](), count: captured.count)
            for hit in hits {
                guard let sourceIndex = captured.firstIndex(where: { $0.id == hit.sourceID }) else { continue }
                let source = captured[sourceIndex], store = source.store, id = hit.entryID
                guard (hit.sourceVersion ?? versions[sourceIndex]) == versions[sourceIndex],
                      Int(id) < store.count, store.isLive(id), store.kind[Int(id)] == 2 else { continue }
                let score = hit.relevance ?? 0
                if let existing = bySource[sourceIndex][id] {
                    guard apps[existing].score < score else { continue }
                    apps[existing].score = score
                } else {
                    bySource[sourceIndex][id] = apps.count
                    apps.append(RankedApp(source: source, id: id, score: score, ordinal: count + apps.count))
                }
                result.details[source.id, default: [:]][id] = hit
            }
            guard !apps.isEmpty else { return self }
            let scores = single?.scores ?? multiple?.scores ?? []
            var removed: [Int] = []
            func promote(_ app: Int, at index: Int) {
                removed.append(index)
                apps[app].ordinal = index
                if index < scores.count { apps[app].score = max(apps[app].score, scores[index]) }
            }
            // Only app IDs need a lookup, including in the unscored tail of large searches.
            if let single {
                let ids = bySource[0], kinds = single.store.kind
                if apps.count == 1 {
                    if let i = single.items.firstIndex(of: apps[0].id) { promote(0, at: i) }
                } else {
                    for (i, id) in single.items.enumerated() where kinds[Int(id)] == 2 {
                        if let app = ids[id] { promote(app, at: i) }
                    }
                }
            } else if let multiple {
                let kinds = captured.map { $0.store.kind }
                for (i, hit) in multiple.items.enumerated() where kinds[hit.sourceIndex][Int(hit.entryID)] == 2 {
                    if let app = bySource[hit.sourceIndex][hit.entryID] { promote(app, at: i) }
                }
            }
            apps.sort {
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.ordinal >= count && $1.ordinal >= count {
                    let a = $0.source.store.mtime[Int($0.id)], b = $1.source.store.mtime[Int($1.id)]
                    if a != b { return a > b }
                }
                return $0.ordinal < $1.ordinal
            }
            var order: [Int] = []
            order.reserveCapacity(count + apps.count - removed.count)
            var skipped = 0, next = 0
            for i in 0..<count {
                if skipped < removed.count && removed[skipped] == i { skipped += 1; continue }
                while next < apps.count {
                    let app = apps[next]
                    if i < scores.count && (scores[i] > app.score || (scores[i] == app.score && i < app.ordinal)) { break }
                    order.append(~next)
                    next += 1
                }
                order.append(i)
            }
            while next < apps.count { order.append(~next); next += 1 }
            result.rankedApps = apps
            result.appOrder = order
            for app in apps { result.supplementedScores[app.source.id, default: [:]][app.id] = app.score }
            return result
        }
        return mergeLocked(0)
    }

    func supplement(_ hits: [SupplementaryHit], options: SearchOptions) -> SearchPresentation {
        let captured = sources
        let sourceVersions = Dictionary(uniqueKeysWithValues: zip(captured.map(\.id), storeVersions))
        func mergeLocked(_ position: Int) -> SearchPresentation {
            if position < captured.count { return captured[position].store.read { mergeLocked(position + 1) } }
            let result = copyFiles()
            var rows = (0..<count).compactMap { row($0) }
            var seen = Dictionary(grouping: rows, by: { $0.source.id }).mapValues { Set($0.map(\.id)) }
            var extra: [(source: SearchSource, id: UInt32)] = []
            for hit in hits {
                if let version = hit.sourceVersion, sourceVersions[hit.sourceID] != version { continue }
                guard let source = captured.first(where: { $0.id == hit.sourceID }), Int(hit.entryID) < source.store.count && source.store.isLive(hit.entryID) else { continue }
                guard options.filter.includes(source.store.kind[Int(hit.entryID)]) else { continue }
                result.details[source.id, default: [:]][hit.entryID] = hit
                if seen[source.id, default: []].insert(hit.entryID).inserted { extra.append((source, hit.entryID)) }
            }
            func better(_ a: (source: SearchSource, id: UInt32), _ b: (source: SearchSource, id: UInt32)) -> Bool {
                switch options.sort {
                case .name:
                    let x = a.source.store.nameBytes(a.id), y = b.source.store.nameBytes(b.id)
                    let cmp = sift_name_compare(x.baseAddress, x.count, y.baseAddress, y.count)
                    if cmp != 0 { return options.ascending ? cmp < 0 : cmp > 0 }
                case .size:
                    let x = a.source.store.size(a.id), y = b.source.store.size(b.id)
                    if x != y { return options.ascending ? x < y : x > y }
                case .modified, .relevance:
                    let x = a.source.store.mtime[Int(a.id)], y = b.source.store.mtime[Int(b.id)]
                    if x != y { return options.sort != .relevance && options.ascending ? x < y : x > y }
                }
                return a.source.id == b.source.id ? a.id < b.id : a.source.id < b.source.id
            }
            extra.sort(by: better); rows.append(contentsOf: extra)
            if options.sort != .relevance { rows.sort(by: better) }
            result.supplementedRows = rows
            result.appOrder = nil
            result.rankedApps = []
            result.frecencyPrefix = nil
            result.hasExternalSupplements = true
            return result
        }
        return mergeLocked(0)
    }

    var hasSupplements: Bool { hasExternalSupplements }
    func withoutSupplements() -> SearchPresentation {
        let base = single.map(SearchPresentation.init) ?? multiple.map(SearchPresentation.init) ?? SearchPresentation(query: query, options: searchOptions, additionalOnly: additionalOnly)
        return base.including(additionalItems, options: searchOptions ?? SearchOptions())
    }

    func index(sourceID: String, store: IndexStore, id: UInt32, path: String) -> Int? {
        guard let source = sources.first(where: { $0.id == sourceID }) else { return nil }
        let resolved: UInt32? = source.store === store ? id : source.store.read { source.store.hashReady ? source.store.resolve(path: path) : nil }
        guard let resolved else { return nil }
        let position: Int?
        if let supplementedRows { position = supplementedRows.firstIndex { $0.source.id == sourceID && $0.id == resolved } }
        else if let frecencyPrefix, let hit = frecencyPrefix.firstIndex(where: { $0.source.id == sourceID && $0.id == resolved }) { position = hit }
        else if let appOrder {
            if let app = rankedApps.firstIndex(where: { $0.source.id == sourceID && $0.id == resolved }) {
                position = appOrder.firstIndex(of: ~app)
            } else if let single {
                position = single.items.firstIndex(of: resolved).flatMap { appOrder.firstIndex(of: $0) }
            } else {
                position = multiple?.items.firstIndex { multiple!.sources[$0.sourceIndex].id == sourceID && $0.entryID == resolved }
                    .flatMap { appOrder.firstIndex(of: $0) }
            }
        }
        else if let single { position = single.items.firstIndex(of: resolved) }
        else { position = multiple?.items.firstIndex { multiple!.sources[$0.sourceIndex].id == sourceID && $0.entryID == resolved } }
        return position.flatMap { mixedRows?.firstIndex(of: $0) ?? $0 }
    }

    func resolveRows(_ identities: [ResultRowIdentity]) -> [String: Int] {
        guard !identities.isEmpty else { return [:] }
        if identities.count == 1 {
            let first = identities[0]
            if let row = first.resolve(in: self) { return [first.cacheKey: row] }
            return [:]
        }
        var additionalTargets: [String: String] = [:]
        var fileTargets: [String: [UInt32: String]] = [:]
        let capturedSources = sources
        for identity in identities {
            switch identity {
            case .additional(let id):
                additionalTargets[id] = identity.cacheKey
            case .file(let sourceID, let store, let id, let path):
                guard let source = capturedSources.first(where: { $0.id == sourceID }) else { continue }
                let resolved: UInt32? = source.store === store ? id : source.store.read { source.store.hashReady ? source.store.resolve(path: path) : nil }
                if let resolved { fileTargets[sourceID, default: [:]][resolved] = identity.cacheKey }
            }
        }
        var found: [String: Int] = [:]
        let totalNeeded = additionalTargets.count + fileTargets.values.reduce(0) { $0 + $1.count }
        guard totalNeeded > 0 else { return [:] }
        for i in 0..<count {
            if let extra = additional(at: i) {
                if let key = additionalTargets[extra.id] { found[key] = i }
            } else if let r = row(i), let key = fileTargets[r.source.id]?[r.id] {
                found[key] = i
            }
            if found.count == totalNeeded { break }
        }
        return found
    }

    func sameRows(as other: SearchPresentation) -> Bool {
        if mixedRows == nil, other.mixedRows == nil, appOrder == nil, other.appOrder == nil, supplementedRows == nil, other.supplementedRows == nil, frecencyPrefix == nil, other.frecencyPrefix == nil, let single, let rhs = other.single { return single.store === rhs.store && single.items == rhs.items }
        guard count == other.count else { return false }
        if let aMixed = mixedRows, let bMixed = other.mixedRows,
           aMixed == bMixed,
           additionalItems.count == other.additionalItems.count,
           zip(additionalItems, other.additionalItems).allSatisfy({ $0.id == $1.id }),
           appOrder == nil, other.appOrder == nil, supplementedRows == nil, other.supplementedRows == nil,
           frecencyPrefix == nil, other.frecencyPrefix == nil,
           let single, let rhs = other.single {
            return single.store === rhs.store && single.items == rhs.items
        }
        for i in 0..<count {
            if let a = additional(at: i) { if a.id != other.additional(at: i)?.id { return false }; continue }
            guard let a = row(i), let b = other.row(i), a.source.id == b.source.id, a.source.store === b.source.store, a.id == b.id else { return false }
        }
        return true
    }
    func sameMetadata(as other: SearchPresentation) -> Bool {
        guard !hasAdditional && !other.hasAdditional else { return false }
        guard sameDetails(as: other) else { return false }
        let a = sources, b = other.sources
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy { $0.id == $1.id && $0.store === $1.store && $0.isOnline == $1.isOnline && $0.displayName == $1.displayName } && storeVersions == other.storeVersions
    }
    private func sameDetails(as other: SearchPresentation) -> Bool {
        if details.isEmpty && other.details.isEmpty { return true }
        guard details.count == other.details.count else { return false }
        for (sourceID, map) in details {
            guard let otherMap = other.details[sourceID], map.count == otherMap.count else { return false }
            for (id, hit) in map {
                guard let otherHit = otherMap[id],
                      hit.thumbnail == otherHit.thumbnail,
                      hit.detail == otherHit.detail,
                      hit.highlights == otherHit.highlights else { return false }
            }
        }
        return true
    }
    func matchesVersions(_ expected: [String: UInt64]) -> Bool {
        if single == nil && multiple == nil { return true }
        let captured = sources, versions = storeVersions
        return captured.indices.allSatisfy { expected[captured[$0].id] == versions[$0] }
    }
    func isCurrent(_ current: [SearchSource]) -> Bool {
        if single == nil && multiple == nil { return true }
        let captured = sources, versions = storeVersions
        guard captured.count == current.count else { return false }
        return captured.indices.allSatisfy { i in
            captured[i].id == current[i].id && captured[i].store === current[i].store && captured[i].isOnline == current[i].isOnline && captured[i].displayName == current[i].displayName && current[i].store.read { current[i].store.version == versions[i] }
        }
    }
}
