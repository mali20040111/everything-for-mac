import AppKit
import Foundation
import MacEverythingCore

enum AppTermTier: Int, Comparable {
    case keywordOrCategory = 1
    case userAlias = 2
    case localizedName = 3

    static func < (lhs: AppTermTier, rhs: AppTermTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct AppSemanticTerm: Equatable {
    let display: String
    let folded: String
    let foldedUTF8: [UInt8]
    let pinyinFull: String
    let pinyinInitials: String
    let tier: AppTermTier
    let isASCII: Bool

    init(display: String, tier: AppTermTier) {
        let clean = display.trimmingCharacters(in: .whitespacesAndNewlines)
        self.display = clean
        let folded = clean.precomposedStringWithCanonicalMapping.lowercased()
        self.folded = folded
        let utf8 = Array(folded.utf8)
        self.foldedUTF8 = utf8
        self.isASCII = utf8.allSatisfy { $0 < 128 }
        self.tier = tier
        if !self.isASCII {
            var full: [UInt8] = []
            var initials: [UInt8] = []
            let ok = utf8.withUnsafeBufferPointer { Pinyin.shared.keys(for: $0, full: &full, initials: &initials) }
            if ok {
                self.pinyinFull = String(decoding: full, as: UTF8.self)
                self.pinyinInitials = String(decoding: initials, as: UTF8.self)
            } else {
                self.pinyinFull = ""
                self.pinyinInitials = ""
            }
        } else {
            self.pinyinFull = ""
            self.pinyinInitials = ""
        }
    }
}

struct AppBundleMetadata: Equatable {
    let bundleID: String?
    let localizedNames: [String]
    let keywords: [String]
    let category: String?
    let docTypeNames: [String]
    let docTypeExtensions: Set<String>
    let urlSchemes: Set<String>
}

/// Lightweight in-memory semantic index for installed `.app` bundles.
/// Combines three layers:
/// 1. Automatic macOS bundle metadata (localized display names, MDItemKeywords, LSApplicationCategoryType,
///    high-signal document types & URL schemes) expanded with a bilingual concept bridge + Pinyin.
/// 2. Curated fallback aliases for popular ecosystem apps whose bundles omit metadata.
/// 3. User-defined custom aliases from `AppAliasStore`.
final class AppSemanticIndex {
    struct AppRecord {
        let sourceID: String
        let sourceVersion: UInt64
        let entryID: UInt32
        let path: String
        let lowerPath: String
        let parentNameLower: String
        let name: String
        let lowerName: String
        let stemLower: String
        let stemPinyinFull: String
        let stemPinyinInitials: String
        let bundleID: String?
        let mtime: UInt32
        let depth: UInt8
        let size: UInt64
        let flags: UInt8
        let terms: [AppSemanticTerm]
    }

    private struct CachedMetadata {
        let mtime: UInt32
        let metadata: AppBundleMetadata
    }

    private struct AppFingerprint: Equatable {
        let sourceID: String
        let entryID: UInt32
        let mtime: UInt32
        let name: String
    }

    private struct SourceAppState: Equatable {
        let storeID: ObjectIdentifier
        let appVersion: UInt64
    }

    private let lock = NSLock()
    private let refreshQueue = DispatchQueue(label: "com.mali.maceverything.appsemantic", qos: .utility)
    private let aliasStore: AppAliasStore
    private var records: [AppRecord] = []
    private var metadataCache: [String: CachedMetadata] = [:]
    private var indexedSourceStates: [String: SourceAppState] = [:]
    private var lastFingerprint: [AppFingerprint] = []
    private var lastAliasRevision: UInt64 = 0
    private var currentAliasRevision: UInt64 = 0
    private var hasBuiltOnce = false
    private var aliasObserver: NSObjectProtocol?
    private let metadataReader: (String) -> AppBundleMetadata

    var onChange: (() -> Void)?

    var isIndexed: Bool {
        lock.lock()
        let ready = hasBuiltOnce
        lock.unlock()
        return ready
    }

    init(aliasStore: AppAliasStore, metadataReader: ((String) -> AppBundleMetadata)? = nil) {
        self.aliasStore = aliasStore
        self.metadataReader = metadataReader ?? Self.readBundleMetadata
        aliasObserver = NotificationCenter.default.addObserver(forName: AppAliasStore.changed, object: aliasStore, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.currentAliasRevision &+= 1
            self.lock.unlock()
            self.rebuildWithCurrentSources()
        }
    }

    deinit {
        if let aliasObserver { NotificationCenter.default.removeObserver(aliasObserver) }
    }

    private var lastSources: [SearchSource] = []

    /// Updates the index asynchronously ONLY when an `.app` entry changed (`appVersion`), store changed, or aliases changed.
    /// Runs in O(1) (~10ns) on non-app filesystem updates — zero background thread wakeups or full-index scans.
    func update(sources: [SearchSource]) {
        var states: [String: SourceAppState] = [:]
        states.reserveCapacity(sources.count)
        for source in sources where source.isOnline {
            let appVer = source.store.read { source.store.appVersion }
            states[source.id] = SourceAppState(storeID: ObjectIdentifier(source.store), appVersion: appVer)
        }
        lock.lock()
        lastSources = sources
        let unchanged = hasBuiltOnce && states == indexedSourceStates && lastAliasRevision == currentAliasRevision
        lock.unlock()
        guard !unchanged else { return }
        refreshQueue.async { [weak self] in
            guard let self else { return }
            self.rebuild(sources: sources)
        }
    }

    /// Synchronous rebuild used in tests or immediate alias updates.
    func rebuildSync(sources: [SearchSource]) {
        lock.lock()
        lastSources = sources
        lock.unlock()
        rebuild(sources: sources)
    }

    private func rebuildWithCurrentSources() {
        lock.lock()
        let sources = lastSources
        lock.unlock()
        guard !sources.isEmpty else { return }
        refreshQueue.async { [weak self] in
            guard let self else { return }
            self.rebuild(sources: sources)
        }
    }

    private func rebuild(sources: [SearchSource]) {
        struct RawApp {
            let sourceID: String
            let sourceVersion: UInt64
            let entryID: UInt32
            let path: String
            let name: String
            let parentName: String
            let mtime: UInt32
            let depth: UInt8
            let size: UInt64
            let flags: UInt8
        }

        var rawApps: [RawApp] = []
        var fingerprint: [AppFingerprint] = []
        var states: [String: SourceAppState] = [:]
        for source in sources where source.isOnline {
            source.store.read {
                let s = source.store
                states[source.id] = SourceAppState(storeID: ObjectIdentifier(s), appVersion: s.appVersion)
                let count = s.count
                for i in 0..<count {
                    guard s.kind[i] == 2 else { continue }
                    let f = s.flags[i]
                    if f & (SiftFlag.deleted | SiftFlag.inPackage | SiftFlag.hidden) != 0 { continue }
                    let id = UInt32(i)
                    let path = s.path(id)
                    if f & SiftFlag.noise != 0 && !Self.isStandardAppLocation(path) { continue }
                    let name = s.name(id)
                    let parentID = s.parent[i]
                    let parentName = parentID == 0 ? "" : s.name(parentID)
                    let mtime = s.mtime[i]
                    fingerprint.append(AppFingerprint(sourceID: source.id, entryID: id, mtime: mtime, name: name))
                    rawApps.append(RawApp(
                        sourceID: source.id,
                        sourceVersion: s.version,
                        entryID: id,
                        path: path,
                        name: name,
                        parentName: parentName,
                        mtime: mtime,
                        depth: s.depth[i],
                        size: s.size(id),
                        flags: f
                    ))
                }
            }
        }

        lock.lock()
        let previousCache = metadataCache
        let previousFingerprint = lastFingerprint
        let previousAliasRev = lastAliasRevision
        let aliasRev = currentAliasRevision
        let wasBuilt = hasBuiltOnce
        // Skip rebuilding and notifying if unrelated files bumped store.version without changing any apps or aliases.
        if wasBuilt && fingerprint == previousFingerprint && aliasRev == previousAliasRev {
            indexedSourceStates = states
            lock.unlock()
            return
        }
        lock.unlock()

        var nextCache: [String: CachedMetadata] = [:]
        nextCache.reserveCapacity(rawApps.count)
        var built: [AppRecord] = []
        built.reserveCapacity(rawApps.count)

        for app in rawApps {
            let meta: AppBundleMetadata
            if let cached = previousCache[app.path], cached.mtime == app.mtime {
                meta = cached.metadata
            } else {
                meta = metadataReader(app.path)
            }
            nextCache[app.path] = CachedMetadata(mtime: app.mtime, metadata: meta)

            let userAliases = aliasStore.aliases(bundleID: meta.bundleID, path: app.path)
            let stem = app.name.lowercased().hasSuffix(".app") ? String(app.name.dropLast(4)) : app.name
            let terms = Self.buildTerms(stem: stem, metadata: meta, userAliases: userAliases)
            guard !terms.isEmpty else { continue }

            let stemLower = stem.precomposedStringWithCanonicalMapping.lowercased()
            var stemPyFull = ""
            var stemPyInit = ""
            let stemUTF8 = Array(stemLower.utf8)
            if stemUTF8.contains(where: { $0 >= 128 }) {
                var full: [UInt8] = [], initials: [UInt8] = []
                if stemUTF8.withUnsafeBufferPointer({ Pinyin.shared.keys(for: $0, full: &full, initials: &initials) }) {
                    stemPyFull = String(decoding: full, as: UTF8.self)
                    stemPyInit = String(decoding: initials, as: UTF8.self)
                }
            }

            built.append(AppRecord(
                sourceID: app.sourceID,
                sourceVersion: app.sourceVersion,
                entryID: app.entryID,
                path: app.path,
                lowerPath: app.path.precomposedStringWithCanonicalMapping.lowercased(),
                parentNameLower: app.parentName.precomposedStringWithCanonicalMapping.lowercased(),
                name: app.name,
                lowerName: app.name.precomposedStringWithCanonicalMapping.lowercased(),
                stemLower: stemLower,
                stemPinyinFull: stemPyFull,
                stemPinyinInitials: stemPyInit,
                bundleID: meta.bundleID,
                mtime: app.mtime,
                depth: app.depth,
                size: app.size,
                flags: app.flags,
                terms: terms
            ))
        }

        lock.lock()
        records = built
        metadataCache = nextCache
        indexedSourceStates = states
        lastFingerprint = fingerprint
        lastAliasRevision = aliasRev
        hasBuiltOnce = true
        lock.unlock()

        if let onChange {
            if Thread.isMainThread { onChange() }
            else { DispatchQueue.main.async(execute: onChange) }
        }
    }

    /// Searches indexed applications against a parsed `Query` and returns scored `SupplementaryHit`s.
    /// Runs synchronously in < 0.1ms (typically 100-400 installed apps).
    func search(_ query: Query, options: SearchOptions, sources: [SearchSource]) -> [SupplementaryHit] {
        guard !query.isEmpty else { return [] }
        if let kind = options.kind, kind != 2 { return [] }
        guard Self.queryMayMatchApps(query) else { return [] }

        lock.lock()
        let snapshot = records
        lock.unlock()
        guard !snapshot.isEmpty else { return [] }

        let sourcesByID = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        let now = UInt32(max(0, Int(Date().timeIntervalSince1970)))
        var hits: [SupplementaryHit] = []

        for record in snapshot {
            guard let source = sourcesByID[record.sourceID], source.isOnline else { continue }
            guard let match = evaluate(query: query, record: record, pinyin: options.pinyin, now: now) else { continue }
            // Validate against live store directly so unrelated FSEvents version bumps never drop valid apps or flicker UI.
            let liveVersion: UInt64? = source.store.read {
                let s = source.store
                let idx = Int(record.entryID)
                guard idx < s.count, s.isLive(record.entryID), s.kind[idx] == 2, s.name(record.entryID) == record.name else { return nil }
                return s.version
            }
            guard let liveVersion else { continue }
            hits.append(SupplementaryHit(
                sourceID: record.sourceID,
                entryID: record.entryID,
                detail: match.detail,
                highlights: match.highlights,
                thumbnail: false,
                sourceVersion: liveVersion,
                relevance: match.score
            ))
        }
        return hits
    }

    // MARK: - Query Evaluation

    private static let appExtensionKey: UInt64 = 0x617070 // "app"

    private static func queryMayMatchApps(_ query: Query) -> Bool {
        var hasPositiveNameLikeClause = false
        for clause in query.clauses {
            if clause.alternatives.count == 1 && !clause.alternatives[0].negated {
                switch clause.alternatives[0].matcher {
                case .foldersOnly, .noExtension:
                    return false
                case .kind(let k) where k != 2:
                    return false
                case .kindName(let k, _) where k != 2:
                    return false
                case .folderName:
                    return false
                case .ext(let keys) where !keys.contains(appExtensionKey):
                    return false
                default:
                    break
                }
            }
            for atom in clause.alternatives where !atom.negated {
                switch atom.matcher {
                case .name, .fileName, .kindName(2, _), .wholeWord, .wholeName:
                    hasPositiveNameLikeClause = true
                default:
                    break
                }
            }
        }
        return hasPositiveNameLikeClause
    }

    private struct EvalMatch {
        let score: Int32
        let detail: String
        let highlights: [NSRange]
    }

    private struct TermMatch {
        let term: AppSemanticTerm
        let quality: Int // 4 = exact, 3 = prefix, 2 = word boundary / pinyin, 1 = substring
        let highlightRanges: [NSRange]
    }

    private func evaluate(query: Query, record: AppRecord, pinyin: Bool, now: UInt32) -> EvalMatch? {
        var bestSemanticMatch: TermMatch?
        var bestSemanticBase = Int32.min
        var semanticMatchedAnyClause = false

        for clause in query.clauses {
            var clauseSatisfied = false
            var clauseBestSemantic: (match: TermMatch, base: Int32)?

            for atom in clause.alternatives {
                let eval = evaluateAtom(atom, record: record, pinyin: pinyin)
                if eval.matched {
                    clauseSatisfied = true
                    if !atom.negated, let sem = eval.semantic {
                        if clauseBestSemantic == nil || sem.base > clauseBestSemantic!.base {
                            clauseBestSemantic = sem
                        }
                    }
                }
            }

            if !clauseSatisfied { return nil }
            if let clauseBestSemantic {
                semanticMatchedAnyClause = true
                if clauseBestSemantic.base > bestSemanticBase {
                    bestSemanticBase = clauseBestSemantic.base
                    bestSemanticMatch = clauseBestSemantic.match
                }
            }
        }

        guard semanticMatchedAnyClause, let best = bestSemanticMatch else { return nil }

        // Compute final relevance score on the exact same scale as CMacEverything's score_meta.
        var score = bestSemanticBase
        if (record.flags & SiftFlag.userArea) != 0 && (record.flags & (SiftFlag.noise | SiftFlag.inPackage | SiftFlag.hidden)) == 0 {
            score += 60
        }
        score += 150 // kind == 2 app bonus
        let age = now > record.mtime ? now - record.mtime : 0
        if age <= 86_400 { score += 60 }
        else if age <= 604_800 { score += 45 }
        else if age <= 2_592_000 { score += 30 }
        else if age <= 31_536_000 { score += 10 }
        score -= Int32(5 * min(Int(record.depth), 16))

        return EvalMatch(score: score, detail: best.term.display, highlights: best.highlightRanges)
    }

    private func evaluateAtom(_ atom: Atom, record: AppRecord, pinyin: Bool) -> (matched: Bool, semantic: (match: TermMatch, base: Int32)?) {
        let positive: Bool
        var semantic: (match: TermMatch, base: Int32)?

        switch atom.matcher {
        case .name(let needle, let cs):
            let q = String(decoding: needle, as: UTF8.self)
            let nameMatched = matchesFilename(q, caseSensitive: cs, record: record, pinyin: pinyin)
            let semMatch = cs ? nil : bestTermMatch(query: q, record: record, pinyin: pinyin, wholeWordOnly: false, wholeNameOnly: false)
            positive = nameMatched || semMatch != nil
            if let semMatch, !nameMatched || semMatch.term.tier == .localizedName || semMatch.term.tier == .userAlias {
                semantic = (semMatch, baseScore(for: semMatch))
            }
        case .fileName(let needle):
            let q = String(decoding: needle, as: UTF8.self)
            let nameMatched = matchesFilename(q, caseSensitive: false, record: record, pinyin: pinyin)
            let semMatch = bestTermMatch(query: q, record: record, pinyin: pinyin, wholeWordOnly: false, wholeNameOnly: false)
            positive = nameMatched || semMatch != nil
            if let semMatch { semantic = (semMatch, baseScore(for: semMatch)) }
        case .kindName(let k, let needle):
            if k != 2 { positive = false }
            else {
                let q = String(decoding: needle, as: UTF8.self)
                let nameMatched = matchesFilename(q, caseSensitive: false, record: record, pinyin: pinyin)
                let semMatch = bestTermMatch(query: q, record: record, pinyin: pinyin, wholeWordOnly: false, wholeNameOnly: false)
                positive = nameMatched || semMatch != nil
                if let semMatch { semantic = (semMatch, baseScore(for: semMatch)) }
            }
        case .wholeWord(let needle):
            let q = String(decoding: needle, as: UTF8.self)
            let nameMatched = matchesWholeWord(q, in: record.stemLower) || matchesWholeWord(q, in: record.lowerName)
            let semMatch = bestTermMatch(query: q, record: record, pinyin: pinyin, wholeWordOnly: true, wholeNameOnly: false)
            positive = nameMatched || semMatch != nil
            if let semMatch { semantic = (semMatch, baseScore(for: semMatch)) }
        case .wholeName(let needle):
            let q = String(decoding: needle, as: UTF8.self)
            let nameMatched = record.lowerName == q || record.stemLower == q
            let semMatch = bestTermMatch(query: q, record: record, pinyin: pinyin, wholeWordOnly: false, wholeNameOnly: true)
            positive = nameMatched || semMatch != nil
            if let semMatch { semantic = (semMatch, baseScore(for: semMatch)) }
        case .kind(let k):
            positive = (k == 2)
        case .filesOnly:
            positive = true
        case .foldersOnly, .folderName, .noExtension:
            positive = false
        case .ext(let keys):
            positive = keys.contains(Self.appExtensionKey)
        case .path(let components):
            positive = matchesPathComponents(components, lowerPath: record.lowerPath)
        case .parent(let needle):
            let q = String(decoding: needle, as: UTF8.self)
            positive = !q.isEmpty && record.parentNameLower.contains(q)
        case .size(let range):
            positive = range.contains(record.size)
        case .modified(let range):
            positive = range.contains(record.mtime)
        case .depth(let range):
            positive = range.contains(record.depth)
        case .nameLength(let range):
            positive = range.contains(record.name.count)
        case .glob(let pattern, let onPath):
            let pat = String(decoding: pattern, as: UTF8.self)
            positive = Self.globMatch(pattern: pat, text: onPath ? record.lowerPath : record.lowerName)
        case .regex(let regex, let onPath):
            let target = onPath ? record.path : record.name
            let range = NSRange(location: 0, length: target.utf16.count)
            positive = regex.firstMatch(in: target, range: range) != nil
        }

        if atom.negated {
            return (!positive, nil)
        }
        return (positive, semantic)
    }

    private func matchesFilename(_ query: String, caseSensitive: Bool, record: AppRecord, pinyin: Bool) -> Bool {
        guard !query.isEmpty else { return false }
        if caseSensitive { return record.name.contains(query) }
        if record.lowerName.contains(query) { return true }
        if pinyin, !record.stemPinyinFull.isEmpty, query.utf8.allSatisfy({ $0 < 128 }) {
            if record.stemPinyinFull.contains(query) || record.stemPinyinInitials.contains(query) {
                return true
            }
        }
        return false
    }

    private func matchesPathComponents(_ components: [[UInt8]], lowerPath: String) -> Bool {
        let nonEmpty = components.filter { !$0.isEmpty }.map { String(decoding: $0, as: UTF8.self) }
        guard !nonEmpty.isEmpty else { return true }
        var searchStart = lowerPath.startIndex
        for comp in nonEmpty {
            guard let range = lowerPath.range(of: comp, range: searchStart..<lowerPath.endIndex) else { return false }
            searchStart = range.upperBound
        }
        return true
    }

    private func matchesWholeWord(_ needle: String, in text: String) -> Bool {
        guard !needle.isEmpty else { return false }
        var start = text.startIndex
        while let range = text.range(of: needle, range: start..<text.endIndex) {
            let leftOK = range.lowerBound == text.startIndex || Self.isWordSeparator(text[text.index(before: range.lowerBound)])
            let rightOK = range.upperBound == text.endIndex || Self.isWordSeparator(text[range.upperBound])
            if leftOK && rightOK { return true }
            start = range.upperBound
        }
        return false
    }

    private func bestTermMatch(query rawQuery: String, record: AppRecord, pinyin: Bool, wholeWordOnly: Bool, wholeNameOnly: Bool) -> TermMatch? {
        let query = rawQuery.precomposedStringWithCanonicalMapping.lowercased()
        guard !query.isEmpty else { return nil }
        let queryUTF8 = Array(query.utf8)
        let queryIsASCII = queryUTF8.allSatisfy { $0 < 128 }
        // Avoid noisy matches on single ASCII characters like "a" or "t".
        if queryIsASCII && queryUTF8.count < 2 { return nil }

        var best: TermMatch?
        var bestRank = Int.min

        for term in record.terms {
            guard let match = matchTerm(term, query: query, queryIsASCII: queryIsASCII, pinyin: pinyin, wholeWordOnly: wholeWordOnly, wholeNameOnly: wholeNameOnly) else { continue }
            let rank = Int(baseScore(for: match))
            if rank > bestRank {
                bestRank = rank
                best = match
            }
        }
        return best
    }

    private func matchTerm(_ term: AppSemanticTerm, query: String, queryIsASCII: Bool, pinyin: Bool, wholeWordOnly: Bool, wholeNameOnly: Bool) -> TermMatch? {
        if term.folded == query {
            return TermMatch(term: term, quality: 4, highlightRanges: [NSRange(location: 0, length: term.display.utf16.count)])
        }
        if wholeNameOnly {
            if pinyin && queryIsASCII && !term.pinyinFull.isEmpty && (term.pinyinFull == query || term.pinyinInitials == query) {
                return TermMatch(term: term, quality: 3, highlightRanges: [NSRange(location: 0, length: term.display.utf16.count)])
            }
            return nil
        }
        if wholeWordOnly {
            if matchesWholeWord(query, in: term.folded) {
                let ranges = highlightRanges(query: query, in: term.display)
                return TermMatch(term: term, quality: 3, highlightRanges: ranges)
            }
            return nil
        }

        // Direct text match (prefix, word-boundary, or substring).
        if let range = term.folded.range(of: query) {
            if range.lowerBound == term.folded.startIndex {
                let highlights = highlightRanges(query: query, in: term.display)
                return TermMatch(term: term, quality: 3, highlightRanges: highlights)
            }
            let prev = term.folded[term.folded.index(before: range.lowerBound)]
            if Self.isWordSeparator(prev) {
                let highlights = highlightRanges(query: query, in: term.display)
                return TermMatch(term: term, quality: 2, highlightRanges: highlights)
            }
            // Allow substring matches for non-ASCII (Chinese) or longer localized/user aliases;
            // keep short ASCII keyword/category terms strict to prefix/word-boundary to prevent noise.
            if !queryIsASCII || (query.count >= 4 && term.tier >= .userAlias) {
                let highlights = highlightRanges(query: query, in: term.display)
                return TermMatch(term: term, quality: 1, highlightRanges: highlights)
            }
        }

        // Pinyin match for non-ASCII terms (e.g., "zd" or "zhongduan" -> "终端").
        if pinyin && queryIsASCII && !term.pinyinFull.isEmpty {
            if term.pinyinFull == query || term.pinyinInitials == query {
                return TermMatch(term: term, quality: 3, highlightRanges: [NSRange(location: 0, length: term.display.utf16.count)])
            }
            if term.pinyinFull.hasPrefix(query) || term.pinyinInitials.hasPrefix(query) {
                return TermMatch(term: term, quality: 2, highlightRanges: [NSRange(location: 0, length: term.display.utf16.count)])
            }
        }

        return nil
    }

    private func baseScore(for match: TermMatch) -> Int32 {
        let base: Int32
        switch match.term.tier {
        case .localizedName:
            switch match.quality {
            case 4: base = 1000
            case 3: base = 760
            case 2: base = 650
            default: base = 500
            }
        case .userAlias:
            switch match.quality {
            case 4: base = 960
            case 3: base = 740
            case 2: base = 640
            default: base = 520
            }
        case .keywordOrCategory:
            switch match.quality {
            case 4: base = 840
            case 3: base = 680
            case 2: base = 560
            default: base = 440
            }
        }
        return base
    }

    private func highlightRanges(query: String, in display: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let ns = display as NSString
        var ranges: [NSRange] = []
        var location = 0
        while location < ns.length {
            let found = ns.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: location, length: ns.length - location))
            if found.location == NSNotFound || found.length == 0 { break }
            ranges.append(found)
            location = NSMaxRange(found)
        }
        return ranges
    }

