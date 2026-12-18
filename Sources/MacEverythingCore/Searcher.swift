import Foundation
import os
import CMacEverything

public enum SortKey { case relevance, name, modified, size }
public enum SearchFilter: Equatable {
    case all, files, kind(UInt8)

    // Keep aggregate filters independent of the persisted entry kinds.
    static let allKinds: UInt16 = 0x1ff
    var kindMask: UInt16 {
        switch self {
        case .all: return Self.allKinds
        case .files: return Self.allKinds & ~((1 << 1) | (1 << 2))
        case .kind(let value): return 1 << value
        }
    }

    public func includes(_ kind: UInt8) -> Bool { kindMask & (1 << kind) != 0 }
}

public struct SearchOptions: Equatable {
    public var sort: SortKey = .relevance
    public var ascending: Bool = false
    public var filter: SearchFilter = .all
    public var kind: UInt8? {
        get { if case .kind(let value) = filter { return value }; return nil }
        set { filter = newValue.map(SearchFilter.kind) ?? .all }
    }
    public var pinyin: Bool = true
    public init(sort: SortKey = .relevance, ascending: Bool = false, kind: UInt8? = nil, pinyin: Bool = true) {
        self.sort = sort; self.ascending = ascending; self.kind = kind; self.pinyin = pinyin
    }
}
public final class SearchResult {
    public let store: IndexStore, query: Query, items: [UInt32], total: Int, sortedCount: Int, elapsedMs: Double
    public let scores: [Int32]
    public let storeVersion: UInt64, options: SearchOptions
    public let isNarrowed: Bool
    public let createdAt: Date
    init(store: IndexStore, query: Query, options: SearchOptions, items: [UInt32], total: Int, sortedCount: Int, elapsedMs: Double, scores: [Int32], isNarrowed: Bool = false, createdAt: Date = Date()) {
        self.store = store; self.query = query; self.items = items; self.total = total
        self.sortedCount = sortedCount; self.elapsedMs = elapsedMs; self.scores = scores
        self.storeVersion = store.version; self.options = options; self.isNarrowed = isNarrowed
        self.createdAt = createdAt
    }
}

private let scoreBuckets = Int(MACEVERYTHING_SCORE_BUCKETS)
private let scoreMax = Int(MACEVERYTHING_SCORE_MAX)
@inline(__always) private func scoreBucket(_ score: Int32) -> Int {
    let b = scoreMax - Int(score)
    return b < 0 ? 0 : (b >= scoreBuckets ? scoreBuckets - 1 : b)
}

private struct AtomMatch {
    var matched: Bool
    var aborted: Bool = false
    var baseScore: Int = 0
    var needleLength: Int = 0
    static let miss = AtomMatch(matched: false)
    static let hit = AtomMatch(matched: true)
    static let abort = AtomMatch(matched: false, aborted: true)
}

private struct ChunkResult {
    var items: [UInt32] = []
    var scores: [Int32] = []
    var sortedCount = 0
    var total = 0
    var original: [SiftRanked] = []
    var hist: [UInt32] = []
    var minBucket = scoreBuckets
    var maxBucket = -1
}

private struct DriverNeedle {
    var bytes: [UInt8]
    var scanAlt: Bool
    var caseSensitive: Bool = false
}

private enum AtomTag: UInt8 {
    case name, path, glob, regex, ext, noExtension, kind, filesOnly, foldersOnly, fileName, folderName, kindName, size, modified, depth, nameLength, parent, wholeWord, wholeName
}
private struct HotAtom {
    var tag: AtomTag
    var negated: Bool
    var excludesAncestors = false
    var excludesRootAncestor = false
    var flag = false
    var ascii = false
    var bytes: UnsafePointer<UInt8>? = nil
    var length = 0
    var components: UnsafePointer<SiftSpan>? = nil
    var componentCount = 0
    var pathMask: UnsafePointer<UInt8>? = nil
    var extKeys: UnsafePointer<UInt64>? = nil
    var extCount = 0
    var extKindMask: UInt16 = 0
    var lower: UInt64 = 0
    var upper: UInt64 = 0
    var regexIndex = 0
}
private struct ClauseRange { var start: Int; var count: Int }

private final class SearchPlan {
    var atoms: [HotAtom] = []
    var clauses: [ClauseRange] = []
    var regexes: [NSRegularExpression] = []
    var drivers: [DriverNeedle]?
    var rootBytes: [UInt8] = []
    var foldedGlobRoot: [UInt8]?
    var allowedKinds = SearchFilter.allKinds
    var requiredPath: UnsafePointer<UInt8>?
    var filterSpec = SiftFilterSpec()
    var filterCoversAll = false
    var impossible = false
    var canBatchName: Bool {
        guard let first = atoms.first, first.tag == .name, !first.negated, first.length > 0,
              clauses.allSatisfy({ $0.count == 1 }) else { return false }
        return atoms.dropFirst().allSatisfy { $0.negated && $0.tag == .name && $0.ascii }
    }
    var hasFastFilter: Bool { allowedKinds != SearchFilter.allKinds || requiredPath != nil }
    private var ownedBytes: [UnsafeMutablePointer<UInt8>] = []
    private var ownedSpans: [(UnsafeMutablePointer<SiftSpan>, Int)] = []
    private var ownedKeys: [UnsafeMutablePointer<UInt64>] = []
    private var ownedMasks: [UnsafeMutablePointer<UInt8>] = []

    func bytes(_ source: [UInt8]) -> UnsafePointer<UInt8>? {
        if source.isEmpty { return nil }
        let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: source.count)
        source.withUnsafeBufferPointer { pointer.update(from: $0.baseAddress!, count: source.count) }
        ownedBytes.append(pointer)
        return UnsafePointer(pointer)
    }
    func spans(_ source: [[UInt8]]) -> UnsafePointer<SiftSpan>? {
        if source.isEmpty { return nil }
        let pointer = UnsafeMutablePointer<SiftSpan>.allocate(capacity: source.count)
        for i in source.indices { pointer.advanced(by: i).initialize(to: SiftSpan(bytes: bytes(source[i]), count: source[i].count)) }
        ownedSpans.append((pointer, source.count))
        return UnsafePointer(pointer)
    }
    func keys(_ source: [UInt64]) -> UnsafePointer<UInt64>? {
        if source.isEmpty { return nil }
        let pointer = UnsafeMutablePointer<UInt64>.allocate(capacity: source.count)
        source.withUnsafeBufferPointer { pointer.update(from: $0.baseAddress!, count: source.count) }
        ownedKeys.append(pointer)
        return UnsafePointer(pointer)
    }
    func descendantMask(store: IndexStore, components: UnsafePointer<SiftSpan>, count: Int) -> (mask: UnsafePointer<UInt8>, empty: Bool) {
        let mask = UnsafeMutablePointer<UInt8>.allocate(capacity: store.count)
        let blocks = max(1, (store.count + 65535) / 65536)
        let hits = UnsafeMutablePointer<UInt8>.allocate(capacity: blocks)
        hits.initialize(repeating: 0, count: blocks)
        defer { hits.deallocate() }
        DispatchQueue.concurrentPerform(iterations: blocks) { block in
            let e0 = UInt32(block * 65536), e1 = UInt32(min(store.count, (block + 1) * 65536))
            hits[block] = sift_mark_descendant_dirs(e0, e1, store.flags, store.parent, store.names, store.nameOff, components, count, mask) != 0 ? 1 : 0
        }
        let any = (0..<blocks).contains { hits[$0] != 0 }
        if any { sift_propagate_mask(mask, store.parent, store.count) }
        ownedMasks.append(mask)
        return (UnsafePointer(mask), !any)
    }
    deinit {
        for (pointer, count) in ownedSpans { pointer.deinitialize(count: count); pointer.deallocate() }
        for pointer in ownedKeys { pointer.deallocate() }
        for pointer in ownedBytes { pointer.deallocate() }
        for pointer in ownedMasks { pointer.deallocate() }
    }
}

private final class SearchScratch {
    var streams: [[UInt32]] = []
    var positions: [Int] = []
    var candidates: [UInt32] = []
    var altHits: [SiftRanked] = []
    var path: [UInt8] = []
    var ranked: [SiftRanked] = [], heap: [SiftRanked] = []
    let scanOut = UnsafeMutablePointer<UInt32>.allocate(capacity: 4096)
    let scoreOut = UnsafeMutablePointer<Int32>.allocate(capacity: 4096)
    let rankedOut = UnsafeMutablePointer<SiftRanked>.allocate(capacity: 4096)
    let hist = UnsafeMutablePointer<UInt32>.allocate(capacity: scoreBuckets)

    init() {
        path.reserveCapacity(4096)
    }
    func prepare(streamCount: Int) {
        if streams.count < streamCount { streams.append(contentsOf: repeatElement([], count: streamCount - streams.count)) }
        if positions.count < streamCount { positions.append(contentsOf: repeatElement(0, count: streamCount - positions.count)) }
    }
    func trimIfOversized() {
        let capLimit = 131_072
        if ranked.capacity > capLimit { ranked = [] }
        if candidates.capacity > capLimit { candidates = [] }
        if heap.capacity > 8192 { heap = [] }
        for i in streams.indices where streams[i].capacity > capLimit { streams[i] = [] }
        if altHits.capacity > 8192 { altHits = [] }
    }
    deinit {
        scanOut.deallocate(); scoreOut.deallocate(); rankedOut.deallocate(); hist.deallocate()
    }
}

private final class ScratchPool {
    static let shared = ScratchPool()
    private var lock = os_unfair_lock()
    private var items: [SearchScratch] = []
    private let limit = max(4, ProcessInfo.processInfo.activeProcessorCount * 2)

    func acquire() -> SearchScratch {
        os_unfair_lock_lock(&lock)
        let item = items.popLast()
        os_unfair_lock_unlock(&lock)
        return item ?? SearchScratch()
    }
    func release(_ item: SearchScratch) {
        item.trimIfOversized()
        os_unfair_lock_lock(&lock)
        if items.count < limit { items.append(item) }
        os_unfair_lock_unlock(&lock)
    }
}

