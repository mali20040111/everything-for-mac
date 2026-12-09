import Foundation
import CMacEverything

public struct SearchSource {
    public let id: String, displayName: String, isOnline: Bool, store: IndexStore
    private let explainPath: ((String) -> CoverageExplanation)?
    public init(id: String, displayName: String, isOnline: Bool, store: IndexStore, explainPath: ((String) -> CoverageExplanation)? = nil) {
        self.id = id; self.displayName = displayName; self.isOnline = isOnline; self.store = store
        self.explainPath = explainPath
    }
    // Cold inspection only; the provider uses the same configuration as its index.
    public func explain(path: String) -> CoverageExplanation? {
        let path = path.precomposedStringWithCanonicalMapping
        let root = store.rootPath.precomposedStringWithCanonicalMapping
        guard path == root || path.hasPrefix(root == "/" ? "/" : root + "/") else { return nil }
        if let explainPath { return explainPath(path) }
        return store.read { store.containsPath(path) } ? .indexed : nil
    }
}

public struct SearchHit {
    public let sourceIndex: Int, entryID: UInt32, reason: String?
    public init(sourceIndex: Int, entryID: UInt32, reason: String? = nil) {
        self.sourceIndex = sourceIndex; self.entryID = entryID; self.reason = reason
    }
}

public final class MultiSearchResult {
    public let sources: [SearchSource], results: [SearchResult], items: [SearchHit], scores: [Int32]
    public let total: Int, sortedCount: Int, elapsedMs: Double, query: Query, createdAt: Date
    internal init(sources: [SearchSource], results: [SearchResult], items: [SearchHit], scores: [Int32] = [], sortedCount: Int, elapsedMs: Double, query: Query, total: Int? = nil) {
        self.sources = sources; self.results = results; self.items = items; self.scores = scores
        self.total = total ?? results.reduce(0) { $0 + $1.total }; self.sortedCount = sortedCount
        self.elapsedMs = elapsedMs; self.query = query; createdAt = Date()
    }
}

