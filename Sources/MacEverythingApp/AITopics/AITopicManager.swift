import AppKit
import Combine
import MacEverythingCore
import SQLite3

/// Separate serial connections let reads continue while the importer commits individual topics.
final class AITopicManager: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var liveSync: Bool
    @Published private(set) var includeArchived: Bool
    @Published private(set) var enabledProviders: Set<AITopicProvider>
    @Published private(set) var installedProviders: Set<AITopicProvider>
    @Published private(set) var providerSummaries: [AITopicProvider: (count: Int, latestModified: Double)] = [:]
    @Published private(set) var indexing = false
    @Published private(set) var failed = false
    @Published private(set) var count = 0
    @Published private(set) var diskBytes: Int64 = 0
    var onChange: (() -> Void)?
    var onStatusChange: (() -> Void)?
    var onAvailabilityChange: (() -> Void)?
    var isEnabled: Bool { locked { enabledFlag && !selectedProviders.isEmpty } }
    var installedProvidersSnapshot: Set<AITopicProvider> { locked { installedProvidersStore } }
    /// Only providers detected on this machine (or with existing cached topics) should be displayed.
    var visibleProviders: [AITopicProvider] {
        AITopicProvider.allCases.filter { provider in
            installedProviders.contains(provider) || (providerSummaries[provider]?.count ?? 0) > 0
        }
    }
    private let defaults: UserDefaults
    private let detectProviders: () -> Set<AITopicProvider>
    let url: URL
    private let locations: AITopicLocations
    private let writerQueue = DispatchQueue(label: "com.mali.maceverything.topics.import", qos: .utility)
    private let readerQueue = DispatchQueue(label: "com.mali.maceverything.topics.search", qos: .userInitiated)
    private let eventQueue = DispatchQueue(label: "com.mali.maceverything.topics.events", qos: .utility)
    private let lock = NSLock()
    private var enabledFlag = true
    private var liveSyncFlag = true
    private var installedProvidersStore = Set<AITopicProvider>()
    private var selectedProviders = Set(AITopicProvider.allCases)
    private var showArchived = false
    private var lifecycle = 0, queryGeneration = 0
    private var active = false, suspended = false
    private var writer: AITopicIndex?, reader: AITopicIndex?
    private var importer: AITopicIndexer?
    private var importerLifecycle: Int?
    private var initialImportPending = Set<AITopicProvider>()
    private var syncQueue = AITopicSyncQueue()
    private var failedProviders = Set<AITopicProvider>()
    private var watcher: FSWatcher?
    private var databaseWatchers: [AITopicProvider: AITopicFileWatcher] = [:]
    private var canonicalRoots: [AITopicProvider: [String]] = [:]
    private var timer: Timer?
    private var pending: DispatchWorkItem?
    private var running = false, started = false, visible = false
    private var lastProgress = Date.distantPast
    #if DEBUG
    private(set) var snapshot = false
    #endif
    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Everything/ai-topics/index.sqlite")
    private static func providerPreferenceKey(_ provider: AITopicProvider) -> String { "aiTopicsProvider.\(provider.rawValue).enabled" }
    init(defaults: UserDefaults = .standard, url: URL? = nil, locations: AITopicLocations = .local,
         detectProviders: @escaping () -> Set<AITopicProvider> = { AITopicInstallation.installed() }) {
        self.defaults = defaults; self.locations = locations
        self.detectProviders = detectProviders
        self.url = url ?? Self.defaultURL
        let initialEnabled = defaults.object(forKey: "aiTopicsEnabled") as? Bool ?? true
        enabled = initialEnabled; enabledFlag = initialEnabled
        let initialLiveSync = defaults.object(forKey: "aiTopicsLiveSync") as? Bool ?? true
        liveSync = initialLiveSync; liveSyncFlag = initialLiveSync
        let archived = defaults.bool(forKey: "aiTopicsIncludeArchived")
        includeArchived = archived; showArchived = archived
        let installed = detectProviders()
        installedProviders = installed; installedProvidersStore = installed
        let storedProviders = Set(AITopicProvider.allCases.filter { defaults.object(forKey: Self.providerPreferenceKey($0)) as? Bool ?? installed.contains($0) })
        enabledProviders = storedProviders; selectedProviders = storedProviders
    }
    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }
    private var activeProviders: Set<AITopicProvider> { locked { selectedProviders } }
    func isProviderEnabled(_ provider: AITopicProvider) -> Bool { locked { selectedProviders.contains(provider) } }
    func start() { guard !started else { return }; started = true; if !refreshProviderAvailability() { enabledChanged() } }
    @discardableResult func refreshProviderAvailability() -> Bool {
        let installed = detectProviders()
        locked { installedProvidersStore = installed }
        if installedProviders != installed { installedProviders = installed }
        let updated = Set(AITopicProvider.allCases.filter { defaults.object(forKey: Self.providerPreferenceKey($0)) as? Bool ?? installed.contains($0) })
        guard locked({ selectedProviders != updated }) else { return false }
        locked { selectedProviders = updated }
        enabledProviders = updated
        enabledChanged(); refreshCount()
        return true
    }
    private func stopWatchers() {
        watcher?.stop(); watcher = nil
        for fileWatcher in databaseWatchers.values { fileWatcher.stop() }
        databaseWatchers.removeAll()
    }
    private func releaseConnections() {
        // Drain connections on their owner queues, without blocking the main thread.
        writerQueue.async { [self] in importer = nil; importerLifecycle = nil; initialImportPending.removeAll(); writer = nil }
        readerQueue.async { [self] in reader = nil }
    }
    func stop() {
        started = false; pending?.cancel(); pending = nil; timer?.invalidate(); timer = nil
        stopWatchers()
        locked { active = false; lifecycle += 1; queryGeneration += 1 }
        releaseConnections()
    }
    deinit { stopWatchers(); timer?.invalidate() }
    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        locked { enabledFlag = value }
        enabled = value; defaults.set(value, forKey: "aiTopicsEnabled"); enabledChanged()
    }
    func setLiveSync(_ value: Bool) {
        guard liveSync != value else { return }
        locked { liveSyncFlag = value }
        liveSync = value; defaults.set(value, forKey: "aiTopicsLiveSync")
        if value {
            enabledChanged()
        } else {
            locked { lifecycle += 1 }
            pending?.cancel(); pending = nil; timer?.invalidate(); timer = nil
            stopWatchers()
            syncQueue = AITopicSyncQueue()
            if indexing { indexing = false; onStatusChange?() }
        }
    }
    func syncNow() {
        requestRefresh(immediate: true)
    }
    func setIncludeArchived(_ value: Bool) {
        guard includeArchived != value else { return }
        includeArchived = value
        defaults.set(value, forKey: "aiTopicsIncludeArchived")
        locked { showArchived = value; lifecycle += 1; queryGeneration += 1 }
        refreshCount()
        onChange?()
    }
    func setProviderEnabled(_ provider: AITopicProvider, enabled value: Bool) {
        // An explicit selection overrides future automatic detection, even if the switch was already off.
        defaults.set(value, forKey: Self.providerPreferenceKey(provider))
        let updated = locked { () -> Set<AITopicProvider>? in
            guard selectedProviders.contains(provider) != value else { return nil }
            if value { selectedProviders.insert(provider) } else { selectedProviders.remove(provider) }
            return selectedProviders
        }
        guard let updated else { return }
        enabledProviders = updated
        enabledChanged()
        refreshCount()
    }
    private func enabledChanged() {
        let providers = activeProviders
        let usable = started && isEnabled && !providers.isEmpty
        locked { active = usable; lifecycle += 1; queryGeneration += 1 }
        #if DEBUG
        if snapshot { onAvailabilityChange?(); return }
        #endif
        pending?.cancel(); pending = nil; timer?.invalidate(); timer = nil
        stopWatchers()
        syncQueue = AITopicSyncQueue(); failedProviders.removeAll()
        onAvailabilityChange?()
        guard usable else {
            if indexing { indexing = false }
            if failed { failed = false }
            releaseConnections()
            onChange?(); return
        }
        guard locked({ liveSyncFlag }) else {
            refreshCount()
            return
        }
        // Pre-canonicalize static provider roots once instead of syscalling on every FSEvent.
        canonicalRoots = [
            .antigravity: [Self.canonicalPath(locations.antigravity.path)],
            .harness: [Self.canonicalPath(locations.harness.path)],
            .workbuddy: locations.workbuddyRoots.map { Self.canonicalPath($0.path) },
            .claude: [Self.canonicalPath(locations.claude.path), Self.canonicalPath(locations.claudeDesktop.path)],
            .codex: [Self.canonicalPath(locations.codex.path)],
            .cursor: [Self.canonicalPath(locations.cursor.appendingPathComponent("User/globalStorage").path)],
            .opencode: [Self.canonicalPath(locations.opencode.path)]
        ]
        // Enabled installations may create their data directory after Everything starts.
        var roots: [String] = []
        if providers.contains(.codex) { roots.append(locations.codex.path) }
        if providers.contains(.claude) { roots.append(contentsOf: [locations.claude.path, locations.claudeDesktop.path]) }
        if providers.contains(.workbuddy) { roots.append(contentsOf: locations.workbuddyRoots.map(\.path)) }
        if providers.contains(.antigravity) { roots.append(locations.antigravity.path) }
        if providers.contains(.harness) { roots.append(locations.harness.path) }
        if providers.contains(.cursor) { roots.append(locations.cursor.appendingPathComponent("User/globalStorage").path) }
        if providers.contains(.opencode) { roots.append(locations.opencode.path) }
        roots = roots.map { path in
            var url = URL(fileURLWithPath: path)
            while !FileManager.default.fileExists(atPath: url.path) && url.path != "/" { url.deleteLastPathComponent() }
            return url.path
        }
        let capturedRoots = canonicalRoots
        watcher = FSWatcher(paths: Array(Set(roots)), sinceWhen: FSWatcher.currentEventId(), latency: 0.15, queue: eventQueue) { [weak self] changes, rescan in
            guard let self else { return }
            let changed: Set<AITopicProvider>
            if rescan {
                changed = providers
            } else {
                let canonicalChanges = changes.map { Self.canonicalPath($0.path) }
                changed = Set(providers.filter { provider in
                    let pRoots = capturedRoots[provider] ?? []
                    return canonicalChanges.contains { Self.affectsTopics($0, provider: provider, roots: pRoots) }
                })
            }
            guard !changed.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                self?.requestRefresh(providers: changed)
            }
        }
        _ = watcher?.start()
        if providers.contains(.codex) {
            databaseWatchers[.codex] = AITopicFileWatcher(directories: [locations.codex.path], files: codexDatabaseFiles(), queue: eventQueue) { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.requestRefresh(providers: [.codex]) }
            }
        }
        if providers.contains(.workbuddy) {
            let dirs = locations.workbuddyRoots.map(\.path)
            let files = locations.workbuddyRoots.flatMap { root in
                [root.appendingPathComponent("workbuddy.db").path, root.appendingPathComponent("workbuddy.db-wal").path]
            }
            databaseWatchers[.workbuddy] = AITopicFileWatcher(
                directories: dirs,
                files: files,
                queue: eventQueue
            ) { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.requestRefresh(providers: [.workbuddy]) }
            }
        }
        if providers.contains(.cursor) {
            let dir = locations.cursor.appendingPathComponent("User/globalStorage")
            let db = dir.appendingPathComponent("state.vscdb")
            databaseWatchers[.cursor] = AITopicFileWatcher(directories: [dir.path], files: [db.path, db.path + "-wal"], queue: eventQueue) { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.requestRefresh(providers: [.cursor]) }
            }
        }
        if providers.contains(.opencode) {
            let db = locations.opencode.appendingPathComponent("opencode.db")
            databaseWatchers[.opencode] = AITopicFileWatcher(directories: [locations.opencode.path], files: [db.path, db.path + "-wal"], queue: eventQueue) { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.requestRefresh(providers: [.opencode]) }
            }
        }
        let pollTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in self?.requestRefresh() }
        pollTimer.tolerance = 15.0
        timer = pollTimer
        requestRefresh(immediate: true)
    }
    func visibilityChanged(_ value: Bool) {
        visible = value
        if value { refreshProviderAvailability() }
        if value { locked { suspended = false } }
        if value { if locked({ liveSyncFlag }) { requestRefresh(immediate: true) } }
        else { locked { queryGeneration += 1 } }
    }
    func backgroundIndexingChanged(_ busy: Bool) {
        let changed = locked { let old = suspended; suspended = busy && !visible; return old != suspended }
        if changed && !busy && locked({ liveSyncFlag }) { requestRefresh() }
    }
    private static func affectsTopics(_ path: String, provider: AITopicProvider, roots: [String]) -> Bool {
        guard let root = roots.first else { return false }
        // Never trigger on SQLite shared-memory (-shm) files touched by our own read-only queries.
        if path.hasSuffix("-shm") { return false }
        switch provider {
        case .antigravity:
            return path == root || path == root + "/brain"
                || (path.hasPrefix(root + "/brain/") && path.hasSuffix("/transcript.jsonl"))
                || path == root + "/annotations" || (path.hasPrefix(root + "/annotations/") && path.hasSuffix(".pbtxt"))
                || path == root + "/conversation_summaries.db" || path == root + "/conversation_summaries.db-wal"
        case .harness:
            return path == root || path.hasPrefix(root + "/sessions/") || path == root + "/sessions"
                || path.hasPrefix(root + "/storages/session_projcache/")
        case .workbuddy:
            return roots.contains { root in
                let projects = root + "/projects"
                if path.hasPrefix(projects + "/") {
                    return Self.isWorkBuddyProjectEvent(path.dropFirst(projects.count + 1))
                }
                return path == root || path == projects || path == root + "/storage"
                    || path == root + "/storage/skeleton" || path == root + "/storage/skeleton/account-snapshot.json"
                    || path == root + "/workbuddy.db" || path == root + "/workbuddy.db-wal"
            }
        case .claude:
            let desktop = roots.count > 1 ? roots[1] : ""
            return path == root || (!desktop.isEmpty && (path == desktop || path.hasPrefix(desktop + "/")))
                || path == root + "/projects" || path.hasPrefix(root + "/projects/")
        case .codex:
            if path == root { return true }
            guard path.hasPrefix(root + "/") else { return false }
            let relative = String(path.dropFirst(root.count + 1))
            let isCodexDB = (relative.hasPrefix("state_") || relative.hasPrefix("thread_history_"))
                && (relative.hasSuffix(".sqlite") || relative.hasSuffix(".sqlite-wal"))
            return isCodexDB || relative.hasPrefix("sessions/") || relative.hasPrefix("archived_sessions/") || relative == "sessions" || relative == "archived_sessions"
        case .cursor:
            return path == root || path == root + "/state.vscdb" || path == root + "/state.vscdb-wal"
        case .opencode:
            return path == root || path == root + "/opencode.db" || path == root + "/opencode.db-wal"
                || path == root + "/storage" || path.hasPrefix(root + "/storage/")
        }
    }
    /// Each project directory can be created, moved, removed or reported coarsely.
    /// Only its direct transcript/alias/Quick Ask files are inputs; nested runs are not.
    static func isWorkBuddyProjectEvent(_ relativePath: Substring) -> Bool {
        guard let slash = relativePath.firstIndex(of: "/") else { return true }
        let file = relativePath[relativePath.index(after: slash)...]
        if file.isEmpty { return true }
        return !file.contains("/") && (file.hasSuffix(".jsonl") || file.hasSuffix(".quickask") || file.hasSuffix(".acp-session.json"))
    }
    private static func canonicalPath(_ path: String) -> String {
        var existing = URL(fileURLWithPath: path), suffix: [String] = []
        // Resolving a deleted path itself leaves /private aliases unresolved on macOS.
        while !FileManager.default.fileExists(atPath: existing.path) && existing.path != "/" {
            suffix.append(existing.lastPathComponent); existing.deleteLastPathComponent()
        }
        return suffix.reversed().reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.path
    }
    private func codexDatabaseFiles() -> [String] {
        let children = (try? FileManager.default.contentsOfDirectory(at: locations.codex, includingPropertiesForKeys: nil)) ?? []
        var paths: [String] = []
        for url in children where (url.lastPathComponent.hasPrefix("state_") || url.lastPathComponent.hasPrefix("thread_history_")) && url.pathExtension == "sqlite" {
            paths.append(url.path); paths.append(url.path + "-wal")
        }
        return paths
    }
    func requestRefresh(immediate: Bool = false, providers: Set<AITopicProvider>? = nil) {
        #if DEBUG
        if snapshot { return }
        #endif
        guard started && isEnabled else { return }
        let selected = activeProviders
        let requested = (providers ?? selected).intersection(selected)
        guard !requested.isEmpty else { return }
        if !databaseWatchers.isEmpty {
            let watchers = databaseWatchers
            eventQueue.async { [weak self] in
                guard let self else { return }
                for (provider, fileWatcher) in watchers where requested.contains(provider) {
                    if provider == .codex { fileWatcher.rescan(directories: [self.locations.codex.path], files: self.codexDatabaseFiles()) }
                    else { fileWatcher.rescan() }
                }
            }
        }
        syncQueue.enqueue(requested)
        scheduleRefresh(immediate: immediate)
    }
    private func scheduleRefresh(immediate: Bool) {
        guard !running, !syncQueue.isEmpty else { return }
        // Anchor the debounce to the first event, so a streaming source cannot postpone it forever.
        if pending != nil && !immediate { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }; pending = work
        let delay: TimeInterval = immediate ? 0 : (visible ? 0.25 : 1.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func refresh() {
        pending = nil
        guard !running, started, isEnabled, !locked({ suspended }) else { return }
        let (token, capturedProviders) = locked { (lifecycle, selectedProviders) }
        guard let job = syncQueue.next() else { return }
        running = true
        let startedIndexing = !indexing
        indexing = true
        if startedIndexing { onStatusChange?() }
        // Normal source writes enqueue another pass; only lifecycle changes cancel committed progress.
        let cancelled = { [weak self] in
            guard let self else { return true }
            return self.locked { !self.active || self.lifecycle != token || self.suspended }
        }
        writerQueue.async { [weak self] in
            guard let self else { return }
            // Serial dispatch jobs can use different OS threads; thread CPU baselines stay local.
            let budget = AITopicWorkBudget()
            let initialVersion = self.writer?.mutationVersion ?? 0
            var lastNotifiedVersion = initialVersion
            var failures = Set<AITopicProvider>(), successes = Set<AITopicProvider>()
            var interrupted = false, complete = false
            do {
                guard !cancelled() else { throw CancellationError() }
                if self.writer == nil {
                    try FileManager.default.createDirectory(at: self.url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    let index = try AITopicIndex(url: self.url, cacheBudgetBytes: 0)
                    self.writer = index
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: self.url.path)
                }
                if self.importerLifecycle != token {
                    self.importer = AITopicIndexer(index: self.writer!, locations: self.locations)
                    self.importerLifecycle = token
                    self.initialImportPending = capturedProviders
                }
                let checkpoint = {
                    if cancelled() { throw CancellationError() }
                    budget.checkpoint(isCancelled: cancelled)
                    if cancelled() { throw CancellationError() }
                }
                self.writer!.workCheckpoint = checkpoint
                defer { self.writer?.workCheckpoint = nil }
                let progress = {
                    let current = self.writer?.mutationVersion ?? initialVersion
                    if current != lastNotifiedVersion, Date().timeIntervalSince(self.lastProgress) > 0.5 {
                        lastNotifiedVersion = current
                        self.lastProgress = Date()
                        DispatchQueue.main.async { [weak self = self] in
                            guard let self, self.locked({ self.lifecycle == token }) else { return }; self.onChange?()
                        }
                    }
                }
                // Publish visibility for every dirty source before spending time on any history.
                // Skip the metadata-only pre-pass for an external provider whose full pass runs immediately below.
                for provider in AITopicProvider.allCases where job.metadata.contains(provider) {
                    if provider == job.history && AITopicIndexer.isExternalProvider(provider) {
                        self.importer!.stageExternalProvider(provider)
                        continue
                    }
                    do { try self.importer!.refreshMetadata(providers: [provider], isCancelled: cancelled, progress: progress) }
                    catch is CancellationError { throw CancellationError() }
                    catch { failures.insert(provider); Self.reportFailure(error, provider: provider, stage: "metadata") }
                }
                let began = ProcessInfo.processInfo.systemUptime
                do {
                    complete = try self.importer!.refreshHistory(provider: job.history, isCancelled: cancelled,
                        shouldYield: { ProcessInfo.processInfo.systemUptime - began >= 0.5 },
                        yieldHistoricalWork: { budget.checkpoint(isCancelled: cancelled) }, progress: progress)
                    if complete && !failures.contains(job.history) { successes.insert(job.history) }
                } catch is CancellationError { throw CancellationError() }
                catch { failures.insert(job.history); complete = true; Self.reportFailure(error, provider: job.history, stage: "history") }
                if cancelled() { throw CancellationError() }
                if complete && !failures.contains(job.history) {
                    self.initialImportPending.remove(job.history)
                    if self.initialImportPending.isEmpty { try self.writer?.finishInitialImport() }
                }
                try self.writer?.checkpoint()
            } catch is CancellationError { interrupted = true }
            catch { failures.insert(job.history); complete = true; Self.reportFailure(error, provider: job.history, stage: "writer") }
            let dataChanged = (self.writer?.mutationVersion ?? initialVersion) != lastNotifiedVersion
            let includeArchived = self.locked { self.showArchived }
            let summaries = (try? self.writer?.providerSummaries(providers: capturedProviders, includeArchived: includeArchived)) ?? [:]
            let total = summaries.values.reduce(0) { $0 + $1.count }
            let size = ["", "-wal"].reduce(Int64(0)) { total, suffix in
                total + ((try? FileManager.default.attributesOfItem(atPath: self.url.path + suffix)[.size] as? NSNumber)?.int64Value ?? 0)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.running = false
                guard self.locked({ self.lifecycle == token }) else { if self.isEnabled && self.started { self.scheduleRefresh(immediate: true) }; return }
                if interrupted { self.syncQueue.enqueue(job.metadata) }
                if interrupted || !complete { self.syncQueue.resume(job.history) }
                if complete { self.syncQueue.complete(job.history) }
                self.failedProviders.subtract(successes); self.failedProviders.formUnion(failures)
                let wasIndexing = self.indexing, wasFailed = self.failed
                let nextIndexing = !self.syncQueue.isEmpty && !self.locked({ self.suspended })
                let nextFailed = !self.failedProviders.isEmpty
                if self.indexing != nextIndexing { self.indexing = nextIndexing }
                if self.failed != nextFailed { self.failed = nextFailed }
                if self.diskBytes != size { self.diskBytes = size }
                if self.count != total { self.count = total }
                if !Self.summariesEqual(self.providerSummaries, summaries) { self.providerSummaries = summaries }
                if dataChanged { self.onChange?() }
                else if wasIndexing != nextIndexing || wasFailed != nextFailed { self.onStatusChange?() }
                self.scheduleRefresh(immediate: true)
            }
        }
    }
    private static func reportFailure(_ error: Error, provider: AITopicProvider, stage: String) {
        #if DEBUG
        NSLog("Everything topic sync: provider=%@ stage=%@ error=%@", provider.rawValue, stage, error.localizedDescription)
        #endif
    }
    func search(_ text: String, provider: AITopicProvider?, project: String? = nil, limit: Int = 100, completion: @escaping (Result<AITopicSearchResult, Error>) -> Void) {
        let (token, providers, archived) = locked { () -> (Int, Set<AITopicProvider>, Bool) in
            queryGeneration += 1; return (queryGeneration, selectedProviders, showArchived)
        }
        let pinyin = defaults.object(forKey: "pinyinEnabled") as? Bool ?? true
        let cancelled = { [weak self] in
            guard let self else { return true }; return self.locked { token != self.queryGeneration }
        }
        readerQueue.async { [weak self] in
            guard let self, !cancelled() else { return }
            let result: Result<AITopicSearchResult, Error>
            do {
                guard self.isEnabled, !providers.isEmpty else {
                    result = .success(.init(topics: [], hasMore: false, elapsedMs: 0))
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !cancelled(), self.isEnabled else { return }; completion(result)
                    }
                    return
                }
                if self.reader == nil { self.reader = try AITopicIndex(url: self.url, readOnly: true) }
                let found = try self.reader!.search(text, provider: provider, providers: self.searchableProviders(providers, index: self.reader!), project: project, limit: limit, includeArchived: archived, pinyin: pinyin, isCancelled: cancelled)
                result = .success(found)
            } catch { self.reader = nil; result = .failure(error) }
            DispatchQueue.main.async { [weak self] in
                guard let self, !cancelled(), self.isEnabled else { return }; completion(result)
            }
        }
    }
    func readSearch(_ text: String, provider: AITopicProvider? = nil, project: String? = nil, limit: Int = Int.max, isCancelled: @escaping () -> Bool) throws -> AITopicSearchResult {
        let (token, providers, archived) = locked { (lifecycle, selectedProviders, showArchived) }
        let pinyin = defaults.object(forKey: "pinyinEnabled") as? Bool ?? true
        guard isEnabled, !providers.isEmpty else { return .init(topics: [], hasMore: false, elapsedMs: 0) }
        if let provider, !providers.contains(provider) { return .init(topics: [], hasMore: false, elapsedMs: 0) }
        let cancelled = { [weak self] in
            guard let self else { return true }; return isCancelled() || self.locked { self.lifecycle != token }
        }
        return try readerQueue.sync {
            do {
                if reader == nil { reader = try AITopicIndex(url: url, readOnly: true) }
                let found = try reader!.search(text, provider: provider, providers: searchableProviders(providers, index: reader!), project: project, limit: limit, includeArchived: archived, pinyin: pinyin, isCancelled: cancelled)
                return cancelled() ? .init(topics: [], hasMore: false, elapsedMs: found.elapsedMs) : found
            } catch {
                reader = nil
                throw error
            }
        }
    }
    func readProjectSummaries(provider: AITopicProvider, isCancelled: @escaping () -> Bool = { false }) throws -> [String: (count: Int, latestModified: Double)] {
        let (providers, archived) = locked { (selectedProviders, showArchived) }
        guard isEnabled, providers.contains(provider), FileManager.default.fileExists(atPath: url.path) else { return [:] }
        if isCancelled() { return [:] }
        return try readerQueue.sync {
            if isCancelled() { return [:] }
            do {
                if reader == nil { reader = try AITopicIndex(url: url, readOnly: true) }
                let allowed = searchableProviders(providers, index: reader!)
                guard allowed.contains(provider) else { return [:] }
                return try reader!.projectSummaries(provider: provider, includeArchived: archived)
            } catch {
                reader = nil
                throw error
            }
        }
    }
    func readProviderSummaries(isCancelled: @escaping () -> Bool = { false }) throws -> [AITopicProvider: (count: Int, latestModified: Double)] {
        let (providers, archived) = locked { (selectedProviders, showArchived) }
        guard isEnabled, !providers.isEmpty, FileManager.default.fileExists(atPath: url.path) else { return [:] }
        if isCancelled() { return [:] }
        return try readerQueue.sync {
            if isCancelled() { return [:] }
            do {
                if reader == nil { reader = try AITopicIndex(url: url, readOnly: true) }
                return try reader!.providerSummaries(providers: searchableProviders(providers, index: reader!), includeArchived: archived)
            } catch {
                reader = nil
                throw error
            }
        }
    }
    func readTopicPreview(for key: String, limit: Int = 20) -> (AITopic?, [String]) {
        let (isOn, providers, archived) = locked { (enabledFlag, selectedProviders, showArchived) }
        guard isOn, !providers.isEmpty else { return (nil, []) }
        return readerQueue.sync {
            if reader == nil { reader = try? AITopicIndex(url: url, readOnly: true) }
            guard let reader, let topic = try? reader.topic(key) else { return (nil, []) }
            let allowed = searchableProviders(providers, index: reader)
            guard allowed.contains(topic.provider), archived || !topic.archived else { return (nil, []) }
            let messages = (try? reader.previewMessages(for: key, limit: limit)) ?? []
            return (topic, messages)
        }
    }
    private func refreshCount() {
        let (token, providers, archived) = locked { (lifecycle, selectedProviders, showArchived) }
        readerQueue.async { [weak self] in
            guard let self else { return }
            var summaries: [AITopicProvider: (count: Int, latestModified: Double)] = [:]
            if !providers.isEmpty, FileManager.default.fileExists(atPath: self.url.path) {
                do {
                    if self.reader == nil { self.reader = try AITopicIndex(url: self.url, readOnly: true) }
                    summaries = try self.reader!.providerSummaries(providers: self.searchableProviders(providers, index: self.reader!), includeArchived: archived)
                } catch { summaries = [:] }
            }
            let total = summaries.values.reduce(0) { $0 + $1.count }
            let size = ["", "-wal"].reduce(Int64(0)) { total, suffix in
                total + ((try? FileManager.default.attributesOfItem(atPath: self.url.path + suffix)[.size] as? NSNumber)?.int64Value ?? 0)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.locked({ self.lifecycle == token }) else { return }
                if self.diskBytes != size { self.diskBytes = size }
                if self.count != total { self.count = total }
                if !Self.summariesEqual(self.providerSummaries, summaries) { self.providerSummaries = summaries }
            }
        }
    }
    private static func summariesEqual(
        _ lhs: [AITopicProvider: (count: Int, latestModified: Double)],
        _ rhs: [AITopicProvider: (count: Int, latestModified: Double)]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (provider, lv) in lhs {
            guard let rv = rhs[provider], lv.count == rv.count, lv.latestModified == rv.latestModified else { return false }
        }
        return true
    }
    func resolve(_ key: String, completion: @escaping (AITopic?) -> Void) {
        let (token, archived) = locked { (lifecycle, showArchived) }
        readerQueue.async { [weak self] in
            guard let self else { return }
            if self.reader == nil { self.reader = try? AITopicIndex(url: self.url, readOnly: true) }
            let topic = try? self.reader?.topic(key)
            let providers = self.reader.map { self.searchableProviders(self.activeProviders, index: $0) } ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let resolved = self.isEnabled && self.locked { self.lifecycle == token && (archived || topic?.archived == false) && topic.map { self.selectedProviders.contains($0.provider) && providers.contains($0.provider) } == true }
                completion(resolved ? topic : nil)
            }
        }
    }
    func loadPreview(for key: String, limit: Int = 8, completion: @escaping (AITopic?, [String]) -> Void) {
        let (token, isOn, providers, archived) = locked { (lifecycle, enabledFlag, selectedProviders, showArchived) }
        guard isOn, !providers.isEmpty else { completion(nil, []); return }
        readerQueue.async { [weak self] in
            guard let self else { return }
            if self.reader == nil { self.reader = try? AITopicIndex(url: self.url, readOnly: true) }
            guard let reader = self.reader, let topic = try? reader.topic(key) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.locked({ self.lifecycle == token }) else { return }
                    completion(nil, [])
                }
                return
            }
            let allowed = self.searchableProviders(providers, index: reader)
            guard allowed.contains(topic.provider), archived || !topic.archived else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.locked({ self.lifecycle == token }) else { return }
                    completion(nil, [])
                }
                return
            }
            let messages = (try? reader.previewMessages(for: key, limit: limit)) ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self, self.locked({ self.lifecycle == token }) else { return }
                completion(topic, messages)
            }
        }
    }
    private func searchableProviders(_ selected: Set<AITopicProvider>, index: AITopicIndex) -> Set<AITopicProvider> {
        #if DEBUG
        if snapshot { return selected }
        #endif
        guard selected.contains(.workbuddy) else { return selected }
        var result = selected
        let current = WorkBuddyTopicImporter.accountScope(in: locations.workbuddyRoots)
        if current == nil || current != (try? index.scope(.workbuddy)) { result.remove(.workbuddy) }
        return result
    }
    #if DEBUG
    func installSnapshot(url: URL) {
        snapshot = true; enabled = true
        let all = Set(AITopicProvider.allCases)
        installedProviders = all; enabledProviders = all
        locked { enabledFlag = true; installedProvidersStore = all; selectedProviders = all }
        readerQueue.sync { reader = try? AITopicIndex(url: url, readOnly: true) }
    }
    #endif
}