public enum Searcher {
    /// Evaluate existing query atoms against captured entries under one read lock.
    /// The callback is synchronous; predicate indexes correspond to the input atoms,
    /// returning `nil` when evaluation aborts due to cancellation or regex timeout.
    public static func withEntryPredicates<T>(_ atoms: [Atom], options: SearchOptions = SearchOptions(), in store: IndexStore,
                                              isCancelled: @escaping () -> Bool = { false }, _ body: ((Int, UInt32) -> Bool?) -> T) -> T {
        store.read {
            let query = Query(clauses: atoms.map { Clause(alternatives: [$0]) }, raw: "")
            let plan = makePlan(query, store: store, pinyin: options.pinyin, preserveOrder: true, buildIndexAccelerators: false)
            let scratch = ScratchPool.shared.acquire()
            defer { ScratchPool.shared.release(scratch) }
            return plan.atoms.withUnsafeBufferPointer { pointer in
                body { ordinal, id in
                    guard !isCancelled() else { return nil }
                    guard ordinal >= 0, ordinal < pointer.count, Int(id) < store.count, store.isLive(id) else { return false }
                    let outcome = matchHot(pointer.baseAddress!.advanced(by: ordinal), id: id, plan: plan, options: options, store: store, scratch: scratch, scoreNeeded: false, isCancelled: isCancelled)
                    return outcome.aborted ? nil : outcome.matched
                }
            }
        }
    }

    public static func search(_ query: Query, options: SearchOptions = SearchOptions(), in store: IndexStore, previous: SearchResult? = nil, isCancelled: () -> Bool = { false }) -> SearchResult? {
        let started = CFAbsoluteTimeGetCurrent()
        return store.read {
            if isCancelled() { return nil }
            if query.isEmpty { return recent(query, options: options, store: store, started: started, isCancelled: isCancelled) }
            let narrowed = previous.map { canNarrow(query, options: options, store: store, previous: $0) } ?? false
            let candidateCount = narrowed ? previous!.items.count : store.count - 1
            let plan = makePlan(query, store: store, pinyin: options.pinyin)
            if plan.impossible || candidateCount == 0 {
                return SearchResult(store: store, query: query, options: options, items: [], total: 0, sortedCount: 0, elapsedMs: (CFAbsoluteTimeGetCurrent() - started) * 1000, scores: [], isNarrowed: narrowed)
            }
            let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
            let chunkSize = narrowed ? 65536 : max(65536, store.count / (cores * 4))
            let chunkCount = (candidateCount + chunkSize - 1) / chunkSize
            let workers = min(cores, chunkCount)
            let results = UnsafeMutablePointer<ChunkResult>.allocate(capacity: chunkCount)
            results.initialize(repeating: ChunkResult(), count: chunkCount)
            defer { results.deinitialize(count: chunkCount); results.deallocate() }
            let cancelled = UnsafeMutablePointer<UInt8>.allocate(capacity: workers)
            cancelled.initialize(repeating: 0, count: workers)
            defer { cancelled.deallocate() }
            let now = UInt32(clamping: Int64(Date().timeIntervalSince1970))
            let bucketMode = options.sort == .relevance && !narrowed
            let streamCount = narrowed ? 0 : (plan.drivers?.count ?? 0) * 2

            func run(_ candidates: UnsafeBufferPointer<UInt32>?) {
                DispatchQueue.concurrentPerform(iterations: workers) { worker in
                    let cancellationState = cancelled.advanced(by: worker)
                    func cancellationRequested() -> Bool {
                        if cancellationState.pointee != 0 { return true }
                        if isCancelled() { cancellationState.pointee = 1; return true }
                        return false
                    }
                    let scratch = ScratchPool.shared.acquire()
                    defer { ScratchPool.shared.release(scratch) }
                    scratch.prepare(streamCount: streamCount)
                    var block = worker
                    while block < chunkCount {
                        let e0 = 1 + block * chunkSize, e1 = min(e0 + chunkSize, store.count)
                        let slice = candidates.map { UnsafeBufferPointer(rebasing: $0[(block * chunkSize)..<min((block + 1) * chunkSize, $0.count)]) }
                        guard let result = processChunk(e0: e0, e1: e1, candidates: slice, sortAll: candidateCount <= 200_000, bucketMode: bucketMode, plan: plan, options: options, store: store, now: now, scratch: scratch, isCancelled: cancellationRequested) else {
                            cancelled[worker] = 1; break
                        }
                        results[block] = result
                        if cancellationRequested() { cancelled[worker] = 1; break }
                        block += workers
                    }
                }
            }
            if narrowed { previous!.items.withUnsafeBufferPointer { run($0) } } else { run(nil) }
            if (0..<workers).contains(where: { cancelled[$0] != 0 }) || isCancelled() { return nil }

            let total = (0..<chunkCount).reduce(0) { $0 + results[$1].total }
            if total == 0 {
                return SearchResult(store: store, query: query, options: options, items: [], total: 0, sortedCount: 0, elapsedMs: (CFAbsoluteTimeGetCurrent() - started) * 1000, scores: [], isNarrowed: narrowed)
            }
            let (items, scores, sortedCount): ([UInt32], [Int32], Int)
            if bucketMode {
                (items, scores, sortedCount) = mergeBucketed(results, count: chunkCount, total: total, workers: workers)
            } else {
                (items, scores, sortedCount) = mergeGeneral(results, count: chunkCount, total: total, narrowed: narrowed, options: options, store: store)
            }
            let completed = CFAbsoluteTimeGetCurrent()
            if isCancelled() { return nil }
            return SearchResult(store: store, query: query, options: options, items: items, total: total, sortedCount: sortedCount, elapsedMs: (completed - started) * 1000, scores: scores, isNarrowed: narrowed)
        }
    }

    private static func mergeBucketed(_ results: UnsafePointer<ChunkResult>, count: Int, total: Int, workers: Int) -> ([UInt32], [Int32], Int) {
        var minB = scoreBuckets, maxB = -1
        for block in 0..<count where results[block].total > 0 {
            if results[block].minBucket < minB { minB = results[block].minBucket }
            if results[block].maxBucket > maxB { maxB = results[block].maxBucket }
        }
        var globalHist = [Int](repeating: 0, count: scoreBuckets)
        for block in 0..<count where !results[block].hist.isEmpty {
            let b0 = results[block].minBucket, b1 = results[block].maxBucket
            results[block].hist.withUnsafeBufferPointer { h in
                for k in b0...b1 { globalHist[k] += Int(h[k - b0]) }
            }
        }
        if total > 200_000 {
            let limit = 5000
            var acc = 0, cutBucket = maxB, takeAtCut = 0
            var topOffsets = [Int](repeating: 0, count: scoreBuckets)
            for k in minB...maxB {
                let c = globalHist[k]
                if c == 0 { continue }
                topOffsets[k] = acc
                if acc + c >= limit { cutBucket = k; takeAtCut = limit - acc; break }
                acc += c
            }
            var scores = [Int32](repeating: 0, count: limit)
            let items = Array<UInt32>(unsafeUninitializedCapacity: total) { out, initialized in
                scores.withUnsafeMutableBufferPointer { scoreOut in
                    let itemsPtr = out.baseAddress!, scoresPtr = scoreOut.baseAddress!
                    if workers > 1 && count > 1 {
                        let topSpan = max(0, cutBucket - minB)
                        let blockTopOffsets = UnsafeMutablePointer<Int>.allocate(capacity: max(1, count * max(1, topSpan)))
                        let blockCutOffset = UnsafeMutablePointer<Int>.allocate(capacity: count)
                        let blockCutQuota = UnsafeMutablePointer<Int>.allocate(capacity: count)
                        let blockTailOffset = UnsafeMutablePointer<Int>.allocate(capacity: count)
                        defer {
                            blockTopOffsets.deallocate(); blockCutOffset.deallocate()
                            blockCutQuota.deallocate(); blockTailOffset.deallocate()
                        }
                        for k in 0..<topSpan {
                            var cur = topOffsets[minB + k]
                            let bucket = minB + k
                            for block in 0..<count {
                                blockTopOffsets[block * topSpan + k] = cur
                                let r = results[block]
                                if !r.hist.isEmpty && bucket >= r.minBucket && bucket <= r.maxBucket {
                                    cur += Int(r.hist[bucket - r.minBucket])
                                }
                            }
                        }
                        var cutCur = topOffsets[cutBucket]
                        var cutRem = takeAtCut
                        var tailCur = limit
                        for block in 0..<count {
                            let r = results[block]
                            var blockTop = 0
                            if !r.hist.isEmpty && r.minBucket < cutBucket {
                                let hi = min(r.maxBucket, cutBucket - 1)
                                for b in r.minBucket...hi { blockTop += Int(r.hist[b - r.minBucket]) }
                            }
                            let availCut = (!r.hist.isEmpty && cutBucket >= r.minBucket && cutBucket <= r.maxBucket)
                                ? Int(r.hist[cutBucket - r.minBucket]) : 0
                            let take = min(availCut, cutRem)
                            blockCutOffset[block] = cutCur; blockCutQuota[block] = take
                            cutCur += take; cutRem -= take
                            blockTailOffset[block] = tailCur
                            tailCur += r.total - (blockTop + take)
                        }
                        DispatchQueue.concurrentPerform(iterations: count) { block in
                            guard results[block].total > 0 else { return }
                            let localTop = topSpan > 0 ? blockTopOffsets.advanced(by: block * topSpan) : nil
                            var cutDst = blockCutOffset[block], cutLeft = blockCutQuota[block]
                            var tailDst = blockTailOffset[block]
                            results[block].original.withUnsafeBufferPointer { entries in
                                for entry in entries {
                                    let b = scoreBucket(entry.score)
                                    if b < cutBucket {
                                        let idx = b - minB
                                        let dst = localTop![idx]; localTop![idx] = dst + 1
                                        itemsPtr[dst] = entry.id; scoresPtr[dst] = entry.score
                                    } else if b == cutBucket && cutLeft > 0 {
                                        itemsPtr[cutDst] = entry.id; scoresPtr[cutDst] = entry.score
                                        cutDst += 1; cutLeft -= 1
                                    } else {
                                        itemsPtr[tailDst] = entry.id; tailDst += 1
                                    }
                                }
                            }
                        }
                    } else {
                        var tail = limit
                        for block in 0..<count where results[block].total > 0 {
                            results[block].original.withUnsafeBufferPointer { entries in
                                for entry in entries {
                                    let b = scoreBucket(entry.score)
                                    if b < cutBucket {
                                        let dst = topOffsets[b]; topOffsets[b] = dst + 1
                                        itemsPtr[dst] = entry.id; scoresPtr[dst] = entry.score
                                    } else if b == cutBucket && takeAtCut > 0 {
                                        let dst = topOffsets[b]; topOffsets[b] = dst + 1; takeAtCut -= 1
                                        itemsPtr[dst] = entry.id; scoresPtr[dst] = entry.score
                                    } else {
                                        itemsPtr[tail] = entry.id; tail += 1
                                    }
                                }
                            }
                        }
                    }
                }
                initialized = total
            }
            return (items, scores, limit)
        }
        var prefix = [Int](repeating: 0, count: scoreBuckets)
        var acc = 0
        for k in minB...maxB { prefix[k] = acc; acc += globalHist[k] }
        var scores = [Int32]()
        let items = Array<UInt32>(unsafeUninitializedCapacity: total) { itemsOut, itemsInit in
            scores = Array<Int32>(unsafeUninitializedCapacity: total) { scoresOut, scoresInit in
                let itemsPtr = itemsOut.baseAddress!, scoresPtr = scoresOut.baseAddress!
                if total >= 32_768 && workers > 1 {
                    let span = maxB - minB + 1
                    let blockOffsets = UnsafeMutablePointer<Int>.allocate(capacity: count * span)
                    defer { blockOffsets.deallocate() }
                    for k in 0..<span {
                        var cur = prefix[minB + k]
                        for block in 0..<count {
                            blockOffsets[block * span + k] = cur
                            let r = results[block]
                            let bucket = minB + k
                            if !r.hist.isEmpty && bucket >= r.minBucket && bucket <= r.maxBucket {
                                cur += Int(r.hist[bucket - r.minBucket])
                            }
                        }
                    }
                    DispatchQueue.concurrentPerform(iterations: count) { block in
                        guard results[block].total > 0 else { return }
                        let local = blockOffsets.advanced(by: block * span)
                        results[block].original.withUnsafeBufferPointer { entries in
                            for entry in entries {
                                let k = scoreBucket(entry.score) - minB
                                let dst = local[k]; local[k] = dst + 1
                                itemsPtr[dst] = entry.id; scoresPtr[dst] = entry.score
                            }
                        }
                    }
                } else {
                    for block in 0..<count where results[block].total > 0 {
                        results[block].original.withUnsafeBufferPointer { entries in
                            for entry in entries {
                                let k = scoreBucket(entry.score)
                                let dst = prefix[k]; prefix[k] = dst + 1
                                itemsPtr[dst] = entry.id; scoresPtr[dst] = entry.score
                            }
                        }
                    }
                }
                scoresInit = total
            }
            itemsInit = total
        }
        return (items, scores, total)
    }