public enum MultiSearcher {
    public static func search(_ query: Query, options: SearchOptions = SearchOptions(), in sources: [SearchSource], previous: MultiSearchResult? = nil, caches: [String: SearchCache] = [:], isCancelled: () -> Bool = { false }) -> MultiSearchResult? {
        let began = CFAbsoluteTimeGetCurrent()
        if isCancelled() { return nil }
        let slots = UnsafeMutablePointer<SearchResult?>.allocate(capacity: max(1, sources.count))
        slots.initialize(repeating: nil, count: max(1, sources.count))
        defer { slots.deinitialize(count: max(1, sources.count)); slots.deallocate() }
        func searchSource(_ i: Int) {
            let source = sources[i]
            if isCancelled() { return }
            if let cached = caches[source.id]?.lookup(query: query, options: options, store: source.store) { slots[i] = cached; return }
            let old = previous.flatMap { result -> SearchResult? in
                guard let position = result.sources.firstIndex(where: { $0.id == source.id && $0.store === source.store }) else { return nil }
                return result.results[position]
            }
            slots[i] = Searcher.search(query, options: options, in: source.store, previous: old, isCancelled: isCancelled)
            if let result = slots[i] { caches[source.id]?.insert(result) }
        }
        if sources.count == 1 { searchSource(0) }
        else { DispatchQueue.concurrentPerform(iterations: sources.count, execute: searchSource) }
        if isCancelled() || sources.indices.contains(where: { slots[$0] == nil }) { return nil }
        let results = sources.indices.map { slots[$0]! }
        // Lock once per source for the merge; no names or paths are materialized.
        let stores = sources.map(\.store)
        func mergeLocked(_ i: Int) -> MultiSearchResult? {
            if i < stores.count { return stores[i].read { mergeLocked(i + 1) } }
            guard !isCancelled(), results.indices.allSatisfy({ results[$0].storeVersion == stores[$0].version }) else { return nil }
            let total = results.reduce(0) { $0 + $1.total }
            if total == 0 {
                return MultiSearchResult(sources: sources, results: results, items: [], scores: [], sortedCount: 0, elapsedMs: (CFAbsoluteTimeGetCurrent() - began) * 1000, query: query, total: 0)
            }
            let limit = query.isEmpty ? (options.kind == 2 ? total : min(200, total)) : (total > 200_000 ? min(5000, total) : total)
            let outCapacity = query.isEmpty ? limit : total
            let trackScores = !query.isEmpty && options.sort == .relevance && results.allSatisfy { $0.scores.count >= $0.sortedCount }
            var consumed = [Int](repeating: 0, count: results.count)
            var sortedCount = 0
            var aborted = false
            var mergedScores: [Int32] = []
            if trackScores { mergedScores = [Int32](repeating: 0, count: limit) }
            let items = Array<SearchHit>(unsafeUninitializedCapacity: outCapacity) { out, initialized in
                let base = out.baseAddress!
                var cursor = 0
                if trackScores {
                    mergedScores.withUnsafeMutableBufferPointer { scoreOut in
                        let sOut = scoreOut.baseAddress
                        let active = results.indices.filter { results[$0].sortedCount > 0 }
                        if active.count == 1 {
                            let s = active[0], n = min(limit, results[s].sortedCount)
                            results[s].items.withUnsafeBufferPointer { src in
                                results[s].scores.withUnsafeBufferPointer { sc in
                                    for p in 0..<n {
                                        base.advanced(by: cursor).initialize(to: SearchHit(sourceIndex: s, entryID: src[p]))
                                        sOut?[cursor] = sc[p]; cursor += 1
                                    }
                                }
                            }
                            consumed[s] = n
                        } else if active.count > 1 && active.count <= 8 {
                            let res = Self.mergeActiveRelevance(active: active, results: results, limit: limit, base: base, sOut: sOut, consumed: &consumed, isCancelled: isCancelled)
                            cursor = res.cursor; aborted = res.aborted
                            if aborted { initialized = cursor; return }
                        }
                    }
                    if aborted { initialized = cursor; return }
                }
                if cursor == 0 && limit > 0 {
                    struct Head { var source: Int, position: Int }
                    func better(_ a: Head, _ b: Head) -> Bool {
                        let x = results[a.source].items[a.position], y = results[b.source].items[b.position]
                        let lhs = stores[a.source], rhs = stores[b.source]
                        let effectiveSort = (query.isEmpty && options.sort == .relevance) ? SortKey.modified : options.sort
                        let effectiveAscending = (query.isEmpty && options.sort == .relevance) ? false : options.ascending
                        switch effectiveSort {
                        case .relevance:
                            let xs = results[a.source].scores[a.position], ys = results[b.source].scores[b.position]
                            if xs != ys { return xs > ys }
                        case .name:
                            let xn = lhs.nameBytes(x), yn = rhs.nameBytes(y)
                            let cmp = sift_name_compare(xn.baseAddress, xn.count, yn.baseAddress, yn.count)
                            if cmp != 0 { return effectiveAscending ? cmp < 0 : cmp > 0 }
                        case .modified:
                            let xs = lhs.mtime[Int(x)], ys = rhs.mtime[Int(y)]
                            if xs != ys { return effectiveAscending ? xs < ys : xs > ys }
                        case .size:
                            let xs = lhs.size(x), ys = rhs.size(y)
                            if xs != ys { return effectiveAscending ? xs < ys : xs > ys }
                        }
                        return a.source == b.source ? x < y : a.source < b.source
                    }
                    var heap: [Head] = []
                    for source in results.indices where results[source].sortedCount > 0 {
                        heap.append(Head(source: source, position: 0))
                        var child = heap.count - 1
                        while child > 0 {
                            let parent = (child - 1) >> 1
                            if !better(heap[child], heap[parent]) { break }
                            heap.swapAt(child, parent); child = parent
                        }
                    }
                    while !heap.isEmpty && cursor < limit {
                        if cursor & 4095 == 0 && isCancelled() { aborted = true; initialized = cursor; return }
                        let head = heap[0], next = head.position + 1
                        base.advanced(by: cursor).initialize(to: SearchHit(sourceIndex: head.source, entryID: results[head.source].items[head.position]))
                        if trackScores { mergedScores[cursor] = results[head.source].scores[head.position] }
                        cursor += 1
                        consumed[head.source] = next
                        if next < results[head.source].sortedCount { heap[0] = Head(source: head.source, position: next) }
                        else { heap.swapAt(0, heap.count - 1); heap.removeLast() }
                        var parent = 0
                        while parent * 2 + 1 < heap.count {
                            var child = parent * 2 + 1
                            if child + 1 < heap.count && better(heap[child + 1], heap[child]) { child += 1 }
                            if !better(heap[child], heap[parent]) { break }
                            heap.swapAt(child, parent); parent = child
                        }
                    }
                }
                sortedCount = cursor
                if !query.isEmpty {
                    let tailTotal = outCapacity - cursor
                    if tailTotal >= 32_768 {
                        struct TailSlice { let source: Int; let srcStart: Int; let dstStart: Int; let count: Int }
                        var slices: [TailSlice] = []
                        let chunkSize = 65_536
                        var dst = cursor
                        for source in results.indices {
                            var p = consumed[source]
                            let end = results[source].items.count
                            while p < end {
                                let n = min(chunkSize, end - p)
                                slices.append(TailSlice(source: source, srcStart: p, dstStart: dst, count: n))
                                p += n; dst += n
                            }
                        }
                        DispatchQueue.concurrentPerform(iterations: slices.count) { idx in
                            let slice = slices[idx]
                            let srcIdx = slice.source, dstBase = base.advanced(by: slice.dstStart)
                            results[srcIdx].items.withUnsafeBufferPointer { src in
                                let sPtr = src.baseAddress!.advanced(by: slice.srcStart)
                                for k in 0..<slice.count {
                                    dstBase.advanced(by: k).initialize(to: SearchHit(sourceIndex: srcIdx, entryID: sPtr[k]))
                                }
                            }
                        }
                        cursor = dst
                    } else {
                        for source in results.indices {
                            let start = consumed[source], end = results[source].items.count
                            if start >= end { continue }
                            results[source].items.withUnsafeBufferPointer { src in
                                for p in start..<end {
                                    if p & 65535 == 0 && isCancelled() { aborted = true; initialized = cursor; return }
                                    base.advanced(by: cursor).initialize(to: SearchHit(sourceIndex: source, entryID: src[p])); cursor += 1
                                }
                            }
                        }
                    }
                }
                initialized = cursor
            }
            if aborted { return nil }
            if trackScores && mergedScores.count > sortedCount { mergedScores.removeLast(mergedScores.count - sortedCount) }
            return MultiSearchResult(sources: sources, results: results, items: items, scores: mergedScores, sortedCount: sortedCount, elapsedMs: (CFAbsoluteTimeGetCurrent() - began) * 1000, query: query, total: query.isEmpty ? items.count : nil)
        }
        return mergeLocked(0)
    }

