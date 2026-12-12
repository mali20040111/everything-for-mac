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
        return previous == options
    }

    var query: Query { submittedQuery }
    private var fileCount: Int { supplementedRows?.count ?? single?.items.count ?? multiple?.items.count ?? 0 }
    var total: Int { (prunedTotal ?? supplementedRows?.count ?? single?.total ?? multiple?.total ?? 0) + additionalItems.count }
    var sortedCount: Int { (prunedSortedCount ?? supplementedRows?.count ?? single?.sortedCount ?? multiple?.sortedCount ?? 0) + additionalItems.count }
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
        if let single, let startupSource { return (startupSource, single.items[index]) }
        guard let multiple else { return nil }
        let hit = multiple.items[index]
        return (multiple.sources[hit.sourceIndex], hit.entryID)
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
                let base: Int32
                if supplementedRows != nil, let recorded = supplementedScores[row.source.id]?[row.id] {
                    base = recorded
                } else {
                    base = single.map { i < $0.scores.count ? $0.scores[i] : 0 }
                        ?? multiple.map { i < $0.scores.count ? $0.scores[i] : 0 } ?? 0
                }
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
        copy.frecencyPrefix = nil
        for (sourceID, bucket) in bySource {
            for id in bucket.ids { copy.details[sourceID]?.removeValue(forKey: id) }
        }
        let currentFileTotal = prunedTotal ?? supplementedRows?.count ?? single?.total ?? multiple?.total ?? 0
        let currentFileSorted = prunedSortedCount ?? supplementedRows?.count ?? single?.sortedCount ?? multiple?.sortedCount ?? 0
        copy.prunedTotal = max(kept.count, currentFileTotal - removedCount)
        copy.prunedSortedCount = max(kept.count, currentFileSorted - removedCount)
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
            if let frecencyPrefix, i < frecencyPrefix.count { return frecencyPrefix[i].score }
            if let single { return i < single.scores.count ? single.scores[i] : 0 }
            if let multiple { return i < multiple.scores.count ? multiple.scores[i] : 0 }
            return 0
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

    /// Merges built-in scored app semantic hits directly into relevance/sort order.
    func mergingAppHits(_ hits: [SupplementaryHit], options: SearchOptions) -> SearchPresentation {
        guard !hits.isEmpty else { return self }
        let captured = sources
        let sourceVersions = Dictionary(uniqueKeysWithValues: zip(captured.map(\.id), storeVersions))
        func mergeLocked(_ position: Int) -> SearchPresentation {
            if position < captured.count { return captured[position].store.read { mergeLocked(position + 1) } }
            let result = copyFiles()
            var baseRows: [(source: SearchSource, id: UInt32)] = []
            baseRows.reserveCapacity(fileCount)
            var scoreMap = result.supplementedScores
            for i in 0..<fileCount {
                guard let r = fileRow(i) else { continue }
                baseRows.append(r)
                if options.sort == .relevance, scoreMap[r.source.id]?[r.id] == nil {
                    let s: Int32
                    if let frecencyPrefix, i < frecencyPrefix.count { s = frecencyPrefix[i].score }
                    else if let single { s = i < single.scores.count ? single.scores[i] : 0 }
                    else if let multiple { s = i < multiple.scores.count ? multiple.scores[i] : 0 }
                    else { s = 0 }
                    scoreMap[r.source.id, default: [:]][r.id] = s
                }
            }
            var seen = Dictionary(grouping: baseRows, by: { $0.source.id }).mapValues { Set($0.map(\.id)) }
            var extra: [(source: SearchSource, id: UInt32, score: Int32)] = []
            var anyAccepted = false
            for hit in hits {
                if let version = hit.sourceVersion, sourceVersions[hit.sourceID] != version { continue }
                guard let source = captured.first(where: { $0.id == hit.sourceID }),
                      Int(hit.entryID) < source.store.count && source.store.isLive(hit.entryID) else { continue }
                guard options.filter.includes(source.store.kind[Int(hit.entryID)]) else { continue }
                anyAccepted = true
                result.details[source.id, default: [:]][hit.entryID] = hit
                let hitScore = hit.relevance ?? 0
                if seen[source.id, default: []].insert(hit.entryID).inserted {
                    extra.append((source, hit.entryID, hitScore))
                    if options.sort == .relevance {
                        scoreMap[source.id, default: [:]][hit.entryID] = hitScore
                    }
                } else if options.sort == .relevance {
                    let existing = scoreMap[source.id]?[hit.entryID] ?? 0
                    if hitScore > existing {
                        scoreMap[source.id, default: [:]][hit.entryID] = hitScore
                    }
                }
            }
            guard anyAccepted else { return self }

            if options.sort == .relevance {
                let window = baseRows.count <= 2000 ? baseRows.count : 300
                struct RankedRow {
                    let ordinal: Int
                    let source: SearchSource
                    let id: UInt32
                    let score: Int32
                    let mtime: UInt32
                }
                var top: [RankedRow] = []
                top.reserveCapacity(window + extra.count)
                for i in 0..<window {
                    let r = baseRows[i]
                    let s = scoreMap[r.source.id]?[r.id] ?? 0
                    top.append(RankedRow(ordinal: i, source: r.source, id: r.id, score: s, mtime: r.source.store.mtime[Int(r.id)]))
                }
                for (offset, item) in extra.enumerated() {
                    top.append(RankedRow(ordinal: window + offset, source: item.source, id: item.id, score: item.score, mtime: item.source.store.mtime[Int(item.id)]))
                }
                top.sort { a, b in
                    if a.score != b.score { return a.score > b.score }
                    if a.ordinal < window && b.ordinal < window { return a.ordinal < b.ordinal }
                    if a.mtime != b.mtime { return a.mtime > b.mtime }
                    return a.ordinal < b.ordinal
                }
                var merged: [(source: SearchSource, id: UInt32)] = []
                merged.reserveCapacity(baseRows.count + extra.count)
                for entry in top { merged.append((entry.source, entry.id)) }
                if window < baseRows.count { merged.append(contentsOf: baseRows[window...]) }
                result.supplementedRows = merged
                result.supplementedScores = scoreMap
                result.frecencyPrefix = nil
            } else {
                var merged = baseRows + extra.map { ($0.source, $0.id) }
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
                        if x != y { return options.ascending ? x < y : x > y }
                    }
                    return a.source.id == b.source.id ? a.id < b.id : a.source.id < b.source.id
                }
                merged.sort(by: better)
                result.supplementedRows = merged
                result.frecencyPrefix = nil
            }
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
            result.supplementedRows = rows; result.hasExternalSupplements = true; return result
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
        if mixedRows == nil, other.mixedRows == nil, supplementedRows == nil, other.supplementedRows == nil, frecencyPrefix == nil, other.frecencyPrefix == nil, let single, let rhs = other.single { return single.store === rhs.store && single.items == rhs.items }
        guard count == other.count else { return false }
        if let aMixed = mixedRows, let bMixed = other.mixedRows,
           aMixed == bMixed,
           additionalItems.count == other.additionalItems.count,
           zip(additionalItems, other.additionalItems).allSatisfy({ $0.id == $1.id }),
           supplementedRows == nil, other.supplementedRows == nil,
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