    private static func mergeGeneral(_ results: UnsafeMutablePointer<ChunkResult>, count: Int, total: Int, narrowed: Bool, options: SearchOptions, store: IndexStore) -> ([UInt32], [Int32], Int) {
        let large = total > 200_000
        var items: [UInt32] = [], scores: [Int32] = []
        if options.sort == .relevance { scores.reserveCapacity(large ? 5000 : total) }
        if large {
            let selectedTop = mergeTop(results, count: count, options: options, store: store)
            var selected = [UInt8](repeating: 0, count: store.count)
            items = Array(unsafeUninitializedCapacity: total) { output, initialized in
                selected.withUnsafeMutableBufferPointer { mask in
                    var cursor = 0
                    for entry in selectedTop {
                        mask[Int(entry.id)] = 1; output[cursor] = entry.id; cursor += 1
                        if options.sort == .relevance { scores.append(entry.score) }
                    }
                    for block in 0..<count {
                        results[block].original.withUnsafeBufferPointer { entries in
                            for entry in entries where mask[Int(entry.id)] == 0 {
                                if narrowed { mask[Int(entry.id)] = 2 }
                                else { output[cursor] = entry.id; cursor += 1 }
                            }
                        }
                    }
                    if narrowed {
                        for i in 1..<mask.count where mask[i] == 2 { output[cursor] = UInt32(i); cursor += 1 }
                    }
                    initialized = cursor
                }
            }
            return (items, scores, selectedTop.count)
        }
        items.reserveCapacity(total)
        for block in 0..<count where results[block].sortedCount < results[block].total {
            results[block].original.sort { better($0, $1, options: options, store: store) }
            results[block].items = results[block].original.map(\.id)
            if options.sort == .relevance { results[block].scores = results[block].original.map(\.score) }
            results[block].sortedCount = results[block].total
        }
        let all = mergeTop(results, count: count, limit: total, options: options, store: store)
        for entry in all { items.append(entry.id); if options.sort == .relevance { scores.append(entry.score) } }
        return (items, scores, total)
    }

    private static func canNarrow(_ query: Query, options: SearchOptions, store: IndexStore, previous: SearchResult) -> Bool {
        guard previous.store === store, previous.storeVersion == store.version,
              previous.options.filter == options.filter, previous.options.pinyin == options.pinyin,
              !previous.query.isEmpty, !previous.query.isTimeDependent,
              query.clauses.count >= previous.query.clauses.count else { return false }
        for i in previous.query.clauses.indices {
            let old = previous.query.clauses[i].alternatives, new = query.clauses[i].alternatives
            guard old.count == 1, new.count == 1, !old[0].negated, !new[0].negated,
                  case .name(let oldNeedle, let oldCase) = old[0].matcher,
                  case .name(let newNeedle, let newCase) = new[0].matcher, oldCase == newCase,
                  !oldNeedle.isEmpty else { return false }
            if !oldCase && oldNeedle.allSatisfy({ $0 < 128 }) && newNeedle.contains(where: { $0 >= 128 }) { return false }
            let contains = newNeedle.withUnsafeBufferPointer { n in
                oldNeedle.withUnsafeBufferPointer { o in sift_contains(n.baseAddress, n.count, o.baseAddress, o.count, 1) != 0 }
            }
            if !contains { return false }
        }
        return true
    }