    private static func isWordSeparator(_ ch: Character) -> Bool {
        ch == " " || ch == "-" || ch == "_" || ch == "." || ch == "/" || ch == "(" || ch == ")" || ch == "·"
    }

    private static func globMatch(pattern: String, text: String) -> Bool {
        let p = Array(pattern), s = Array(text)
        var pi = 0, si = 0, star = -1, match = 0
        while si < s.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == s[si]) { pi += 1; si += 1 }
            else if pi < p.count && p[pi] == "*" { star = pi; match = si; pi += 1 }
            else if star != -1 { pi = star + 1; match += 1; si = match }
            else { return false }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    static func isStandardAppLocation(_ path: String) -> Bool {
        path.hasPrefix("/Applications/")
            || path.hasPrefix("/System/Applications/")
            || path.hasPrefix("/System/Library/CoreServices/Applications/")
            || path.hasPrefix("/System/Volumes/Preboot/Cryptexes/App/System/Applications/")
    }

    // MARK: - Layer 1 + Layer 2 + Layer 3 Term Construction

    static func buildTerms(stem: String, metadata: AppBundleMetadata, userAliases: [String]) -> [AppSemanticTerm] {
        let stemFolded = stem.precomposedStringWithCanonicalMapping.lowercased()
        var bestByFolded: [String: AppSemanticTerm] = [:]

        func insert(_ raw: String, tier: AppTermTier, skipIfMatchesStem: Bool = true) {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.count <= 48 else { return }
            let folded = clean.precomposedStringWithCanonicalMapping.lowercased()
            if skipIfMatchesStem && folded == stemFolded { return }
            if tier == .keywordOrCategory && stopWords.contains(folded) { return }
            if let existing = bestByFolded[folded], existing.tier >= tier { return }
            bestByFolded[folded] = AppSemanticTerm(display: clean, tier: tier)
        }

        // Layer 1A: Localized display names (highest priority).
        for loc in metadata.localizedNames {
            let clean = loc.hasSuffix(".app") ? String(loc.dropLast(4)) : loc
            insert(clean, tier: .localizedName, skipIfMatchesStem: true)
            expandConcepts(from: clean).forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Layer 3: User-defined custom aliases.
        for alias in userAliases {
            insert(alias, tier: .userAlias, skipIfMatchesStem: false)
        }

        // Layer 1B: MDItemKeywords from Info.plist / InfoPlist.strings.
        for kw in metadata.keywords {
            insert(kw, tier: .keywordOrCategory)
            expandConcepts(from: kw).forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Layer 1C: High-signal LSApplicationCategoryType.
        if let category = metadata.category?.lowercased() {
            if let mapped = categoryAliases[category] {
                mapped.forEach { insert($0, tier: .keywordOrCategory) }
            } else if category.hasPrefix("public.app-category.") && category.contains("games") {
                ["游戏", "game"].forEach { insert($0, tier: .keywordOrCategory) }
            }
        }

        // Layer 1D: High-signal document types & URL schemes (strictly gated to prevent false positives).
        let lowerDocNames = metadata.docTypeNames.map { $0.lowercased() }
        let exts = metadata.docTypeExtensions
        let schemes = metadata.urlSchemes
        let lowerCategory = metadata.category?.lowercased() ?? ""
        let isCloudDrive = metadata.bundleID?.lowercased().contains("netdisk") == true
            || metadata.bundleID?.lowercased().contains("drive") == true

        // Dedicated terminal emulators (e.g. Ghostty, Terminal, iTerm2).
        // Deliberately excludes code editors (VS Code, Xcode) that edit `.sh` shell scripts
        // and proxy clients (Shadowrocket) that register the `ssh://` URL scheme.
        let isTerminalByMeta = lowerDocNames.contains(where: { $0.contains("terminal") }) && metadata.docTypeNames.count <= 10
        if isTerminalByMeta {
            ["终端", "terminal", "命令行"].forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Web browsers (declare http + https URL schemes AND handle HTML documents).
        if schemes.contains("http") && schemes.contains("https")
            && (exts.contains("html") || exts.contains("htm") || lowerDocNames.contains(where: { $0.contains("html") })) {
            ["浏览器", "browser", "网页"].forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Mail clients.
        if schemes.contains("mailto") {
            ["邮件", "邮箱", "mail", "email"].forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Archive utilities (support >= 3 dedicated archive formats and declare archive document types).
        let strictArchiveExts: Set<String> = ["7z", "rar", "tar", "gz", "bz2", "xz", "tgz", "lzma", "zst"]
        if exts.intersection(strictArchiveExts).count >= 3
            && lowerDocNames.contains(where: { $0.contains("archive") || $0.contains("归档") || $0.contains("压缩") }) {
            ["压缩", "解压", "归档", "archive"].forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Dedicated video players (support >= 3 video formats and not a generic cloud drive).
        let videoExts: Set<String> = ["mkv", "mp4", "mov", "avi", "flv", "rmvb", "webm", "wmv", "m4v"]
        if !isCloudDrive && exts.intersection(videoExts).count >= 3 {
            ["视频", "播放器", "video", "player"].forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Dedicated audio / music players.
        let audioExts: Set<String> = ["mp3", "flac", "aac", "wav", "m4a", "ogg", "ape", "alac", "opus"]
        if !isCloudDrive && exts.intersection(audioExts).count >= 3 && exts.intersection(videoExts).count < 3 {
            ["音乐", "音频", "播放器", "music", "audio"].forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Dedicated Markdown editors/notes (exclude developer IDEs like PyCharm/Xcode).
        if lowerCategory != "public.app-category.developer-tools"
            && (exts.contains("md") || exts.contains("markdown") || lowerDocNames.contains(where: { $0.contains("markdown") }))
            && metadata.docTypeNames.count <= 10 && exts.count <= 20 {
            ["markdown", "笔记", "编辑器"].forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Dedicated PDF readers/editors (exclude cloud drives).
        if !isCloudDrive && exts.contains("pdf") && metadata.docTypeNames.count <= 5 {
            ["pdf", "阅读器", "文档"].forEach { insert($0, tier: .keywordOrCategory) }
        }

        // Layer 2: Curated ecosystem fallback table for popular apps that omit metadata.
        if let bundleID = metadata.bundleID?.lowercased() {
            if let aliases = exactBundleAliases[bundleID] {
                aliases.forEach { insert($0, tier: .keywordOrCategory) }
            }
            for (prefix, aliases) in prefixBundleAliases where bundleID.hasPrefix(prefix) {
                aliases.forEach { insert($0, tier: .keywordOrCategory) }
            }
        }
        if let stemAliases = fallbackStemAliases[stemFolded] {
            stemAliases.forEach { insert($0, tier: .keywordOrCategory) }
        }

        return Array(bestByFolded.values).sorted { $0.tier > $1.tier }
    }

    // MARK: - Bundle Metadata Extraction

    static func readBundleMetadata(atPath path: String) -> AppBundleMetadata {
        let appURL = URL(fileURLWithPath: path)
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        var info: [String: Any] = [:]
        if let data = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            info = plist
        }

        let bundleID = (info["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = (info["LSApplicationCategoryType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        var localizedNames: [String] = []
        var seenLoc: Set<String> = []
        func addLoc(_ value: String?) {
            guard let value else { return }
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let stripped = clean.hasSuffix(".app") ? String(clean.dropLast(4)) : clean
            if seenLoc.insert(stripped.lowercased()).inserted { localizedNames.append(stripped) }
        }

        // System localized display name (respects macOS localization & InfoPlist.strings).
        addLoc(FileManager.default.displayName(atPath: path))
        addLoc(info["CFBundleDisplayName"] as? String)
        addLoc(info["CFBundleName"] as? String)

        var keywords: [String] = []
        var seenKW: Set<String> = []
        func addKeywords(_ raw: Any?) {
            if let str = raw as? String {
                for part in str.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" || $0 == "、" }) {
                    let clean = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty && seenKW.insert(clean.lowercased()).inserted {
                        keywords.append(clean)
                    }
                }
            } else if let list = raw as? [String] {
                for item in list { addKeywords(item) }
            }
        }

        addKeywords(info["MDItemKeywords"])

        // Read localized InfoPlist.strings directly (fast, no Spotlight dependency) for zh-Hans, zh_CN, en, Base.
        let resourcesURL = appURL.appendingPathComponent("Contents/Resources")
        for lproj in ["zh-Hans.lproj", "zh_CN.lproj", "zh-Hant.lproj", "en.lproj", "Base.lproj"] {
            let stringsURL = resourcesURL.appendingPathComponent(lproj).appendingPathComponent("InfoPlist.strings")
            guard let data = try? Data(contentsOf: stringsURL),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            addLoc(dict["CFBundleDisplayName"] as? String)
            addLoc(dict["CFBundleName"] as? String)
            addKeywords(dict["MDItemKeywords"])
        }

        var docTypeNames: [String] = []
        var docTypeExtensions: Set<String> = []
        if let docTypes = info["CFBundleDocumentTypes"] as? [[String: Any]] {
            for doc in docTypes {
                if let name = doc["CFBundleTypeName"] as? String, !name.isEmpty {
                    docTypeNames.append(name)
                }
                if let exts = doc["CFBundleTypeExtensions"] as? [String] {
                    for ext in exts where !ext.isEmpty && ext != "*" {
                        docTypeExtensions.insert(ext.lowercased())
                    }
                }
            }
        }

        var urlSchemes: Set<String> = []
        if let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]] {
            for entry in urlTypes {
                if let schemes = entry["CFBundleURLSchemes"] as? [String] {
                    for scheme in schemes where !scheme.isEmpty {
                        urlSchemes.insert(scheme.lowercased())
                    }
                }
            }
        }

        return AppBundleMetadata(
            bundleID: bundleID?.isEmpty == true ? nil : bundleID,
            localizedNames: localizedNames,
            keywords: keywords,
            category: category?.isEmpty == true ? nil : category,
            docTypeNames: docTypeNames,
            docTypeExtensions: docTypeExtensions,
            urlSchemes: urlSchemes
        )
    }

    // MARK: - Static Concept & Ecosystem Dictionaries

    private static let stopWords: Set<String> = [
        "app", "application", "mac", "macos", "osx", "file", "files", "tool", "tools", "utility", "utilities",
        "software", "client", "desktop", "pro", "lite", "mini", "free", "open", "source",
        "应用", "软件", "文件", "工具", "客户端", "桌面"
    ]

    private static let categoryAliases: [String: [String]] = [
        "public.app-category.music": ["音乐", "music", "听歌", "音频"],
        "public.app-category.video": ["视频", "video", "播放器"],
        "public.app-category.photography": ["照片", "图片", "摄影", "photo", "image"],
        "public.app-category.graphics-design": ["设计", "画图", "绘图", "design"],
        "public.app-category.social-networking": ["社交", "聊天", "通讯", "chat"],
        "public.app-category.finance": ["财务", "记账", "金融", "finance"],
        "public.app-category.weather": ["天气", "weather"],
        "public.app-category.news": ["新闻", "资讯", "news"],
        "public.app-category.books": ["阅读", "电子书", "读书", "books"],
        "public.app-category.education": ["学习", "教育", "education"],
        "public.app-category.healthcare-fitness": ["健康", "运动", "fitness", "health"],
        "public.app-category.medical": ["医疗", "健康", "medical"],
        "public.app-category.developer-tools": ["开发", "developer"]
    ]

    private static func expandConcepts(from text: String) -> [String] {
        let lower = text.precomposedStringWithCanonicalMapping.lowercased()
        var result: [String] = []
        for (trigger, expansions) in conceptBridge {
            if lower == trigger || lower.contains(trigger) {
                result.append(contentsOf: expansions)
            }
        }
        return result
    }

    private static let conceptBridge: [(String, [String])] = [
        ("terminal", ["终端", "命令行", "terminal"]),
        ("console", ["终端", "命令行"]),
        ("终端", ["terminal", "命令行"]),
        ("music", ["音乐", "听歌"]),
        ("音乐", ["music", "听歌", "播放器"]),
        ("video", ["视频", "播放器"]),
        ("视频", ["video", "播放器"]),
        ("browser", ["浏览器"]),
        ("浏览器", ["browser"]),
        ("archive", ["压缩", "解压"]),
        ("compress", ["压缩", "解压"]),
        ("decompress", ["解压", "压缩"]),
        ("压缩", ["解压", "archive"]),
        ("解压", ["压缩", "archive"]),
        ("markdown", ["笔记", "编辑器"]),
        ("screenshot", ["截图"]),
        ("截图", ["screenshot"]),
        ("clipboard", ["剪贴板"]),
        ("剪贴板", ["clipboard", "剪切板"]),
        ("translator", ["翻译"]),
        ("translation", ["翻译"]),
        ("翻译", ["translate", "词典"]),
        ("dictionary", ["词典", "翻译"]),
        ("词典", ["dictionary", "翻译"]),
        ("calculator", ["计算器"]),
        ("计算器", ["calculator"]),
        ("calendar", ["日历"]),
        ("日历", ["calendar"]),
        ("mail", ["邮件", "邮箱"]),
        ("邮件", ["mail", "邮箱"]),
        ("settings", ["设置", "偏好设置"]),
        ("系统设置", ["settings", "偏好设置", "设置"]),
        ("password", ["密码"]),
        ("密码", ["password"]),
        ("download", ["下载", "下载器"]),
        ("下载", ["download"])
    ]

    /// Curated fallback map for popular apps that do not declare useful `MDItemKeywords` in their Info.plist.
    private static let exactBundleAliases: [String: [String]] = [
        // Terminals
        "com.apple.terminal": ["终端", "terminal", "命令行", "shell"],
        "com.mitchellh.ghostty": ["终端", "terminal", "命令行", "shell"],
        "com.googlecode.iterm2": ["终端", "terminal", "命令行", "shell"],
        "dev.warp.warp-stable": ["终端", "terminal", "命令行"],
        "net.kovidgoyal.kitty": ["终端", "terminal", "命令行"],
        "com.github.wez.wezterm": ["终端", "terminal", "命令行"],
        "org.alacritty": ["终端", "terminal", "命令行"],
        "co.zeit.hyper": ["终端", "terminal", "命令行"],
        "org.tabby": ["终端", "terminal", "命令行"],

        // Music & Audio
        "com.apple.music": ["音乐", "苹果音乐", "apple music", "听歌", "播放器"],
        "com.netease.163music": ["网易云音乐", "网易云", "音乐", "听歌", "music"],
        "com.tencent.qqmusicmac": ["qq音乐", "音乐", "听歌", "music"],
        "com.spotify.client": ["音乐", "听歌", "spotify", "music"],
        "com.apple.podcasts": ["播客", "音频", "podcasts"],
        "com.kugou.mac": ["酷狗音乐", "音乐", "听歌"],
        "com.kuwo.mac": ["酷我音乐", "音乐", "听歌"],
        "com.luna.music": ["汽水音乐", "音乐", "听歌"],
        "com.cidercollective.cider": ["音乐", "apple music", "听歌"],
        "com.qier222.yesplaymusic": ["网易云", "音乐", "听歌"],

        // Video & Media Players
        "com.colliderli.iina": ["视频", "播放器", "电影", "video", "player"],
        "org.videolan.vlc": ["视频", "播放器", "音乐", "video", "player"],
        "com.apple.quicktimeplayerx": ["视频", "播放器", "录屏", "quicktime"],
        "com.firecore.infuse": ["视频", "播放器", "电影"],
        "com.bilibili.bilibili": ["哔哩哔哩", "b站", "视频", "bilibili"],
        "com.example.kazumi": ["番剧", "动漫", "视频", "播放器", "追番"],

        // Browsers
        "com.apple.safari": ["浏览器", "网页", "browser"],
        "com.google.chrome": ["浏览器", "谷歌浏览器", "chrome", "browser"],
        "company.thebrowser.browser": ["浏览器", "arc", "browser"],
        "com.microsoft.edgemac": ["浏览器", "edge", "browser"],
        "org.mozilla.firefox": ["浏览器", "火狐", "firefox", "browser"],
        "com.brave.browser": ["浏览器", "brave", "browser"],
        "app.zen-browser.zen": ["浏览器", "zen", "browser"],
        "com.kagi.kagimacos": ["浏览器", "orion", "browser"],

        // Clipboard Managers
        "org.p0deje.maccy": ["剪贴板", "剪切板", "粘贴板", "clipboard"],
        "com.wiheads.paste": ["剪贴板", "剪切板", "clipboard"],
        "com.wiheads.paste-setapp": ["剪贴板", "剪切板", "clipboard"],
        "com.fiplab.copyclip": ["剪贴板", "剪切板", "clipboard"],
        "app.pastenow.pastenow": ["剪贴板", "剪切板", "clipboard"],

        // Screenshot & Screen Recording
        "com.depthpicture.pixpin": ["截图", "贴图", "录屏", "ocr", "screenshot"],
        "com.levichen.snipaste": ["截图", "贴图", "screenshot"],
        "cc.ffitch.shottr": ["截图", "贴图", "screenshot"],
        "pl.maketheweb.cleanshotx": ["截图", "录屏", "screenshot"],
        "com.screenkite.mac": ["录屏", "截图", "视频", "screen recording"],
        "com.timpler.screenstudio": ["录屏", "视频", "screen recording"],
        "com.obsproject.obs-studio": ["录屏", "直播", "录像", "obs"],

        // Proxy & Network
        "io.github.clash-verge-rev.clash-verge-rev": ["代理", "梯子", "网络", "proxy", "vpn", "clash"],
        "2dust.v2rayn": ["代理", "梯子", "网络", "proxy", "vpn"],
        "com.west2online.clashx": ["代理", "梯子", "网络", "proxy", "vpn"],
        "com.nssurge.surge-mac": ["代理", "网络", "proxy", "vpn"],
        "com.liguangming.shadowrocket": ["小火箭", "代理", "梯子", "proxy", "vpn"],
        "org.openvpn.client.app": ["vpn", "代理", "网络"],
        "io.tailscale.ipn.macos": ["vpn", "组网", "内网穿透", "远程"],

        // Chat, Messaging & Meetings
        "com.tencent.xinwechat": ["微信", "聊天", "通讯", "chat"],
        "com.tencent.qq": ["qq", "聊天", "通讯", "chat"],
        "ru.keepcoder.telegram": ["电报", "纸飞机", "聊天", "telegram", "chat"],
        "com.hnc.discord": ["聊天", "语音", "社区", "discord"],
        "com.tinyspeck.slackmacgap": ["聊天", "办公", "slack"],
        "com.electron.lark": ["飞书", "办公", "聊天", "会议"],
        "com.alibaba.dingtalkmac": ["钉钉", "办公", "聊天", "会议"],
        "com.tencent.weworkmac": ["企业微信", "办公", "聊天"],
        "com.tencent.meeting": ["腾讯会议", "会议", "视频会议", "meeting"],
        "us.zoom.xos": ["会议", "视频会议", "zoom", "meeting"],
        "com.apple.mobilesms": ["信息", "短信", "imessage"],
        "com.apple.facetime": ["视频通话", "通话", "会议"],

        // Editors & IDEs
        "com.microsoft.vscode": ["编辑器", "代码", "开发", "vscode", "editor", "ide"],
        "com.todesktop.230313mzl4w4u92": ["编辑器", "代码", "ai编程", "cursor", "ide"],
        "dev.zed.zed": ["编辑器", "代码", "editor"],
        "com.sublimetext.4": ["编辑器", "文本", "代码", "editor"],
        "com.coteditor.coteditor": ["编辑器", "文本", "纯文本", "editor"],
        "com.apple.dt.xcode": ["开发", "ide", "编辑器"],
        "com.jetbrains.intellij": ["开发", "ide", "java", "编辑器"],
        "com.jetbrains.pycharm": ["开发", "ide", "python", "编辑器"],
        "com.jetbrains.webstorm": ["开发", "ide", "前端", "编辑器"],
        "com.jetbrains.goland": ["开发", "ide", "go", "编辑器"],
        "com.jetbrains.clion": ["开发", "ide", "c++", "编辑器"],
        "com.jetbrains.toolbox": ["开发", "ide", "jetbrains"],

        // AI Assistants
        "com.openai.chat": ["ai", "大模型", "聊天", "助手", "gpt"],
        "com.anthropic.claudefordesktop": ["ai", "大模型", "聊天", "助手"],
        "com.bytedance.doubao": ["豆包", "ai", "大模型", "聊天", "助手"],
        "com.electron.ollama": ["ai", "大模型", "本地模型", "llm"],

        // Cloud Storage & Downloads
        "com.baidu.baidunetdisk-mac": ["百度网盘", "网盘", "云盘", "下载"],
        "com.alicloud.smartdrive": ["阿里云盘", "网盘", "云盘"],
        "com.google.drivefs": ["谷歌云盘", "网盘", "云盘"],
        "com.microsoft.onedrive": ["网盘", "云盘"],
        "com.getdropbox.dropbox": ["网盘", "云盘"],
        "com.abdownloadmanager.abdownloadmanager": ["下载", "下载器", "download"],

        // Notes, Office, PDF & Research
        "notion.id": ["笔记", "文档", "知识库", "notes"],
        "md.obsidian": ["笔记", "双链笔记", "markdown", "知识库"],
        "abnerworks.typora": ["markdown", "笔记", "编辑器", "文档"],
        "com.kingsoft.wpsoffice.mac": ["wps", "办公", "文档", "表格", "演示", "pdf", "office"],
        "com.microsoft.word": ["文档", "办公", "word", "office"],
        "com.microsoft.excel": ["表格", "办公", "excel", "office"],
        "com.microsoft.powerpoint": ["演示", "幻灯片", "ppt", "办公", "office"],
        "com.apple.iwork.pages": ["文档", "办公", "pages"],
        "com.apple.iwork.numbers": ["表格", "办公", "numbers"],
        "com.apple.iwork.keynote": ["演示", "幻灯片", "ppt", "keynote"],
        "com.apple.notes": ["备忘录", "笔记", "notes"],
        "com.pdfeditor.pdfeditormac": ["pdf", "阅读器", "pdf编辑", "文档"],
        "cn.scholaread.pc": ["论文", "文献", "学术", "pdf", "阅读器", "靠岸学术"],
        "org.zotero.zotero": ["文献", "论文", "学术", "参考文献", "管理"],
        "com.jgraph.drawio.desktop": ["流程图", "画图", "架构图", "思维导图", "图表"],

        // System, Archive, Remote, Utilities
        "com.aone.keka": ["压缩", "解压", "归档", "archive"],
        "cx.c3.theunarchiver": ["解压", "压缩", "归档"],
        "com.apple.systempreferences": ["系统设置", "设置", "偏好设置", "settings"],
        "com.apple.activitymonitor": ["活动监视器", "任务管理器", "进程", "监控"],
        "com.apple.diskutility": ["磁盘工具", "硬盘", "格式化"],
        "com.apple.keychainaccess": ["钥匙串", "密码", "证书"],
        "com.apple.preview": ["预览", "pdf", "图片", "查看"],
        "com.apple.calculator": ["计算器", "算术", "calculator"],
        "com.apple.ical": ["日历", "日程", "calendar"],
        "com.apple.dictionary": ["词典", "翻译", "字典"],
        "com.apple.mail": ["邮件", "邮箱", "mail"],
        "com.apple.photos": ["照片", "相册", "图片", "photos"],
        "com.apple.appstore": ["应用商店", "商店", "下载"],
        "com.tencent.lemon": ["清理", "卸载", "垃圾清理", "柠檬清理", "系统清理"],
        "com.macpaw.cleanmymac4": ["清理", "卸载", "垃圾清理"],
        "net.freemacsoft.appcleaner": ["卸载", "清理"],
        "org.blenderfoundation.blender": ["3d", "建模", "渲染", "动画"],
        "com.netease.uuremote": ["远程", "远控", "远程桌面", "remote"],
        "com.youqu.todesk.mac": ["远程", "远控", "远程桌面", "remote"]
    ]

    private static let prefixBundleAliases: [(String, [String])] = [
        ("com.netease.163music", ["网易云音乐", "网易云", "音乐", "听歌"]),
        ("com.tencent.qqmusic", ["qq音乐", "音乐", "听歌"]),
        ("com.bilibili.", ["哔哩哔哩", "b站", "视频"]),
        ("tv.danmaku.", ["哔哩哔哩", "b站", "视频"]),
        ("com.jetbrains.", ["开发", "ide", "编辑器"]),
        ("com.google.antigravity", ["编辑器", "ai编程", "ide", "开发"]),
        ("com.deepseek.", ["ai", "大模型", "助手"]),
        ("com.bytedance.doubao", ["豆包", "ai", "大模型", "助手"])
    ]

    private static let fallbackStemAliases: [String: [String]] = [
        "ghostty": ["终端", "terminal", "命令行"],
        "iterm": ["终端", "terminal", "命令行"],
        "warp": ["终端", "terminal", "命令行"],
        "wezterm": ["终端", "terminal", "命令行"],
        "kitty": ["终端", "terminal", "命令行"],
        "alacritty": ["终端", "terminal", "命令行"],
        "neteasemusic": ["网易云音乐", "网易云", "音乐", "听歌"],
        "qqmusic": ["qq音乐", "音乐", "听歌"],
        "spotify": ["音乐", "听歌"],
        "maccy": ["剪贴板", "剪切板", "clipboard"],
        "pixpin": ["截图", "贴图", "录屏"],
        "snipaste": ["截图", "贴图"],
        "clash verge": ["代理", "梯子", "proxy", "vpn"],
        "v2rayn": ["代理", "梯子", "proxy", "vpn"],
        "shadowrocket": ["小火箭", "代理", "梯子", "proxy", "vpn"],
        "doubao": ["豆包", "ai", "大模型", "助手"],
        "antigravity": ["编辑器", "ai编程", "ide", "开发"],
        "deepseek harness": ["ai", "大模型", "助手"],
        "abdownloadmanager": ["下载", "下载器"],
        "uuremote": ["远程", "远控", "远程桌面"],
        "tencent lemon": ["清理", "卸载", "柠檬清理"],
        "tencentmeeting": ["腾讯会议", "会议"],
        "wpsoffice": ["wps", "办公", "文档", "表格", "演示", "pdf"],
        "豆包浏览器": ["浏览器", "豆包", "browser"],
        "哔哩哔哩": ["b站", "视频", "bilibili"],
        "kazumi": ["番剧", "动漫", "视频", "播放器"],
        "homebrew": ["包管理", "软件安装", "brew"]
    ]
}