    private static func mergeActiveRelevance(
        active initialActive: [Int],
        results: [SearchResult],
        limit: Int,
        base: UnsafeMutablePointer<SearchHit>,
        sOut: UnsafeMutablePointer<Int32>?,
        consumed: inout [Int],
        isCancelled: () -> Bool
    ) -> (cursor: Int, aborted: Bool) {
        var itemPtrs: [UnsafePointer<UInt32>] = []
        var scorePtrs: [UnsafePointer<Int32>] = []
        itemPtrs.reserveCapacity(initialActive.count)
        scorePtrs.reserveCapacity(initialActive.count)
        func runMerge(_ idx: Int, _ ip: inout [UnsafePointer<UInt32>], _ sp: inout [UnsafePointer<Int32>], _ consumed: inout [Int]) -> (Int, Bool) {
            if idx < initialActive.count {
                let s = initialActive[idx]
                return results[s].items.withUnsafeBufferPointer { iBuf in
                    results[s].scores.withUnsafeBufferPointer { sBuf in
                        ip.append(iBuf.baseAddress!)
                        sp.append(sBuf.baseAddress!)
                        return runMerge(idx + 1, &ip, &sp, &consumed)
                    }
                }
            }
            var active = initialActive
            var pos = [Int](repeating: 0, count: active.count)
            var ends = active.map { results[$0].sortedCount }
            var iPtrs = ip, sPtrs = sp
            var cursor = 0
            while cursor < limit && !active.isEmpty {
                if cursor & 16383 == 0 && isCancelled() { return (cursor, true) }
                let count = active.count
                if count == 1 {
                    let s = active[0], start = pos[0], n = min(limit - cursor, ends[0] - start)
                    let src = iPtrs[0], sc = sPtrs[0]
                    for p in start..<(start + n) {
                        base.advanced(by: cursor).initialize(to: SearchHit(sourceIndex: s, entryID: src[p]))
                        sOut?[cursor] = sc[p]; cursor += 1
                    }
                    consumed[s] = start + n
                    break
                }
                var bestIdx = 0, bestScore = sPtrs[0][pos[0]]
                var secondScore = Int32.min
                for k in 1..<count {
                    let sc = sPtrs[k][pos[k]]
                    if sc > bestScore { secondScore = bestScore; bestScore = sc; bestIdx = k }
                    else if sc > secondScore { secondScore = sc }
                }
                let s = active[bestIdx], src = iPtrs[bestIdx], sc = sPtrs[bestIdx]
                let end = ends[bestIdx]
                var p = pos[bestIdx]
                let strict = bestIdx > 0
                repeat {
                    base.advanced(by: cursor).initialize(to: SearchHit(sourceIndex: s, entryID: src[p]))
                    sOut?[cursor] = sc[p]; cursor += 1; p += 1
                    if p >= end || cursor >= limit { break }
                    let nextScore = sc[p]
                    if strict ? (nextScore <= secondScore) : (nextScore < secondScore) { break }
                } while true
                consumed[s] = p
                if p < end { pos[bestIdx] = p }
                else {
                    active.remove(at: bestIdx); pos.remove(at: bestIdx); ends.remove(at: bestIdx)
                    iPtrs.remove(at: bestIdx); sPtrs.remove(at: bestIdx)
                }
            }
            return (cursor, false)
        }
        return runMerge(0, &itemPtrs, &scorePtrs, &consumed)
    }
}