    private static func recent(_ query: Query, options: SearchOptions, store: IndexStore, started: CFAbsoluteTime, isCancelled: () -> Bool) -> SearchResult? {
        let isApps = options.kind == 2, isFolders = options.kind == 1
        let requireUserArea = !isApps && store.homeIndex != UInt32.max
        let kindMask = options.filter.kindMask & (isFolders ? UInt16.max : ~(1 << 1))
        let count = store.count - 1
        if count <= 0 {
            return SearchResult(store: store, query: query, options: options, items: [], total: 0, sortedCount: 0, elapsedMs: (CFAbsoluteTimeGetCurrent() - started) * 1000, scores: [])
        }
        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        let chunkSize = max(65536, store.count / (cores * 2))
        let chunkCount = (count + chunkSize - 1) / chunkSize
        let workers = min(cores, chunkCount)
        var partials = Array(repeating: [UInt32](), count: chunkCount)
        let cancelled = UnsafeMutablePointer<UInt8>.allocate(capacity: workers)
        cancelled.initialize(repeating: 0, count: workers)
        defer { cancelled.deallocate() }
        let customSort = options.sort != .relevance
        // Both sort paths use kindMask. Document packages have the directory flag too.
        let effectiveOptions = customSort ? options : SearchOptions(sort: .modified, ascending: false)
        partials.withUnsafeMutableBufferPointer { outputs in
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                var block = worker
                let cap = isApps ? 4096 : 200
                let buf = UnsafeMutablePointer<UInt32>.allocate(capacity: cap)
                defer { buf.deallocate() }
                var localHeap: [SiftRanked] = []
                if customSort && !isApps { localHeap.reserveCapacity(200) }
                while block < chunkCount {
                    if isCancelled() { cancelled[worker] = 1; break }
                    let e0 = 1 + block * chunkSize, e1 = min(e0 + chunkSize, store.count)
                    if isApps {
                        var collected: [UInt32] = []
                        var cur = e0
                        while cur < e1 {
                            let end = min(cur + 4096, e1)
                            let n = sift_recent_chunk(UInt32(cur), UInt32(end), store.flags, store.kind, store.mtime, 0, kindMask, buf, 4096, 0)
                            if n > 0 { collected.append(contentsOf: UnsafeBufferPointer(start: buf, count: n)) }
                            cur = end
                        }
                        outputs[block] = collected
                    } else if !customSort {
                        let n = sift_recent_chunk(UInt32(e0), UInt32(e1), store.flags, store.kind, store.mtime, requireUserArea ? 1 : 0, kindMask, buf, 200, 1)
                        outputs[block] = Array(UnsafeBufferPointer(start: buf, count: n))
                    } else {
                        localHeap.removeAll(keepingCapacity: true)
                        let forbidden: UInt8 = SiftFlag.deleted | SiftFlag.hidden | SiftFlag.noise | SiftFlag.inPackage
                        var i = e0
                        while i < e1 {
                            if (i & 4095) == 0 && isCancelled() { cancelled[worker] = 1; break }
                            let f = store.flags[i]
                            if (f & forbidden) == 0 &&
                               (!requireUserArea || (f & SiftFlag.userArea) != 0) &&
                               (kindMask & (1 << store.kind[i])) != 0 {
                                pushTop(SiftRanked(id: UInt32(i), score: 0), limit: 200, heap: &localHeap, options: effectiveOptions, store: store)
                            }
                            i += 1
                        }
                        outputs[block] = localHeap.map(\.id)
                    }
                    block += workers
                }
            }
        }
        if (0..<workers).contains(where: { cancelled[$0] != 0 }) || isCancelled() { return nil }
        var merged: [SiftRanked] = []
        merged.reserveCapacity(isApps ? 256 : 200)
        for chunk in partials {
            for id in chunk {
                let entry = SiftRanked(id: id, score: 0)
                if isApps { merged.append(entry) }
                else { pushTop(entry, limit: 200, heap: &merged, options: effectiveOptions, store: store) }
            }
        }
        merged.sort { better($0, $1, options: effectiveOptions, store: store) }
        if isCancelled() { return nil }
        let ids = merged.map(\.id)
        return SearchResult(store: store, query: query, options: options, items: ids, total: ids.count, sortedCount: ids.count, elapsedMs: (CFAbsoluteTimeGetCurrent() - started) * 1000, scores: [])
    }

    private static func makePlan(_ query: Query, store: IndexStore, pinyin: Bool, preserveOrder: Bool = false, buildIndexAccelerators: Bool = true) -> SearchPlan {
        let plan = SearchPlan()
        let rootComponents = store.rootPath.lowercased().split(separator: "/", omittingEmptySubsequences: false).map { Array($0.utf8) }
        let clauses = preserveOrder ? query.clauses : query.clauses.sorted(by: { !$0.alternatives.contains(where: { $0.negated }) && $1.alternatives.contains(where: { $0.negated }) })
        plan.filterSpec.names = UnsafePointer(store.names)
        plan.filterSpec.name_off = UnsafePointer(store.nameOff)
        plan.filterSpec.size_c = UnsafePointer(store.sizeC)
        var allCoveredByFilter = !clauses.isEmpty
        var pathMasksUsed = 0
        var extClausesUsed = 0
        for clause in clauses {
            let start = plan.atoms.count
            var clauseEmptyMask = false
            for atom in clause.alternatives {
                var hot = HotAtom(tag: .name, negated: atom.negated)
                hot.excludesAncestors = atom.excludesAncestors
                switch atom.matcher {
                case .name(let n, let cs):
                    hot.tag = .name; hot.bytes = plan.bytes(n); hot.length = n.count; hot.flag = cs; hot.ascii = n.allSatisfy { $0 < 128 }
                    hot.excludesRootAncestor = atom.excludesAncestors && rootComponents.contains(n)
                case .path(let c):
                    var normalized = c
                    if store.rootPath != "/" && c.count >= rootComponents.count && c.prefix(rootComponents.count).elementsEqual(rootComponents, by: { $0 == $1 }) { normalized = [[]] + c.dropFirst(rootComponents.count) }
                    hot.tag = .path; hot.components = plan.spans(normalized); hot.componentCount = normalized.count
                    if buildIndexAccelerators && normalized.count >= 2 && normalized.last!.isEmpty {
                        let built = plan.descendantMask(store: store, components: hot.components!, count: normalized.count)
                        hot.pathMask = built.mask; clauseEmptyMask = built.empty
                    }
                case .glob(let p, let onPath):
                    hot.tag = .glob; hot.bytes = plan.bytes(p); hot.length = p.count; hot.flag = onPath
                    hot.ascii = p.allSatisfy { $0 < 128 }
                    if onPath && !hot.ascii && plan.foldedGlobRoot == nil {
                        plan.foldedGlobRoot = Array(store.rootPath.lowercased().utf8)
                    }
                case .regex(let r, let onPath):
                    hot.tag = .regex; hot.regexIndex = plan.regexes.count; plan.regexes.append(r); hot.flag = onPath
                    let prefix = r.options.intersection([.caseInsensitive, .anchorsMatchLines]).isEmpty ? literalRegexPrefix(r.pattern) : []
                    hot.bytes = plan.bytes(prefix); hot.length = prefix.count
                case .ext(let keys):
                    let sorted = keys.sorted(); hot.tag = .ext; hot.extKeys = plan.keys(sorted); hot.extCount = sorted.count
                    var mask: UInt16 = 1 << 1
                    for key in sorted {
                        let kind = Classifier.kind(forExtension: key)
                        if kind == 0 { mask = 0; break }
                        mask |= 1 << kind
                    }
                    hot.extKindMask = mask
                case .noExtension: hot.tag = .noExtension
                case .kind(let k): hot.tag = .kind; hot.lower = UInt64(k)
                case .filesOnly: hot.tag = .filesOnly
                case .foldersOnly: hot.tag = .foldersOnly
                case .fileName(let n): hot.tag = .fileName; hot.bytes = plan.bytes(n); hot.length = n.count; hot.ascii = n.allSatisfy { $0 < 128 }
                case .folderName(let n): hot.tag = .folderName; hot.bytes = plan.bytes(n); hot.length = n.count; hot.ascii = n.allSatisfy { $0 < 128 }
                case .kindName(let k, let n): hot.tag = .kindName; hot.lower = UInt64(k); hot.bytes = plan.bytes(n); hot.length = n.count; hot.ascii = n.allSatisfy { $0 < 128 }
                case .size(let r): hot.tag = .size; hot.lower = r.lowerBound; hot.upper = r.upperBound
                case .modified(let r): hot.tag = .modified; hot.lower = UInt64(r.lowerBound); hot.upper = UInt64(r.upperBound)
                case .depth(let r): hot.tag = .depth; hot.lower = UInt64(r.lowerBound); hot.upper = UInt64(r.upperBound)
                case .nameLength(let r): hot.tag = .nameLength; hot.lower = UInt64(max(0, r.lowerBound)); hot.upper = UInt64(max(0, r.upperBound))
                case .parent(let n): hot.tag = .parent; hot.bytes = plan.bytes(n); hot.length = n.count; hot.ascii = n.allSatisfy { $0 < 128 }
                case .wholeWord(let n): hot.tag = .wholeWord; hot.bytes = plan.bytes(n); hot.length = n.count; hot.ascii = n.allSatisfy { $0 < 128 }
                case .wholeName(let n): hot.tag = .wholeName; hot.bytes = plan.bytes(n); hot.length = n.count; hot.ascii = n.allSatisfy { $0 < 128 }
                }
                plan.atoms.append(hot)
            }
            let count = plan.atoms.count - start
            plan.clauses.append(ClauseRange(start: start, count: count))
            if buildIndexAccelerators && count == 1 && !plan.atoms[start].negated {
                let atom = plan.atoms[start]
                switch atom.tag {
                case .ext:
                    if atom.extKindMask != 0 { plan.allowedKinds &= atom.extKindMask }
                    if extClausesUsed == 0 {
                        plan.filterSpec.ext_keys = atom.extKeys
                        plan.filterSpec.ext_count = atom.extCount
                        plan.filterSpec.filter_mask |= 1
                        extClausesUsed += 1
                    } else { allCoveredByFilter = false }
                case .noExtension:
                    plan.allowedKinds &= ~(1 << 1)
                    plan.filterSpec.filter_mask |= 2
                case .kind: plan.allowedKinds &= 1 << atom.lower
                case .filesOnly: plan.allowedKinds &= ~(1 << 1)
                case .foldersOnly: plan.allowedKinds &= 1 << 1
                case .size:
                    if (plan.filterSpec.filter_mask & 4) == 0 {
                        plan.filterSpec.min_size = atom.lower; plan.filterSpec.max_size = atom.upper
                        plan.filterSpec.filter_mask |= 4
                    } else {
                        plan.filterSpec.min_size = max(plan.filterSpec.min_size, atom.lower)
                        plan.filterSpec.max_size = min(plan.filterSpec.max_size, atom.upper)
                        if plan.filterSpec.min_size > plan.filterSpec.max_size { plan.impossible = true }
                    }
                case .modified:
                    let lo = UInt32(clamping: atom.lower), hi = UInt32(clamping: atom.upper)
                    if (plan.filterSpec.filter_mask & 8) == 0 {
                        plan.filterSpec.min_mtime = lo; plan.filterSpec.max_mtime = hi
                        plan.filterSpec.filter_mask |= 8
                    } else {
                        plan.filterSpec.min_mtime = max(plan.filterSpec.min_mtime, lo)
                        plan.filterSpec.max_mtime = min(plan.filterSpec.max_mtime, hi)
                        if plan.filterSpec.min_mtime > plan.filterSpec.max_mtime { plan.impossible = true }
                    }
                case .depth:
                    let lo = UInt8(clamping: atom.lower), hi = UInt8(clamping: atom.upper)
                    if (plan.filterSpec.filter_mask & 16) == 0 {
                        plan.filterSpec.min_depth = lo; plan.filterSpec.max_depth = hi
                        plan.filterSpec.filter_mask |= 16
                    } else {
                        plan.filterSpec.min_depth = max(plan.filterSpec.min_depth, lo)
                        plan.filterSpec.max_depth = min(plan.filterSpec.max_depth, hi)
                        if plan.filterSpec.min_depth > plan.filterSpec.max_depth { plan.impossible = true }
                    }
                case .nameLength:
                    let lo = UInt32(clamping: atom.lower), hi = UInt32(clamping: atom.upper)
                    if (plan.filterSpec.filter_mask & 32) == 0 {
                        plan.filterSpec.min_len = lo; plan.filterSpec.max_len = hi
                        plan.filterSpec.filter_mask |= 32
                    } else {
                        plan.filterSpec.min_len = max(plan.filterSpec.min_len, lo)
                        plan.filterSpec.max_len = min(plan.filterSpec.max_len, hi)
                        if plan.filterSpec.min_len > plan.filterSpec.max_len { plan.impossible = true }
                    }
                case .path:
                    if atom.pathMask != nil {
                        if clauseEmptyMask { plan.impossible = true }
                        if plan.requiredPath == nil { plan.requiredPath = atom.pathMask; pathMasksUsed += 1 }
                        else { allCoveredByFilter = false }
                    } else { allCoveredByFilter = false }
                default: allCoveredByFilter = false
                }
            } else {
                allCoveredByFilter = false
            }
        }
        plan.rootBytes = Array(store.rootPath.utf8)
        guard buildIndexAccelerators else { return plan }
        plan.filterCoversAll = allCoveredByFilter && pathMasksUsed <= 1
        var drivers: [DriverNeedle]?, bestLength = 0
        for clause in query.clauses {
            var needles: [DriverNeedle] = []
            for atom in clause.alternatives {
                if atom.negated { needles.removeAll(); break }
                if case .name(let n, let cs) = atom.matcher {
                    needles.append(DriverNeedle(bytes: n, scanAlt: !cs && (pinyin && n.allSatisfy { $0 < 128 } || n.contains { $0 >= 128 }), caseSensitive: cs))
                } else if case .wholeWord(let n) = atom.matcher {
                    needles.append(DriverNeedle(bytes: n, scanAlt: n.contains { $0 >= 128 }, caseSensitive: false))
                } else if case .wholeName(let n) = atom.matcher {
                    needles.append(DriverNeedle(bytes: n, scanAlt: n.contains { $0 >= 128 }, caseSensitive: false))
                } else if case .glob(let p, let onPath) = atom.matcher, !onPath && clause.alternatives.count == 1 {
                    let part = p.split(whereSeparator: { $0 == 42 || $0 == 63 }).max { $0.count < $1.count }.map(Array.init) ?? []
                    if !part.isEmpty { needles.append(DriverNeedle(bytes: part, scanAlt: part.contains { $0 >= 128 })) }
                } else if case .regex(let r, let onPath) = atom.matcher, !onPath && clause.alternatives.count == 1,
                          r.options.intersection([.caseInsensitive, .anchorsMatchLines]).isEmpty {
                    let prefix = literalRegexPrefix(r.pattern)
                    if !prefix.isEmpty { needles.append(DriverNeedle(bytes: prefix, scanAlt: false, caseSensitive: true)) }
                } else { needles.removeAll(); break }
            }
            if let shortest = needles.map(\.bytes.count).min(), shortest > bestLength { drivers = needles; bestLength = shortest }
        }
        plan.drivers = drivers
        return plan
    }

    private static func literalRegexPrefix(_ pattern: String) -> [UInt8] {
        guard pattern.first == "^", !pattern.contains("|") else { return [] }
        var prefix: [UInt8] = []
        for byte in pattern.utf8.dropFirst() {
            if byte == 42 || byte == 63 || byte == 123 { return [] }
            if byte == 92 || byte == 46 || byte == 43 || byte == 91 || byte == 40 || byte == 124 || byte == 36 || byte == 94 { break }
            prefix.append(byte)
        }
        return prefix
    }

    private static func processChunk(e0: Int, e1: Int, candidates: UnsafeBufferPointer<UInt32>?, sortAll: Bool, bucketMode: Bool, plan: SearchPlan, options: SearchOptions, store: IndexStore, now: UInt32, scratch: SearchScratch, isCancelled: () -> Bool) -> ChunkResult? {
        scratch.ranked.removeAll(keepingCapacity: true)
        var cancelled = false
        var histReady = false
        if bucketMode { memset(scratch.hist, 0, scoreBuckets * MemoryLayout<UInt32>.stride) }

        plan.atoms.withUnsafeBufferPointer { atoms in
            plan.clauses.withUnsafeBufferPointer { clauses in
                let simpleName = options.sort == .relevance && plan.canBatchName
                // Fast path 1: fused single-pass C SIMD scan + filter + relevance score + histogram.
                if simpleName && atoms.count == 1 && candidates == nil && plan.drivers != nil {
                    let atom = atoms[0]
                    let kindMask = options.filter.kindMask
                    let histPtr = bucketMode ? scratch.hist : nil
                    var resume = UInt32(e0), batch = 0
                    while resume < e1 {
                        if batch > 0 && isCancelled() { cancelled = true; return }
                        let count = sift_scan_score_name(store.names, store.nameOff, store.flags, store.kind, store.depth, store.mtime,
                                                         resume, UInt32(e1), kindMask, atom.bytes, atom.length, atom.flag ? 1 : 0,
                                                         now, scratch.rankedOut, 4096, &resume, histPtr)
                        if count > 0 { scratch.ranked.append(contentsOf: UnsafeBufferPointer(start: scratch.rankedOut, count: count)) }
                        batch += 1
                    }
                    histReady = bucketMode
                    if let driver = plan.drivers?.first, driver.scanAlt {
                        let a0 = lowerBound(store.altOwner, store.altCount, UInt32(e0))
                        let a1 = lowerBound(store.altOwner, store.altCount, UInt32(e1))
                        if a0 < a1 {
                            scratch.streams[0].removeAll(keepingCapacity: true)
                            if scanEntries(blob: store.altNames, offsets: store.altOff, e0: a0, e1: a1, needle: driver.bytes, cs: false, owner: store.altOwner, out: &scratch.streams[0], scratch: scratch, isCancelled: isCancelled) { cancelled = true; return }
                            if !scratch.streams[0].isEmpty {
                                mergeAltHits(atoms: atoms, clauses: clauses, plan: plan, options: options, store: store, now: now, scratch: scratch, histPtr: histPtr, isCancelled: isCancelled)
                            }
                        }
                    }
                    return
                }
                // Fast path 2: fused C filter + metadata relevance score + histogram (kind:, ext:, size:, dm:, depth:, len:, src/, filesOnly, foldersOnly).
                if candidates == nil && plan.drivers == nil && plan.filterCoversAll {
                    let kindMask = plan.allowedKinds & options.filter.kindMask
                    let scoreRel: Int32 = options.sort == .relevance ? 1 : 0
                    let histPtr = bucketMode ? scratch.hist : nil
                    var spec = plan.filterSpec
                    let hasSpec = spec.filter_mask != 0
                    var resume = UInt32(e0), batch = 0
                    while resume < e1 {
                        if batch > 0 && isCancelled() { cancelled = true; return }
                        let count = withUnsafePointer(to: &spec) { specPtr in
                            sift_filter_score_entries(resume, UInt32(e1), store.flags, store.kind, store.depth, store.mtime,
                                                      kindMask, plan.requiredPath, hasSpec ? specPtr : nil, scoreRel, now, scratch.rankedOut, 4096, &resume, histPtr)
                        }
                        if count > 0 { scratch.ranked.append(contentsOf: UnsafeBufferPointer(start: scratch.rankedOut, count: count)) }
                        batch += 1
                    }
                    histReady = bucketMode
                    return
                }
                // General paths.
                if let candidates {
                    scratch.candidates.removeAll(keepingCapacity: true)
                    if simpleName {
                        let atom = atoms[0]
                        var start = 0
                        while start < candidates.count {
                            if start > 0 && isCancelled() { cancelled = true; return }
                            let end = min(start + 4096, candidates.count)
                            let batch = UnsafeBufferPointer(rebasing: candidates[start..<end])
                            let count = sift_scan_candidates(batch.baseAddress, batch.count, store.names, store.nameOff,
                                                             atom.bytes, atom.length, atom.flag ? 1 : 0,
                                                             !atom.flag && (options.pinyin || !atom.ascii) ? 1 : 0, scratch.scanOut)
                            scratch.candidates.append(contentsOf: UnsafeBufferPointer(start: scratch.scanOut, count: count))
                            start = end
                        }
                    } else { scratch.candidates.append(contentsOf: candidates) }
                } else if let drivers = plan.drivers {
                    cancelled = generateCandidates(e0: e0, e1: e1, drivers: drivers, store: store, scratch: scratch, isCancelled: isCancelled)
                }
                if cancelled { return }
                if simpleName {
                    cancelled = scoreNameBatch(atoms: atoms, clauses: clauses, candidates: scratch.candidates, plan: plan, options: options, store: store, now: now, scratch: scratch, isCancelled: isCancelled)
                } else if candidates != nil || plan.drivers != nil {
                    var start = 0
                    while start < scratch.candidates.count {
                        if start > 0 && isCancelled() { cancelled = true; return }
                        let end = min(start + 4096, scratch.candidates.count)
                        for j in start..<end {
                            if let entry = evaluateHot(id: scratch.candidates[j], atoms: atoms.baseAddress!, clauses: clauses.baseAddress!, clauseCount: clauses.count, plan: plan, options: options, store: store, now: now, scratch: scratch, isCancelled: isCancelled) { scratch.ranked.append(entry) }
                        }
                        start = end
                    }
                } else if plan.hasFastFilter || options.filter != .all {
                    let kindMask = plan.allowedKinds & options.filter.kindMask
                    var start = e0
                    while start < e1 {
                        if start > e0 && isCancelled() { cancelled = true; return }
                        let end = min(start + 4096, e1)
                        let count = sift_filter_entries(UInt32(start), UInt32(end), store.flags, store.kind, kindMask, plan.requiredPath, scratch.scanOut)
                        for j in 0..<count {
                            if let entry = evaluateHot(id: scratch.scanOut[j], atoms: atoms.baseAddress!, clauses: clauses.baseAddress!, clauseCount: clauses.count, plan: plan, options: options, store: store, now: now, scratch: scratch, isCancelled: isCancelled) { scratch.ranked.append(entry) }
                        }
                        start = end
                    }
                } else {
                    var start = e0
                    while start < e1 {
                        if start > e0 && isCancelled() { cancelled = true; return }
                        let end = min(start + 4096, e1)
                        for i in start..<end {
                            if let entry = evaluateHot(id: UInt32(i), atoms: atoms.baseAddress!, clauses: clauses.baseAddress!, clauseCount: clauses.count, plan: plan, options: options, store: store, now: now, scratch: scratch, isCancelled: isCancelled) { scratch.ranked.append(entry) }
                        }
                        start = end
                    }
                }
            }
        }
        if cancelled { return nil }
        let count = scratch.ranked.count
        var result = ChunkResult()
        result.total = count
        if count == 0 { return result }
        result.original = scratch.ranked
        if bucketMode {
            if !histReady {
                scratch.ranked.withUnsafeBufferPointer { entries in
                    for entry in entries { scratch.hist[scoreBucket(entry.score)] &+= 1 }
                }
            }
            var minB = scoreBuckets, maxB = -1
            for k in 0..<scoreBuckets where scratch.hist[k] != 0 {
                if k < minB { minB = k }
                maxB = k
            }
            result.minBucket = minB; result.maxBucket = maxB
            result.hist = minB <= maxB ? Array(UnsafeBufferPointer(start: scratch.hist.advanced(by: minB), count: maxB - minB + 1)) : []
            return result
        }
        let prefixCapacity = sortAll || count <= 50_000 ? count : min(count, 5000)
        result.items.reserveCapacity(prefixCapacity)
        if options.sort == .relevance { result.scores.reserveCapacity(prefixCapacity) }
        if sortAll || count <= 50_000 {
            scratch.ranked.sort { better($0, $1, options: options, store: store) }
            result.sortedCount = count
            for entry in scratch.ranked {
                result.items.append(entry.id)
                if options.sort == .relevance { result.scores.append(entry.score) }
            }
        } else {
            bestK(scratch.ranked, count: 5000, options: options, store: store, heap: &scratch.heap)
            result.sortedCount = scratch.heap.count
            for entry in scratch.heap {
                result.items.append(entry.id)
                if options.sort == .relevance { result.scores.append(entry.score) }
            }
        }
        return result
    }

    private static func mergeAltHits(atoms: UnsafeBufferPointer<HotAtom>, clauses: UnsafeBufferPointer<ClauseRange>, plan: SearchPlan, options: SearchOptions, store: IndexStore, now: UInt32, scratch: SearchScratch, histPtr: UnsafeMutablePointer<UInt32>?, isCancelled: () -> Bool) {
        scratch.altHits.removeAll(keepingCapacity: true)
        var rIdx = 0, lastAlt = UInt32.max
        let rCount = scratch.ranked.count
        for id in scratch.streams[0] {
            if id == lastAlt { continue }
            lastAlt = id
            while rIdx < rCount && scratch.ranked[rIdx].id < id { rIdx += 1 }
            if rIdx < rCount && scratch.ranked[rIdx].id == id { continue }
            if let entry = evaluateHot(id: id, atoms: atoms.baseAddress!, clauses: clauses.baseAddress!, clauseCount: clauses.count, plan: plan, options: options, store: store, now: now, scratch: scratch, isCancelled: isCancelled) {
                scratch.altHits.append(entry)
                if let histPtr { histPtr[scoreBucket(entry.score)] &+= 1 }
            }
        }
        if scratch.altHits.isEmpty { return }
        if scratch.ranked.isEmpty { scratch.ranked.append(contentsOf: scratch.altHits); return }
        // In-place reverse merge keeps scratch.ranked sorted by ascending id.
        let aCount = scratch.ranked.count, bCount = scratch.altHits.count
        scratch.ranked.append(contentsOf: repeatElement(SiftRanked(id: 0, score: 0), count: bCount))
        var i = aCount - 1, j = bCount - 1, dst = aCount + bCount - 1
        while j >= 0 {
            if i >= 0 && scratch.ranked[i].id > scratch.altHits[j].id {
                scratch.ranked[dst] = scratch.ranked[i]; i -= 1
            } else {
                scratch.ranked[dst] = scratch.altHits[j]; j -= 1
            }
            dst -= 1
        }
    }

    private static func scoreNameBatch(atoms: UnsafeBufferPointer<HotAtom>, clauses: UnsafeBufferPointer<ClauseRange>, candidates: [UInt32], plan: SearchPlan, options: SearchOptions, store: IndexStore, now: UInt32, scratch: SearchScratch, isCancelled: () -> Bool) -> Bool {
        let atom = atoms[0], kindMask = options.filter.kindMask
        var batchStart = 0
        while batchStart < candidates.count {
            if batchStart > 0 && isCancelled() { return true }
            let batchEnd = min(batchStart + 4096, candidates.count)
            candidates.withUnsafeBufferPointer { allIDs in
                let ids = UnsafeBufferPointer(rebasing: allIDs[batchStart..<batchEnd])
                sift_score_name_batch(ids.baseAddress, ids.count, store.names, store.nameOff, store.flags, store.kind, store.depth, store.mtime, atom.bytes, atom.length, atom.flag ? 1 : 0, now, scratch.scoreOut)
                for a in 1..<atoms.count {
                    let excluded = atoms[a]
                    sift_exclude_name_batch(ids.baseAddress, ids.count, store.names, store.nameOff, store.parent, store.flags, store.kind, kindMask, excluded.bytes, excluded.length, excluded.flag ? 1 : 0, excluded.excludesAncestors ? 1 : 0, excluded.excludesRootAncestor ? 1 : 0, scratch.scoreOut)
                }
                for j in 0..<ids.count {
                    let id = ids[j], i = Int(id)
                    if store.flags[i] & SiftFlag.deleted != 0 { continue }
                    if kindMask & (1 << store.kind[i]) == 0 { continue }
                    let score = scratch.scoreOut[j]
                    if score == MACEVERYTHING_SCORE_NO_MATCH { continue }
                    if score == MACEVERYTHING_SCORE_FALLBACK {
                        if let fallback = evaluateHot(id: id, atoms: atoms.baseAddress!, clauses: clauses.baseAddress!, clauseCount: clauses.count, plan: plan, options: options, store: store, now: now, scratch: scratch, isCancelled: isCancelled) { scratch.ranked.append(fallback) }
                    } else {
                        scratch.ranked.append(SiftRanked(id: id, score: score))
                    }
                }
            }
            batchStart = batchEnd
        }
        return false
    }

    private static func generateCandidates(e0: Int, e1: Int, drivers: [DriverNeedle], store: IndexStore, scratch: SearchScratch, isCancelled: () -> Bool) -> Bool {
        scratch.candidates.removeAll(keepingCapacity: true)
        var streamCount = 0
        for driver in drivers {
            scratch.streams[streamCount].removeAll(keepingCapacity: true)
            if scanEntries(blob: store.names, offsets: store.nameOff, e0: e0, e1: e1, needle: driver.bytes, cs: driver.caseSensitive, owner: nil, out: &scratch.streams[streamCount], scratch: scratch, isCancelled: isCancelled) { return true }
            streamCount += 1
            if driver.scanAlt {
                let a0 = lowerBound(store.altOwner, store.altCount, UInt32(e0))
                let a1 = lowerBound(store.altOwner, store.altCount, UInt32(e1))
                scratch.streams[streamCount].removeAll(keepingCapacity: true)
                if a0 < a1 && scanEntries(blob: store.altNames, offsets: store.altOff, e0: a0, e1: a1, needle: driver.bytes, cs: false, owner: store.altOwner, out: &scratch.streams[streamCount], scratch: scratch, isCancelled: isCancelled) { return true }
                streamCount += 1
            }
        }
        if streamCount == 1 || (streamCount == 2 && scratch.streams[1].isEmpty) {
            scratch.candidates.append(contentsOf: scratch.streams[0]); return false
        }
        if streamCount == 2 {
            var stopped = false
            scratch.streams[0].withUnsafeBufferPointer { a in
                scratch.streams[1].withUnsafeBufferPointer { b in
                    var x = 0, y = 0, steps = 0
                    while x < a.count || y < b.count {
                        if steps > 0 && steps & 4095 == 0 && isCancelled() { stopped = true; return }
                        let next = min(x < a.count ? a[x] : .max, y < b.count ? b[y] : .max)
                        scratch.candidates.append(next)
                        while x < a.count && a[x] == next { x += 1 }
                        while y < b.count && b[y] == next { y += 1 }
                        steps += 1
                    }
                }
            }
            return stopped
        }
        for j in 0..<streamCount { scratch.positions[j] = 0 }
        var steps = 0
        while true {
            if steps > 0 && steps & 4095 == 0 && isCancelled() { return true }
            var next = UInt32.max
            for j in 0..<streamCount where scratch.positions[j] < scratch.streams[j].count {
                let id = scratch.streams[j][scratch.positions[j]]
                if id < next { next = id }
            }
            if next == UInt32.max { break }
            scratch.candidates.append(next)
            for j in 0..<streamCount {
                while scratch.positions[j] < scratch.streams[j].count && scratch.streams[j][scratch.positions[j]] == next { scratch.positions[j] += 1 }
            }
            steps += 1
        }
        return false
    }

    private static func scanEntries(blob: UnsafeMutablePointer<UInt8>, offsets: UnsafeMutablePointer<UInt32>, e0: Int, e1: Int, needle: [UInt8], cs: Bool, owner: UnsafeMutablePointer<UInt32>?, out: inout [UInt32], scratch: SearchScratch, isCancelled: () -> Bool) -> Bool {
        var cancelled = false
        needle.withUnsafeBufferPointer { n in
            var start = e0
            while start < e1 {
                if start > e0 && isCancelled() { cancelled = true; return }
                let end = min(start + 4096, e1)
                var resume = UInt32(start)
                while resume < end {
                    let count = sift_scan_entries(blob, offsets, resume, UInt32(end), n.baseAddress, n.count, cs ? 1 : 0, scratch.scanOut, 4096, &resume)
                    if let owner { for j in 0..<count { out.append(owner[Int(scratch.scanOut[j])]) } }
                    else if count > 0 { out.append(contentsOf: UnsafeBufferPointer(start: scratch.scanOut, count: count)) }
                }
                start = end
            }
        }
        return cancelled
    }

    private static func lowerBound(_ owners: UnsafeMutablePointer<UInt32>, _ count: Int, _ value: UInt32) -> Int {
        var lo = 0, hi = count
        while lo < hi { let mid = (lo + hi) >> 1; if owners[mid] < value { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    private static func evaluateHot(id: UInt32, atoms: UnsafePointer<HotAtom>, clauses: UnsafePointer<ClauseRange>, clauseCount: Int, plan: SearchPlan, options: SearchOptions, store: IndexStore, now: UInt32, scratch: SearchScratch, isCancelled: () -> Bool) -> SiftRanked? {
        let i = Int(id), flags = store.flags[i]
        if flags & SiftFlag.deleted != 0 { return nil }
        if !options.filter.includes(store.kind[i]) { return nil }
        let scoreNeeded = options.sort == .relevance
        var baseSum = 0, baseCount = 0, needleLength = 0
        for c in 0..<clauseCount {
            let clause = clauses[c]
            var any = false
            for a in clause.start..<(clause.start + clause.count) {
                let atom = atoms.advanced(by: a)
                let outcome = matchHot(atom, id: id, plan: plan, options: options, store: store, scratch: scratch, scoreNeeded: scoreNeeded, isCancelled: isCancelled)
                if outcome.aborted { return nil }
                if atom.pointee.negated ? !outcome.matched : outcome.matched { any = true }
                if scoreNeeded && outcome.matched && !atom.pointee.negated && outcome.baseScore > 0 { baseSum += outcome.baseScore; baseCount += 1; needleLength += outcome.needleLength }
                if any && !scoreNeeded { break }
            }
            if !any { return nil }
        }
        if !scoreNeeded { return SiftRanked(id: id, score: 0) }
        let nameLength = Int(store.nameOff[i + 1] - store.nameOff[i])
        var score = baseCount == 0 ? 400 : baseSum / baseCount - 2 * min(max(0, nameLength - needleLength), 64)
        if flags & SiftFlag.userArea != 0 && flags & (SiftFlag.noise | SiftFlag.inPackage | SiftFlag.hidden) == 0 { score += 60 }
        if store.kind[i] == 2 { score += 150 }
        if store.kind[i] == 1 { score += 20 }
        let age = now >= store.mtime[i] ? now - store.mtime[i] : 0
        if age <= 86_400 { score += 60 } else if age <= 604_800 { score += 45 } else if age <= 2_592_000 { score += 30 } else if age <= 31_536_000 { score += 10 }
        if flags & SiftFlag.noise != 0 { score -= 350 }
        if flags & SiftFlag.inPackage != 0 { score -= 300 }
        if flags & SiftFlag.hidden != 0 { score -= 200 }
        score -= 5 * min(Int(store.depth[i]), 16)
        return SiftRanked(id: id, score: Int32(clamping: score))
    }

    private static func matchHot(_ pointer: UnsafePointer<HotAtom>, id: UInt32, plan: SearchPlan, options: SearchOptions, store: IndexStore, scratch: SearchScratch, scoreNeeded: Bool, isCancelled: () -> Bool) -> AtomMatch {
        let atom = pointer.pointee, i = Int(id)
        switch atom.tag {
        case .ext: if atom.extKindMask != 0 && atom.extKindMask & (1 << store.kind[i]) == 0 { return .miss }
        case .noExtension: if store.kind[i] == 1 { return .miss }
        case .path: if let mask = atom.pathMask { return mask[i] & 1 != 0 ? .hit : .miss }
        case .kind: return store.kind[i] == UInt8(atom.lower) ? .hit : .miss
        case .filesOnly: return store.kind[i] != 1 ? .hit : .miss
        case .foldersOnly: return store.kind[i] == 1 ? .hit : .miss
        case .size: let size = store.size(id); return size >= atom.lower && size <= atom.upper ? .hit : .miss
        case .modified: let time = UInt64(store.mtime[i]); return time >= atom.lower && time <= atom.upper ? .hit : .miss
        case .depth: let d = UInt64(store.depth[i]); return d >= atom.lower && d <= atom.upper ? .hit : .miss
        case .nameLength: let len = UInt64(store.nameOff[i + 1] - store.nameOff[i]); return len >= atom.lower && len <= atom.upper ? .hit : .miss
        case .parent:
            let p = store.parent[i]
            if p == 0 {
                if let last = plan.rootBytes.split(separator: 47).last {
                    return Array(last).withUnsafeBufferPointer { sift_equals($0.baseAddress, $0.count, atom.bytes, atom.length, 0) != 0 ? .hit : .miss }
                }
                return .miss
            }
            let pname = store.nameBytes(p)
            return sift_equals(pname.baseAddress, pname.count, atom.bytes, atom.length, 0) != 0 ? .hit : .miss
        default: break
        }
        let name = UnsafeBufferPointer(start: store.names.advanced(by: Int(store.nameOff[i])), count: Int(store.nameOff[i + 1] - store.nameOff[i]))
        switch atom.tag {
        case .name:
            let match = matchNameHot(name, needle: UnsafeBufferPointer(start: atom.bytes, count: atom.length), cs: atom.flag, ascii: atom.ascii, id: id, pinyin: options.pinyin, store: store, scoreNeeded: scoreNeeded)
            if atom.excludesAncestors && !match.0 {
                if atom.excludesRootAncestor || sift_has_ancestor(id, store.parent, store.names, store.nameOff, atom.bytes, atom.length) != 0 { return .hit }
                if !atom.ascii {
                    var parent = store.parent[i]
                    while parent != 0 {
                        let begin = lowerBound(store.altOwner, store.altCount, parent), end = lowerBound(store.altOwner, store.altCount, parent &+ 1)
                        for a in begin..<end where Int(store.altOff[a + 1] - store.altOff[a]) == atom.length {
                            if sift_equals(store.altNames.advanced(by: Int(store.altOff[a])), atom.length, atom.bytes, atom.length, 0) != 0 { return .hit }
                        }
                        parent = store.parent[Int(parent)]
                    }
                }
            }
            return AtomMatch(matched: match.0, baseScore: match.1, needleLength: match.2)
        case .fileName, .folderName:
            if (atom.tag == .fileName) == (store.kind[i] == 1) { return .miss }
            let match = matchNameHot(name, needle: UnsafeBufferPointer(start: atom.bytes, count: atom.length), cs: false, ascii: atom.ascii, id: id, pinyin: options.pinyin, store: store, scoreNeeded: scoreNeeded)
            return AtomMatch(matched: match.0, baseScore: match.1, needleLength: match.2)
        case .kindName:
            if store.kind[i] != UInt8(atom.lower) { return .miss }
            let match = matchNameHot(name, needle: UnsafeBufferPointer(start: atom.bytes, count: atom.length), cs: false, ascii: atom.ascii, id: id, pinyin: options.pinyin, store: store, scoreNeeded: scoreNeeded)
            return AtomMatch(matched: match.0, baseScore: match.1, needleLength: match.2)
        case .path:
            return matchPathHot(atom.components, atom.componentCount, id: id, store: store) ? .hit : .miss
        case .glob:
            func matches(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
                sift_glob_match(atom.bytes, atom.length, bytes.baseAddress, bytes.count, 0) != 0
            }
            if atom.flag {
                buildPath(id, store: store, root: plan.rootBytes, into: &scratch.path)
                if scratch.path.withUnsafeBufferPointer(matches) { return .hit }
                guard !atom.ascii, let root = plan.foldedGlobRoot, scratch.path.contains(where: { $0 >= 128 }) else { return .miss }
                buildFoldedGlobPath(id, store: store, root: root, into: &scratch.path)
                return scratch.path.withUnsafeBufferPointer(matches) ? .hit : .miss
            }
            if matches(name) { return .hit }
            guard !atom.ascii, let folded = unicodeNameKey(id, store: store) else { return .miss }
            return matches(folded) ? .hit : .miss
        case .regex:
            if atom.flag { buildPath(id, store: store, root: plan.rootBytes, into: &scratch.path) }
            if atom.length > 0 {
                let hasPrefix = atom.flag ? scratch.path.withUnsafeBufferPointer { sift_has_prefix($0.baseAddress, $0.count, atom.bytes, atom.length, 1) != 0 } : sift_has_prefix(name.baseAddress, name.count, atom.bytes, atom.length, 1) != 0
                if !hasPrefix { return .miss }
            }
            let value = atom.flag ? String(decoding: scratch.path, as: UTF8.self) : String(decoding: name, as: UTF8.self)
            let regex = plan.regexes[atom.regexIndex]
            let started = DispatchTime.now().uptimeNanoseconds
            var matched = false, stopped = false
            regex.enumerateMatches(in: value, options: [.reportProgress], range: NSRange(value.startIndex..., in: value)) { result, _, stop in
                if isCancelled() || DispatchTime.now().uptimeNanoseconds &- started >= 20_000_000 { stopped = true; stop.pointee = true; return }
                if result != nil { matched = true; stop.pointee = true }
            }
            if stopped || isCancelled() || DispatchTime.now().uptimeNanoseconds &- started >= 20_000_000 { return .abort }
            return matched ? .hit : .miss
        case .ext:
            let key = Classifier.extensionKey(name)
            for j in 0..<atom.extCount { if atom.extKeys![j] == key { return .hit } }
            return .miss
        case .noExtension:
            let dot = name.lastIndex(of: 46)
            return (dot == nil || dot == 0 || dot == name.count - 1) ? .hit : .miss
        case .wholeWord, .wholeName:
            func matches(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
                if atom.tag == .wholeName { return sift_equals(bytes.baseAddress, bytes.count, atom.bytes, atom.length, 0) != 0 }
                return sift_contains_whole_word(bytes.baseAddress, bytes.count, atom.bytes, atom.length, 0) != 0
            }
            let matched = matches(name) || (!atom.ascii && unicodeNameKey(id, store: store).map(matches) == true)
            let base = atom.tag == .wholeName ? 1000 : 700
            return matched ? AtomMatch(matched: true, baseScore: scoreNeeded ? base : 0, needleLength: atom.length) : .miss
        default: return .miss
        }
    }

    // Index builders emit an optional pair of pinyin keys, then an optional
    // Unicode-lowercase name. Qualified matchers must never match the aliases.
    private static func unicodeNameKey(_ id: UInt32, store: IndexStore) -> UnsafeBufferPointer<UInt8>? {
        let first = lowerBound(store.altOwner, store.altCount, id)
        guard first < store.altCount, store.altOwner[first] == id else { return nil }
        let key: Int
        if first + 1 == store.altCount || store.altOwner[first + 1] != id { key = first }
        else {
            guard first + 2 < store.altCount, store.altOwner[first + 2] == id else { return nil }
            key = first + 2
        }
        let start = Int(store.altOff[key])
        return UnsafeBufferPointer(start: store.altNames.advanced(by: start), count: Int(store.altOff[key + 1]) - start)
    }

    // Reuse the per-worker path buffer. Only Unicode-bearing components need an
    // alternative lookup; ordinary ASCII still uses the original C matcher.
    private static func buildFoldedGlobPath(_ id: UInt32, store: IndexStore, root: [UInt8], into out: inout [UInt8]) {
        out.removeAll(keepingCapacity: true)
        var entry = id
        while entry != 0 {
            let name = store.nameBytes(entry)
            let folded = name.contains(where: { $0 >= 128 }) ? unicodeNameKey(entry, store: store) : nil
            out.append(contentsOf: (folded ?? name).reversed()); out.append(47)
            entry = store.parent[Int(entry)]
        }
        if store.rootPath != "/" || id == 0 { out.append(contentsOf: root.reversed()) }
        out.reverse()
    }

    private static func matchNameHot(_ name: UnsafeBufferPointer<UInt8>, needle: UnsafeBufferPointer<UInt8>, cs: Bool, ascii: Bool, id: UInt32, pinyin: Bool, store: IndexStore, scoreNeeded: Bool) -> (Bool, Int, Int) {
        let quality = scoreNeeded ? sift_match_quality(name.baseAddress, name.count, needle.baseAddress, needle.count, cs ? 1 : 0) : (sift_contains(name.baseAddress, name.count, needle.baseAddress, needle.count, cs ? 1 : 0) != 0 ? 1 : 0)
        if quality > 0 { return (true, scoreNeeded ? Int(quality) * 200 + 200 : 0, needle.count) }
        if cs || !name.contains(where: { $0 >= 128 }) { return (false, 0, 0) }
        guard !ascii || pinyin else { return (false, 0, 0) }
        let first = lowerBound(store.altOwner, store.altCount, id)
        let end = lowerBound(store.altOwner, store.altCount, id &+ 1)
        // A Han name stores full pinyin and initials first, then an optional Unicode key.
        // Other names may have a single Unicode key, which is not a pinyin match.
        if ascii && end - first < 2 { return (false, 0, 0) }
        let limit = ascii ? first + 2 : end
        var matched = false
        for key in first..<limit {
            let start = Int(store.altOff[key]), length = Int(store.altOff[key + 1]) - start
            let bytes = store.altNames.advanced(by: start)
            if sift_contains(bytes, length, needle.baseAddress, needle.count, 0) != 0 {
                if !scoreNeeded { return (true, 0, needle.count) }
                if !ascii { return (true, 350, needle.count) }
                if sift_has_prefix(bytes, length, needle.baseAddress, needle.count, 0) != 0 {
                    return (true, 500, needle.count)
                }
                matched = true
            }
        }
        if matched { return (true, 350, needle.count) }
        return (false, 0, 0)
    }

    internal static func pathMatchesByWalking(_ components: [[UInt8]], id: UInt32, in store: IndexStore) -> Bool {
        let plan = SearchPlan()
        return matchPathHot(plan.spans(components), components.count, id: id, store: store)
    }

    private static func matchPathHot(_ components: UnsafePointer<SiftSpan>?, _ count: Int, id: UInt32, store: IndexStore) -> Bool {
        guard let components, count > 0 else { return false }
        if count == 1 {
            var e = id
            while true {
                let name = store.nameBytes(e)
                if sift_contains(name.baseAddress, name.count, components[0].bytes, components[0].count, 0) != 0 { return true }
                if e == 0 { return false }
                e = store.parent[Int(e)]
            }
        }
        var end = id
        while true {
            var e = end, okay = true
            for k in stride(from: count - 1, through: 0, by: -1) {
                let component = components[k]
                if component.count > 0 {
                    let name = store.nameBytes(e)
                    let hit = k == 0 ? sift_has_suffix(name.baseAddress, name.count, component.bytes, component.count, 0) != 0
                        : k == count - 1 ? sift_has_prefix(name.baseAddress, name.count, component.bytes, component.count, 0) != 0
                        : sift_equals(name.baseAddress, name.count, component.bytes, component.count, 0) != 0
                    if !hit { okay = false; break }
                }
                if k > 0 { if e == 0 { okay = false; break }; e = store.parent[Int(e)] }
            }
            if okay { return true }
            if end == 0 { return false }
            end = store.parent[Int(end)]
        }
    }

    private static func buildPath(_ id: UInt32, store: IndexStore, root: [UInt8], into out: inout [UInt8]) {
        if id == 0 { out.removeAll(keepingCapacity: true); out.append(contentsOf: root); return }
        let rootLength = store.rootPath == "/" ? 0 : root.count
        var total = rootLength, e = id
        while e != 0 { total += 1 + Int(store.nameOff[Int(e) + 1] - store.nameOff[Int(e)]); e = store.parent[Int(e)] }
        out.removeAll(keepingCapacity: true)
        out.append(contentsOf: repeatElement(UInt8(0), count: total))
        out.withUnsafeMutableBufferPointer { bytes in
            var cursor = total, current = id
            while current != 0 {
                let name = store.nameBytes(current)
                cursor -= name.count
                if name.count > 0 { bytes.baseAddress!.advanced(by: cursor).update(from: name.baseAddress!, count: name.count) }
                cursor -= 1; bytes[cursor] = 47
                current = store.parent[Int(current)]
            }
            if rootLength > 0 { root.withUnsafeBufferPointer { bytes.baseAddress!.update(from: $0.baseAddress!, count: rootLength) } }
        }
    }

    private static func better(_ a: SiftRanked, _ b: SiftRanked, options: SearchOptions, store: IndexStore) -> Bool {
        switch options.sort {
        case .relevance: return a.score == b.score ? a.id < b.id : a.score > b.score
        case .name:
            let x = store.nameBytes(a.id), y = store.nameBytes(b.id)
            let cmp = sift_name_compare(x.baseAddress, x.count, y.baseAddress, y.count)
            return cmp == 0 ? a.id < b.id : (options.ascending ? cmp < 0 : cmp > 0)
        case .modified:
            let x = store.mtime[Int(a.id)], y = store.mtime[Int(b.id)]
            return x == y ? a.id < b.id : (options.ascending ? x < y : x > y)
        case .size:
            let x = store.size(a.id), y = store.size(b.id)
            return x == y ? a.id < b.id : (options.ascending ? x < y : x > y)
        }
    }

    private struct MergeHead { var block: Int; var position: Int; var entry: SiftRanked }
    private static func mergeTop(_ results: UnsafePointer<ChunkResult>, count: Int, limit: Int = 5000, options: SearchOptions, store: IndexStore) -> [SiftRanked] {
        var heap: [MergeHead] = [], top: [SiftRanked] = []
        heap.reserveCapacity(count); top.reserveCapacity(limit)
        func entry(_ block: Int, _ position: Int) -> SiftRanked {
            let result = results[block]
            return SiftRanked(id: result.items[position], score: result.scores.isEmpty ? 0 : result.scores[position])
        }
        for block in 0..<count where results[block].sortedCount > 0 {
            heap.append(MergeHead(block: block, position: 0, entry: entry(block, 0)))
            var child = heap.count - 1
            while child > 0 {
                let parent = (child - 1) >> 1
                if !better(heap[child].entry, heap[parent].entry, options: options, store: store) { break }
                heap.swapAt(child, parent); child = parent
            }
        }
        while !heap.isEmpty && top.count < limit {
            let head = heap[0]
            top.append(head.entry)
            let next = head.position + 1
            if next < min(limit, results[head.block].sortedCount) {
                heap[0] = MergeHead(block: head.block, position: next, entry: entry(head.block, next))
            } else {
                heap.swapAt(0, heap.count - 1); heap.removeLast()
            }
            var parent = 0
            while parent * 2 + 1 < heap.count {
                var child = parent * 2 + 1
                if child + 1 < heap.count && better(heap[child + 1].entry, heap[child].entry, options: options, store: store) { child += 1 }
                if !better(heap[child].entry, heap[parent].entry, options: options, store: store) { break }
                heap.swapAt(parent, child); parent = child
            }
        }
        return top
    }

    private static func pushTop(_ entry: SiftRanked, limit: Int, heap: inout [SiftRanked], options: SearchOptions, store: IndexStore) {
        if heap.count < limit {
            heap.append(entry); var i = heap.count - 1
            while i > 0 { let parent = (i - 1) >> 1; if !better(heap[parent], heap[i], options: options, store: store) { break }; heap.swapAt(parent, i); i = parent }
        } else if better(entry, heap[0], options: options, store: store) {
            heap[0] = entry; var i = 0
            while i * 2 + 1 < heap.count {
                var child = i * 2 + 1
                if child + 1 < heap.count && better(heap[child], heap[child + 1], options: options, store: store) { child += 1 }
                if !better(heap[i], heap[child], options: options, store: store) { break }
                heap.swapAt(i, child); i = child
            }
        }
    }

    private static func bestK(_ entries: [SiftRanked], count: Int, options: SearchOptions, store: IndexStore, heap: inout [SiftRanked]) {
        heap.removeAll(keepingCapacity: true)
        heap.reserveCapacity(count)
        for entry in entries { pushTop(entry, limit: count, heap: &heap, options: options, store: store) }
        heap.sort { better($0, $1, options: options, store: store) }
    }
}
