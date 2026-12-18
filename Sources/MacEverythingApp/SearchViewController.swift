import AppKit
import Quartz
import Darwin
import MacEverythingCore

private final class SupplementarySearchBox { var hits: [SupplementaryHit] = [] }
private final class AdditionalSearchBox { var items: [AdditionalSearchItem] = []; var failed = false; var elapsedMs: Double = 0 }

private final class SearchGeneration {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    func current(_ token: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return value == token }
}

private final class TopicFolderBar: FlippedView {
    private let backButton = NSButton()
    private let slashLabel = Theme.label(12, .regular, .tertiaryLabelColor)
    private let iconView = NSImageView()
    private let folderLabel = Theme.label(12.5, .semibold, .labelColor)
    private let hintLabel = Theme.label(11, .regular, .tertiaryLabelColor)
    private let divider = SeparatorView()
    var onBack: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        backButton.isBordered = false
        backButton.font = .systemFont(ofSize: 12, weight: .medium)
        backButton.contentTintColor = .controlAccentColor
        backButton.target = self
        backButton.action = #selector(goBack)
        slashLabel.stringValue = "/"
        iconView.imageScaling = .scaleProportionallyUpOrDown
        hintLabel.alignment = .right
        [backButton, slashLabel, iconView, folderLabel, hintLabel, divider].forEach(addSubview)
        localize()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(rootTitle: String, folderTitle: String, icon: NSImage?) {
        backButton.title = "‹ " + rootTitle
        folderLabel.stringValue = folderTitle
        iconView.image = icon
        localize()
        needsLayout = true
    }

    func localize() {
        hintLabel.stringValue = L10n.text("topicsFolderBackHint")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let backW = Theme.textWidth(backButton.title, font: backButton.font!) + 8
        backButton.frame = NSRect(x: 20, y: 4, width: backW, height: 20)
        slashLabel.frame = NSRect(x: backButton.frame.maxX + 4, y: 6, width: 10, height: 16)
        var x = slashLabel.frame.maxX + 4
        if iconView.image != nil {
            iconView.isHidden = false
            iconView.frame = NSRect(x: x, y: 6, width: 16, height: 16)
            x += 22
        } else {
            iconView.isHidden = true
        }
        let hintW: CGFloat = 110
        folderLabel.frame = NSRect(x: x, y: 5, width: max(40, bounds.width - x - hintW - 24), height: 18)
        hintLabel.frame = NSRect(x: bounds.width - hintW - 20, y: 6, width: hintW, height: 16)
        divider.frame = NSRect(x: 0, y: bounds.height - Theme.pixel(self), width: bounds.width, height: Theme.pixel(self))
    }

    @objc private func goBack() { onBack?() }
}

final class SearchViewController: NSViewController, NSWindowDelegate, NSMenuDelegate {
    let searchField = SearchField(frame: .zero)
    let filters = FilterBar(frame: .zero)
    private let topicFolderBar = TopicFolderBar(frame: .zero)
    let results = ResultsView(frame: .zero)
    private var previewPane: PreviewPane?
    let footer = FooterBar(frame: .zero)
    let quickLook = QuickLook()
    private let topLine = SeparatorView(), bottomLine = SeparatorView()
    let previewSeparator = PreviewDividerView(frame: .zero)
    private let empty = StateView(.empty), indexing = StateView(.indexing)
    let syntax = SyntaxReference(frame: .zero)
    private(set) var syntaxVisible = false
    private(set) var previewPaneVisible: Bool
    private static let previewWidthRatioKey = "previewPaneWidthRatio"
    private static let defaultPreviewWidthRatio: CGFloat = 0.38
    private static let minListWidth: CGFloat = 280
    private static let minPreviewWidth: CGFloat = 220
    private var previewWidthRatio: CGFloat?
    private var diagnostics: [QueryDiagnostic] = []
    private var snapshotNoAccess = false
    private let snapshot: Bool
    private let preferences: UserDefaults
    private let recentQueries: RecentQueries
    private let savedSearches: SavedSearches
    let frecency: FrecencyStore
    let appAliases: AppAliasStore
    let appSemanticIndex: AppSemanticIndex
    private let queue = DispatchQueue(label: "com.mali.maceverything.search", qos: .userInteractive)
    private let generation = SearchGeneration(), cache = SearchCache()
    private var lastBackgroundIndexing: Bool?
    private var timer: Timer?
    private var stateView: NSView?
    private var languageObserver: NSObjectProtocol?
    private var menuTracking = false, dragging = false, presentingDialog = false
    private var trashing: Set<URL> = []
    private var selectionAnchor: (sourceID: String, store: IndexStore, id: UInt32, path: String)?
    var pasteboard: NSPasteboard = .general
    var openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var recycleItems: ([URL], @escaping ([URL: URL], Error?) -> Void) -> Void = { urls, completion in
        NSWorkspace.shared.recycle(urls, completionHandler: completion)
    }
    private var additionalSearchFailed = false
    private var additionalPending = false
    private var pendingNewSearch: Bool?
    private(set) var browsingResults = false
    var previewWithSpace: Bool { preferences.object(forKey: "previewWithSpace") as? Bool ?? true }
    private func setBrowsing(_ browsing: Bool) {
        if browsing, let editor = searchField.input.currentEditor() {
            let end = (editor.string as NSString).length
            if editor.selectedRange.length > 0 || editor.selectedRange.location != end {
                editor.selectedRange = NSRange(location: end, length: 0)
            }
        }
        browsingResults = browsing
        footer.spacePreview = (browsing || searchField.text.isEmpty) && previewWithSpace
    }
    var manager: IndexManager?
    var supplementaryProvider: SupplementarySearchProvider?
    var additionalSearchProvider: AdditionalSearchProvider? {
        didSet {
            oldValue?.onChange = nil; oldValue?.onStatusChange = nil; oldValue?.visibilityChanged(false)
            additionalSearchProvider?.onChange = { [weak self] in self?.additionalChanged() }
            additionalSearchProvider?.onStatusChange = { [weak self] in self?.additionalStatusChanged() }
            if isViewLoaded { additionalChanged() }
        }
    }
    private func refreshAdditionalFilter() {
        guard isViewLoaded else { return }
        if !filters.additionalSelected {
            while additionalSearchProvider?.exitFolder() == true {}
        }
        filters.additionalTitle = additionalSearchProvider?.isEnabled == true ? additionalSearchProvider?.title : nil
        searchField.placeholder = filters.additionalSelected ? additionalSearchProvider?.placeholder : nil
        refreshTopicFolderBar()
    }
    private func refreshTopicFolderBar() {
        guard isViewLoaded else { return }
        if filters.additionalSelected, let provider = additionalSearchProvider, let folderTitle = provider.activeFolderTitle {
            topicFolderBar.configure(rootTitle: provider.activeFolderParentTitle ?? provider.title, folderTitle: folderTitle, icon: provider.activeFolderIcon)
            topicFolderBar.isHidden = syntaxVisible
        } else {
            topicFolderBar.isHidden = true
        }
        view.needsLayout = true
    }
    private func enterAdditionalFolder(_ scope: String) {
        guard filters.additionalSelected, additionalSearchProvider?.enterFolder(scope) == true else { return }
        refreshAdditionalFilter()
        setBrowsing(false)
        searchField.focus()
        startSearch()
    }
    private func exitAdditionalFolder() -> Bool {
        guard filters.additionalSelected, additionalSearchProvider?.exitFolder() == true else { return false }
        refreshAdditionalFilter()
        setBrowsing(false)
        searchField.focus()
        startSearch()
        return true
    }
    private func updateGhostSuggestion() {
        guard !snapshot, !searchField.editor.hasMarkedText() else { searchField.ghostSuffix = nil; return }
        let input = searchField.text
        guard !input.isEmpty else { searchField.ghostSuffix = nil; return }
        if filters.additionalSelected {
            searchField.ghostSuffix = QuerySyntaxHighlighter.ghostSuffix(for: input, saved: [], recent: recentQueries.entries)
        } else {
            searchField.ghostSuffix = QuerySyntaxHighlighter.ghostSuffix(for: input, saved: savedSearches.entries, recent: recentQueries.entries)
        }
    }
    private func additionalStatusChanged() {
        guard isViewLoaded else { return }
        if additionalSearchFailed, view.window?.isVisible == true, filters.additionalSelected || filters.options.filter == .all {
            startSearch(preserveSelection: true)
            return
        }
        guard filters.additionalSelected, let result = results.result else { return }
        updateFooter(result)
    }
    private func additionalChanged() {
        let wasAdditionalSelected = filters.additionalSelected
        refreshAdditionalFilter()
        let pruned: SearchPresentation?
        if let provider = additionalSearchProvider, let result = results.result,
           let filtered = result.removingUnavailableAdditionalItems(using: provider, options: filters.options) {
            pruned = filtered
        } else { pruned = nil }
        if !wasAdditionalSelected && !filters.additionalSelected && filters.options.filter != .all && pruned == nil {
            if additionalSearchProvider?.isEnabled != true { additionalPending = false; refreshProgress() }
            return
        }
        _ = generation.next(); results.cancelPendingRefresh(); results.cancelPress()
        additionalPending = false
        if let pruned {
            results.refresh(pruned, applyingAvailabilityImmediately: true)
            resultDidChange(pruned)
        }
        if view.window?.isVisible == true { startSearch(preserveSelection: true) }
        else { refreshProgress() }
    }
    func panelDidHide() {
        recordCurrentQuery()
        searchField.ghostSuffix = nil
        previewPane?.releaseMemory()
        additionalSearchProvider?.visibilityChanged(false)
        updateProgressTimer()
    }
    private let additionalQueue = DispatchQueue(label: "com.mali.maceverything.additional", qos: .userInitiated)
    private let supplementQueue = DispatchQueue(label: "com.mali.maceverything.supplement", qos: .userInteractive)
    var additionalSources: (() -> [SearchSource])?
    private var sourceCaches: [String: SearchCache] = [:]
    private var sourceCacheStores: [String: ObjectIdentifier] = [:]
    private var searchSources: [SearchSource] {
        let primary = manager?.store.map { SearchSource(id: "startup", displayName: "", isOnline: true, store: $0) }
        return primary.map { [$0] + (additionalSources?() ?? []) } ?? (additionalSources?() ?? [])
    }
    func sourcesChanged() {
        refreshAdditionalFilter()
        refreshProgress()
        let sources = searchSources
        appSemanticIndex.update(sources: sources)
        supplementaryProvider?.sourcesDidChange(sources)
        _ = generation.next(); results.cancelPendingRefresh(); results.cancelPress()
        if supplementaryProvider?.isEnabled != true, let result = results.result, result.hasSupplements {
            let base = result.withoutSupplements()
            let row = results.selectedItem.flatMap { base.index(sourceID: $0.source.id, store: $0.source.store, id: $0.id, path: $0.path) } ?? 0
            present(base, selection: row, resetScroll: false)
        }
        // Invalidate displayed actions immediately, including while the panel is hidden.
        if results.selectedItem?.source.isOnline != true { quickLook.close() }
        if let presented = results.result, let multi = presented.multiple {
            let current = Set(searchSources.map(\.id))
            if multi.sources.contains(where: { !current.contains($0.id) }) && current.isEmpty {
                results.clear(preservingViewport: true); setState(.empty)
                footer.text = L10n.text("footer.results", Presentation.countText(0), Presentation.elapsedText(0))
            }
        }
        results.localize()
        startSearch(preserveSelection: true)
    }
    var hidePanel: (() -> Void)?
    var onSettings: (() -> Void)?
    var onQuit: (() -> Void)?
    var onPreviewPaneToggle: (() -> Void)?
    init(snapshot: Bool, preferences: UserDefaults = .standard, frecency: FrecencyStore? = nil, appAliases: AppAliasStore? = nil, appSemanticIndex: AppSemanticIndex? = nil) {
        self.snapshot = snapshot
        self.preferences = preferences
        self.recentQueries = RecentQueries(defaults: preferences)
        self.savedSearches = SavedSearches(defaults: preferences)
        self.frecency = frecency ?? FrecencyStore(fileURL: snapshot ? nil : FrecencyStore.defaultURL)
        let resolvedAliases = appAliases ?? AppAliasStore(fileURL: snapshot ? nil : AppAliasStore.defaultURL)
        self.appAliases = resolvedAliases
        self.appSemanticIndex = appSemanticIndex ?? AppSemanticIndex(aliasStore: resolvedAliases)
        self.previewPaneVisible = snapshot ? false : (preferences.object(forKey: "showPreviewPane") as? Bool ?? true)
        if !snapshot, let stored = preferences.object(forKey: Self.previewWidthRatioKey) as? Double, stored >= 0.15, stored <= 0.85 {
            self.previewWidthRatio = CGFloat(stored)
        }
        super.init(nibName: nil, bundle: nil)
        self.appSemanticIndex.onChange = { [weak self] in
            guard let self, self.isViewLoaded, self.view.window?.isVisible == true, !self.searchField.text.isEmpty else { return }
            self.startSearch(preserveSelection: true)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func loadView() { view = PanelSurface(snapshot: snapshot) }
    override func viewDidLoad() {
        super.viewDidLoad()
        [searchField, topLine, filters, topicFolderBar, results, previewSeparator, empty, indexing, bottomLine, footer, syntax].forEach(view.addSubview)
        topicFolderBar.isHidden = true
        topicFolderBar.onBack = { [weak self] in
            guard let self else { return }
            if !self.searchField.text.isEmpty {
                self.searchField.ghostSuffix = nil
                self.searchField.text = ""
            }
            _ = self.exitAdditionalFolder()
        }
        syntax.isHidden = true
        previewSeparator.isHidden = !previewPaneVisible
        previewSeparator.onDrag = { [weak self] dividerX in self?.resizePreviewSplit(toDividerX: dividerX) }
        previewSeparator.onDragEnd = { [weak self] in self?.persistPreviewSplitRatio() }
        previewSeparator.onDoubleClick = { [weak self] in self?.resetPreviewSplit() }
        syntax.onExample = { [weak self] example in
            guard let self else { return }; self.setBrowsing(false); self.searchField.text = example; self.toggleSyntax(false); self.searchField.focus(); self.updateGhostSuggestion(); self.startSearch()
        }
        searchField.onSelectionChange = { [weak self] in self?.refreshDiagnostics() }
        searchField.onEditorInteraction = { [weak self] in self?.setBrowsing(false) }
        searchField.onChange = { [weak self] in self?.setBrowsing(false); self?.updateGhostSuggestion(); self?.startSearch() }
        searchField.onClear = { [weak self] in self?.recordCurrentQuery(); self?.searchField.ghostSuffix = nil }
        searchField.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        searchField.onRecent = { [weak self] in self?.showRecentQueries() }
        searchField.hasRecentQueries = !snapshot && (!recentQueries.entries.isEmpty || !savedSearches.entries.isEmpty)
        filters.onChange = { [weak self] in self?.refreshAdditionalFilter(); self?.updateGhostSuggestion(); self?.searchField.focus(); self?.startSearch() }
        filters.onSortChange = { [weak self] in
            guard let self, !self.snapshot else { return }
            UserDefaults.standard.set(FilterBar.sortName(self.filters.options.sort), forKey: "sortKey")
            UserDefaults.standard.set(self.filters.options.ascending, forKey: "sortAscending")
        }
        filters.onMenuTracking = { [weak self] tracking in
            self?.menuTracking = tracking
            if !tracking { self?.hideIfInactive() }
        }
        if !snapshot { results.currentSource = { [weak self] id in self?.searchSources.first { $0.id == id } } }
        results.onPointerSelection = { [weak self] in self?.setBrowsing(true) }
        results.onOpen = { [weak self] in self?.openSelected() }
        results.onSelection = { [weak self] in
            guard let self else { return }
            self.quickLook.refresh()
            self.refreshPreviewPane()
            self.footer.fileActions = self.results.hasSelectedFile || self.results.selectedAdditional == nil
            if let item = self.results.selectedItem {
                self.selectionAnchor = (item.source.id, item.source.store, item.id, item.path)
            }
            if let result = self.results.result, self.diagnostics.isEmpty, !self.additionalSearchFailed {
                self.updateFooter(result)
            }
        }
        results.onContextMenu = { [weak self] _ in self?.contextMenu() }
        results.onRefreshApplied = { [weak self] result in self?.resultDidChange(result) }
        results.onDragging = { [weak self] active in
            self?.dragging = active
            if !active { self?.hideIfInactive() }
        }
        quickLook.selectedURL = { [weak self] in
            guard let self, let item = self.results.selectedItem, self.isItemOnline(item) else { return nil }
            let url = URL(fileURLWithPath: item.path)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        quickLook.selectedURLs = { [weak self] in
            guard let self, self.stateView == nil else { return [] }
            return self.results.selectedItems
                .filter { self.isItemOnline($0) && FileManager.default.fileExists(atPath: $0.path) }
                .map { URL(fileURLWithPath: $0.path) }
        }
        quickLook.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        quickLook.onClose = { [weak self] in
            guard let self, let panel = self.view.window as? SearchPanel, panel.isVisible, !panel.hiding else { return }
            panel.makeKey()
        }
        footer.onOpen = { [weak self] in self?.openSelected() }
        footer.onReveal = { [weak self] in self?.revealSelected() }
        footer.onPreview = { [weak self] in self?.previewSelected() }
        footer.onCopy = { [weak self] in self?.copyFiles() }
        footer.onCopyPath = { [weak self] in self?.copyPaths() }
        footer.onSyntax = { [weak self] in self?.toggleSyntax() }
        footer.onSettings = { [weak self] in self?.onSettings?() }
        footer.onQuit = { [weak self] in self?.onQuit?() }
        languageObserver = NotificationCenter.default.addObserver(forName: L10n.changed, object: nil, queue: .main) { [weak self] _ in self?.localize() }
        setState(.indexing)
        if !snapshot {
            filters.options = SettingsPreferences.searchOptions()
        }
        localize()
        refreshAdditionalFilter()
        updateProgressTimer()
    }
    private func updateProgressTimer() {
        guard !snapshot else { return }
        let panelVisible = view.window?.isVisible == true
        let busy = additionalPending || manager?.state == .loading || manager?.state == .scanning || manager?.isRescanning == true
        if panelVisible && busy {
            if timer == nil {
                let progressTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.refreshProgress() }
                progressTimer.tolerance = 0.05
                timer = progressTimer
            }
        } else if let activeTimer = timer {
            activeTimer.invalidate(); timer = nil
        }
    }
    deinit {
        timer?.invalidate()
        if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) }
    }
    private func localize() {
        footer.spacePreview = (browsingResults || searchField.text.isEmpty) && previewWithSpace
        filters.localize(); footer.localize(); empty.localize(); indexing.localize(); syntax.localize(); results.localize()
        topicFolderBar.localize()
        searchField.localize()
        previewPane?.localize()
        refreshAdditionalFilter()
        if let result = results.result { updateFooter(result) }
        else if stateView === indexing { footer.text = L10n.text("footer.indexing", Presentation.countText(indexing.count)) }
        refreshProgress()
        view.needsLayout = true
    }
    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width, h = view.bounds.height, px = Theme.pixel(view)
        searchField.frame = NSRect(x: 0, y: 0, width: w, height: 64)
        topLine.frame = NSRect(x: 0, y: 64, width: w, height: px)
        filters.frame = NSRect(x: 0, y: 64 + px, width: w, height: 40)
        var top: CGFloat = 104 + px
        let showFolderBar = filters.additionalSelected && additionalSearchProvider?.activeFolderTitle != nil && !syntaxVisible
        topicFolderBar.isHidden = !showFolderBar
        if showFolderBar {
            topicFolderBar.frame = NSRect(x: 0, y: top, width: w, height: 28)
            top += 28
        }
        let region = NSRect(x: 0, y: top, width: w, height: max(0, h - top - 34 - px))
        [empty, indexing, syntax].forEach { $0.frame = region }
        let showPreview = previewPaneVisible && stateView == nil && !syntaxVisible
        previewPane?.isHidden = !showPreview
        previewSeparator.isHidden = !showPreview
        if showPreview {
            let previewWidth = Self.clampedPreviewWidth(totalWidth: w, pixel: px, customRatio: previewWidthRatio)
            let listWidth = max(Self.minListWidth, w - previewWidth - px)
            let actualPreviewWidth = max(0, w - listWidth - px)
            results.frame = NSRect(x: 0, y: top, width: listWidth, height: region.height)
            previewSeparator.frame = NSRect(x: listWidth, y: top, width: PreviewDividerView.hitWidth, height: region.height)
            previewPane?.frame = NSRect(x: listWidth + px, y: top, width: actualPreviewWidth, height: region.height)
        } else {
            results.frame = region
        }
        bottomLine.frame = NSRect(x: 0, y: h - 34 - px, width: w, height: px)
        footer.frame = NSRect(x: 0, y: h - 34, width: w, height: 34)
    }
    static func clampedPreviewWidth(totalWidth: CGFloat, pixel: CGFloat, customRatio: CGFloat?) -> CGFloat {
        let maxPreview = max(minPreviewWidth, totalWidth - minListWidth - pixel)
        let desired: CGFloat
        if let ratio = customRatio {
            desired = (totalWidth * ratio).rounded()
        } else {
            desired = min(400, max(260, floor(totalWidth * defaultPreviewWidthRatio)))
        }
        return min(maxPreview, max(minPreviewWidth, desired))
    }
    func resizePreviewSplit(toDividerX dividerX: CGFloat) {
        let w = view.bounds.width
        guard w > 0 else { return }
        let px = Theme.pixel(view)
        let desiredPreview = w - dividerX - px
        let maxPreview = max(Self.minPreviewWidth, w - Self.minListWidth - px)
        let clamped = min(maxPreview, max(Self.minPreviewWidth, desiredPreview.rounded()))
        previewWidthRatio = clamped / w
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
    }
    func persistPreviewSplitRatio() {
        guard !snapshot, let ratio = previewWidthRatio else { return }
        preferences.set(Double(ratio), forKey: Self.previewWidthRatioKey)
    }
    func resetPreviewSplit() {
        previewWidthRatio = nil
        if !snapshot { preferences.removeObject(forKey: Self.previewWidthRatioKey) }
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
    }
    func setPreviewPaneVisible(_ visible: Bool) {
        guard previewPaneVisible != visible else { return }
        previewPaneVisible = visible
        if !snapshot { preferences.set(visible, forKey: "showPreviewPane") }
        view.needsLayout = true
        if visible { refreshPreviewPane() } else { previewPane?.clear() }
        onPreviewPaneToggle?()
    }
    func togglePreviewPane() { setPreviewPaneVisible(!previewPaneVisible) }
    private func refreshPreviewPane() {
        guard previewPaneVisible && stateView == nil && !syntaxVisible else { return }
        let pane: PreviewPane
        if let previewPane {
            pane = previewPane
        } else {
            pane = PreviewPane(frame: .zero)
            pane.onCopyPath = { [weak self] path in
                guard let self else { return }
                if self.results.selectedItem != nil {
                    self.copyPaths()
                } else {
                    self.pasteboard.clearContents()
                    self.pasteboard.setString(path, forType: .string)
                    self.footer.showToast(.copiedPath, value: path)
                }
            }
            pane.onEscape = { [weak self] in self?.handleEscape() }
            view.addSubview(pane, positioned: .below, relativeTo: previewSeparator)
            previewPane = pane
            view.needsLayout = true
        }
        if let item = results.selectedItem {
            pane.show(file: item)
        } else if let topic = results.selectedAdditional {
            let provider = additionalSearchProvider
            pane.show(topic: topic) { completion in
                provider?.loadPreview(for: topic.id, completion: completion)
            }
        } else {
            pane.clear()
        }
    }
    func setState(_ state: StateView.State?) {
        _ = view
        let previous: NSView = stateView ?? (results as NSView)
        stateView = state == .empty ? empty : state == .indexing ? indexing : nil
        let target: NSView = stateView ?? (results as NSView)
        footer.actionable = !syntaxVisible && stateView == nil && (results.result?.total ?? 0) > 0
        guard previous !== target else { return }
        let animate = !snapshot && view.window?.isVisible == true
        for item in [results, empty, indexing] as [NSView] {
            let visible = item === target
            if visible { item.isHidden = false }
            Theme.Motion.opacity(item, to: visible ? 1 : 0, using: animate ? Theme.Motion.basic(Theme.Motion.crossfade) : nil)
            if !visible {
                if animate {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Theme.Motion.crossfade) { [weak self, weak item] in
                        guard let self, let item else { return }
                        let current: NSView = self.stateView ?? (self.results as NSView)
                        if item !== current { item.isHidden = true }
                    }
                } else { item.isHidden = true }
            }
        }
    }
    @discardableResult
    private func resetFilterToAll() -> Bool {
        let hadAdditionalFolder = additionalSearchProvider?.activeFolderTitle != nil
        let filterReset = filters.resetToAll(animated: false)
        if filterReset || hadAdditionalFolder {
            refreshAdditionalFilter()
        }
        return filterReset || hadAdditionalFolder
    }
    func panelWillShow() {
        let filterReset = resetFilterToAll()
        additionalSearchProvider?.visibilityChanged(true)
        setBrowsing(false)
        supplementaryProvider?.userActivity(visible: true, typing: false)
        refreshProgress()
        let currentQuery = Query.parse(searchField.text, store: manager?.store)
        let currentOptions = currentSearchOptions
        let sources = searchSources
        appSemanticIndex.update(sources: sources)
        if additionalSearchProvider?.isEnabled != true { additionalPending = false }
        if !filterReset, additionalSearchProvider?.isEnabled != true, let result = results.result, result.isCurrent(sources),
           (result.single != nil || result.multiple != nil || sources.isEmpty),
           result.matchesSearch(query: currentQuery, options: currentOptions, additionalOnly: filters.additionalSelected),
           !currentQuery.isTimeDependent,
           Date().timeIntervalSince(result.createdAt) <= 600 {
            if previewPaneVisible { refreshPreviewPane() }
            return
        }
        startSearch(preserveSelection: !filterReset)
    }
    func indexChanged() {
        refreshProgress()
        let sources = searchSources
        let visible = view.window?.isVisible == true
        if visible { appSemanticIndex.update(sources: sources) }
        supplementaryProvider?.sourcesDidChange(sources)
        if visible { refreshSearch() }
    }
    func managerStateChanged(_ state: IndexManager.State) {
        refreshProgress()
        if manager?.store == nil && !filters.additionalSelected && results.result?.hasAdditional != true { setState(.indexing) }
    }
    private func refreshProgress() {
        if let result = results.result, result.query.isEmpty { updateFooter(result) }
        guard let manager else {
            searchField.indexing = additionalPending
            updateProgressTimer()
            return
        }
        let bgBusy = manager.state == .loading || manager.state == .scanning || manager.isRescanning
        if lastBackgroundIndexing != bgBusy {
            lastBackgroundIndexing = bgBusy
            supplementaryProvider?.backgroundIndexingChanged(bgBusy)
            additionalSearchProvider?.backgroundIndexingChanged(bgBusy)
        }
        searchField.indexing = additionalPending || (!filters.additionalSelected && (manager.state == .scanning || manager.isRescanning))
        if manager.store == nil && !filters.additionalSelected {
            let count = manager.scannedCount
            indexing.updateCount(count); footer.text = L10n.text("footer.indexing", Presentation.countText(count))
        }
        updateProgressTimer()
    }
    func startSearch(preserveSelection: Bool = false) {
        pendingNewSearch = preserveSelection
        results.cancelPendingRefresh()
        search(refresh: false, preserveSelection: preserveSelection)
    }
    private func refreshSearch() {
        // Index notifications must not turn an uncommitted user query into a refresh.
        if let preserveSelection = pendingNewSearch {
            search(refresh: false, preserveSelection: preserveSelection)
        } else if results.result == nil {
            startSearch()
        } else {
            search(refresh: true, preserveSelection: false)
        }
    }
    private func search(refresh: Bool, preserveSelection: Bool) {
        supplementaryProvider?.userActivity(visible: view.window?.isVisible == true, typing: !refresh && !preserveSelection)
        let token = generation.next()
        let additionalOnly = filters.additionalSelected
        let sources = additionalOnly ? [] : searchSources
        let store = sources.first?.store
        let options = currentSearchOptions
        let query = editingQuery(store: store), previous = results.result
        // Retrying the displayed query is passive, even if an earlier request is still pending.
        let sameSearch = previous?.matchesSearch(query: query, options: options, additionalOnly: additionalOnly) == true
        let preserveViewport = refresh || preserveSelection || sameSearch
        let passive = (refresh || preserveSelection) && sameSearch
        let cancelled = { [generation] in !generation.current(token) }
        let initialVersions = Dictionary(uniqueKeysWithValues: sources.map { source in (source.id, source.store.read { source.store.version }) })
        let supplementary = additionalOnly ? nil : supplementaryProvider?.prepareSearch(query, options: options, sources: sources, isCancelled: cancelled)
        let additional = additionalSearchProvider.flatMap { provider in
            provider.isEnabled && (additionalOnly || options.filter == .all) ? provider.prepareSearch(query, isAdditionalTabOnly: additionalOnly, isCancelled: cancelled) : nil
        }
        additionalSearchFailed = false
        additionalPending = additional != nil && !passive
        if sources.isEmpty && additional == nil {
            pendingNewSearch = nil
            results.clear(preservingViewport: true)
            setState(manager != nil && manager?.store == nil ? .indexing : .empty)
            footer.text = L10n.text("footer.results", Presentation.countText(0), Presentation.elapsedText(0))
            refreshProgress(); return
        }
        refreshProgress()
        let additionalBox = AdditionalSearchBox()
        let group = DispatchGroup()
        let box = SupplementarySearchBox()
        if let supplementary {
            group.enter()
            supplementQueue.async { box.hits = supplementary(); group.leave() }
        }
        if let additional {
            group.enter()
            additionalQueue.async {
                let began = CFAbsoluteTimeGetCurrent()
                do { additionalBox.items = try additional() } catch { additionalBox.failed = true }
                additionalBox.elapsedMs = (CFAbsoluteTimeGetCurrent() - began) * 1000
                group.leave()
            }
        }
        let anchor = refresh || preserveSelection ? selectionAnchor : nil
        let shouldApplyFrecency = !snapshot && !query.isEmpty && options.sort == .relevance && !sources.isEmpty
        if !sources.isEmpty && !appSemanticIndex.isIndexed { appSemanticIndex.update(sources: sources) }
        queue.async { [weak self] in
            guard let self, self.generation.current(token) else { return }
            let frecencyBoosts = shouldApplyFrecency ? self.frecency.allBoosts() : [:]
            let appHits = sources.isEmpty ? [] : self.appSemanticIndex.search(query, options: options, sources: sources, isCancelled: cancelled)
            let found: SearchPresentation
            if sources.isEmpty { found = SearchPresentation(query: query, options: options, additionalOnly: additionalOnly) }
            else if sources.count == 1 && sources[0].id == "startup", let store {
                if !self.sourceCaches.isEmpty { self.sourceCaches.removeAll(); self.sourceCacheStores.removeAll() }
                if previous?.single?.store !== store { self.cache.removeAll() }
                guard let result = self.cache.lookup(query: query, options: options, store: store)
                    ?? Searcher.search(query, options: options, in: store, previous: previous?.single, isCancelled: { !self.generation.current(token) }), self.generation.current(token) else { return }
                self.cache.insert(result)
                let withApps = appHits.isEmpty ? SearchPresentation(result) : SearchPresentation(result).mergingAppHits(appHits, options: options)
                found = withApps.applyingFrecency(frecencyBoosts, options: options)
            } else {
                if previous?.single != nil { self.cache.removeAll() }
                self.sourceCaches = self.sourceCaches.filter { key, _ in sources.contains { $0.id == key } }
                self.sourceCacheStores = self.sourceCacheStores.filter { key, _ in sources.contains { $0.id == key } }
                for source in sources {
                    let identity = ObjectIdentifier(source.store)
                    if self.sourceCacheStores[source.id] != identity {
                        self.sourceCaches[source.id] = SearchCache(); self.sourceCacheStores[source.id] = identity
                    }
                }
                guard let result = MultiSearcher.search(query, options: options, in: sources, previous: previous?.multiple, caches: self.sourceCaches, isCancelled: { !self.generation.current(token) }), self.generation.current(token) else { return }
                let withApps = appHits.isEmpty ? SearchPresentation(result) : SearchPresentation(result).mergingAppHits(appHits, options: options)
                found = withApps.applyingFrecency(frecencyBoosts, options: options)
            }
            let anchoredRow = anchor.flatMap { found.index(sourceID: $0.sourceID, store: $0.store, id: $0.id, path: $0.path) }
            let row = anchoredRow ?? 0
            let deferNames = sources.isEmpty && additional != nil
                || sameSearch && (
                    preserveViewport && (
                        (previous?.hasAdditional == true && additional != nil)
                        || (previous?.hasSupplements == true && supplementary != nil)
                    )
                    || anchor != nil && anchoredRow == nil && supplementary != nil
                )
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation.current(token) else { return }
                self.diagnostics = query.diagnostics
                if deferNames { return }
                if refresh {
                    self.results.refresh(found)
                } else {
                    self.pendingNewSearch = nil
                    if preserveViewport, self.results.result != nil { self.results.refresh(found) }
                    else { self.present(found, selection: row, resetScroll: !preserveViewport) }
                }
            }
            if supplementary != nil || additional != nil {
                group.notify(queue: self.queue) { [weak self] in
                    guard let self, self.generation.current(token) else { return }
                    if let supplementary, !found.matchesVersions(initialVersions) {
                        box.hits = supplementary()
                        guard self.generation.current(token) else { return }
                    }
                    if additional == nil && box.hits.isEmpty && !deferNames { return }
                    let files = box.hits.isEmpty ? found : found.supplement(box.hits, options: options)
                    let combined = files.including(additionalBox.items, options: options, elapsedMs: additionalBox.elapsedMs)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation.current(token) else { return }
                        self.additionalPending = false
                        guard combined.isCurrent(self.searchSources) else {
                            self.refreshProgress()
                            return
                        }
                        self.pendingNewSearch = nil; self.additionalSearchFailed = additionalBox.failed
                        if additionalBox.failed, sameSearch, previous?.hasAdditional == true {
                            self.refreshProgress()
                            self.footer.warning = true; self.footer.text = self.additionalSearchProvider?.status ?? L10n.text("search.failed")
                            return
                        }
                        if sources.isEmpty && !preserveViewport { self.present(combined) }
                        else { self.results.refresh(combined) }
                        if additionalBox.failed { self.footer.warning = true; self.footer.text = L10n.text("search.failed") }
                    }
                }
            }
        }
    }
    func present(_ result: SearchResult, selection: Int = 0, resetScroll: Bool = true) { present(SearchPresentation(result), selection: selection, resetScroll: resetScroll) }
    func present(_ result: SearchPresentation, selection: Int = 0, resetScroll: Bool = true) {
        results.show(result, selection: selection, resetScroll: resetScroll)
        resultDidChange(result)
    }
    private var currentSearchOptions: SearchOptions {
        var options = filters.options
        if !snapshot { options.pinyin = UserDefaults.standard.bool(forKey: "pinyinEnabled") }
        return options
    }
    private func editingQuery(store: IndexStore?) -> Query {
        Query.parse(searchField.text, store: store, editingRange: searchField.input.currentEditor() == nil ? nil : searchField.editor.selectedRange(), isComposing: searchField.editor.hasMarkedText(), pathExists: { [self] path in
            if searchSources.contains(where: { source in source.store.read { source.store.containsPath(path) } }) { return true }
            var info = stat(); return path.withCString { stat($0, &info) == 0 }
        })
    }
    private func refreshDiagnostics() {
        let query = editingQuery(store: manager?.store ?? results.result?.store)
        guard let result = results.result, result.query.raw == query.raw else { return }
        diagnostics = query.diagnostics
        configureEmpty(result); updateFooter(result)
    }
    private func configureEmpty(_ result: SearchPresentation) {
        empty.configure(diagnostic: diagnostics.first, hasNoAccess: snapshotNoAccess || result.sources.contains { source in source.store.read { source.store.coverage[.noAccess].count > 0 } })
    }
    func toggleSyntax(_ show: Bool? = nil) {
        let visible = show ?? !syntaxVisible
        syntaxVisible = visible
        refreshTopicFolderBar()
        footer.actionable = !visible && stateView == nil && (results.result?.total ?? 0) > 0
        syntax.isHidden = false
        Theme.Motion.opacity(syntax, to: visible ? 1 : 0, using: snapshot ? nil : Theme.Motion.chip)
        if let layer = syntax.layer { Theme.Motion.animate(layer, "transform.translation.y", to: visible ? 0 : 8, using: snapshot ? nil : Theme.Motion.chip) }
        if !visible {
            refreshPreviewPane()
            if snapshot { syntax.isHidden = true }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + Theme.Motion.chip.settlingDuration) { [weak self] in if self?.syntaxVisible == false { self?.syntax.isHidden = true } } }
        }
    }
    private func resultDidChange(_ result: SearchPresentation) {
        configureEmpty(result)
        setState(result.total == 0 ? .empty : nil)
        updateFooter(result)
        refreshProgress()
        view.needsLayout = true
        refreshPreviewPane()
    }
    private func updateFooter(_ result: SearchPresentation) {
        footer.warning = !diagnostics.isEmpty
        if let diagnostic = diagnostics.first { footer.text = L10n.diagnostic(diagnostic); return }
        if additionalSearchFailed { footer.warning = true; footer.text = L10n.text("search.failed"); return }
        let summary: String
        if filters.additionalSelected {
            summary = additionalSearchProvider?.status ?? L10n.text("footer.results", Presentation.countText(result.total), Presentation.elapsedText(result.elapsedMs))
        } else if result.query.isEmpty {
            let count = Presentation.countText(result.sources.reduce(0) { count, source in count + source.store.read { source.store.liveCount } })
            summary = L10n.text("footer.recent", count)
        } else {
            summary = L10n.text(result.sortedCount < result.total ? "footer.partial" : "footer.results", Presentation.countText(result.total), Presentation.elapsedText(result.elapsedMs))
        }
        if stateView == nil && results.selectedCount > 1 {
            footer.text = L10n.text("footer.selected", Presentation.countText(results.selectedCount), summary)
        } else {
            footer.text = summary
        }
    }
    func prepareSnapshot(state: String, query: String, options: SearchOptions, store: IndexStore?, selection: Int, additionalSources: [SearchSource] = [], additionalOnly: Bool = false) throws {
        _ = view
        searchField.text = state == "recent" ? "" : query; filters.options = options
        setBrowsing(false)
        if state == "indexing" {
            setState(.indexing); indexing.updateCount(1_234_567); searchField.indexing = true
            footer.text = L10n.text("footer.indexing", Presentation.countText(1_234_567)); return
        }
        if additionalOnly || additionalSearchProvider?.isEnabled == true {
            if additionalOnly { filters.select(FilterBar.names.count, notify: false); refreshAdditionalFilter() }
            _ = generation.next(); pendingNewSearch = nil
            let query = Query.parse(searchField.text, store: store)
            let sources = additionalOnly ? [] : store.map { [SearchSource(id: "startup", displayName: "", isOnline: true, store: $0)] + additionalSources } ?? additionalSources
            let files: SearchPresentation
            if sources.isEmpty { files = SearchPresentation(query: query, options: options, additionalOnly: additionalOnly) }
            else if let found = MultiSearcher.search(query, options: options, in: sources) {
                let hits = supplementaryProvider?.prepareSearch(query, options: options, sources: sources, isCancelled: { false })() ?? []
                files = hits.isEmpty ? SearchPresentation(found) : SearchPresentation(found).supplement(hits, options: options)
            } else { throw SnapshotError.failed("Cannot search snapshot index") }
            let began = CFAbsoluteTimeGetCurrent()
            let items = additionalOnly || options.filter == .all ? try additionalSearchProvider?.prepareSearch(query, isAdditionalTabOnly: additionalOnly, isCancelled: { false })() ?? [] : []
            diagnostics = query.diagnostics; present(files.including(items, options: options, elapsedMs: (CFAbsoluteTimeGetCurrent() - began) * 1000), selection: selection); return
        }
        if let store, let supplementaryProvider {
            let sources = [SearchSource(id: "startup", displayName: "", isOnline: true, store: store)] + additionalSources
            let query = Query.parse(searchField.text, store: store)
            let hits = supplementaryProvider.prepareSearch(query, options: options, sources: sources, isCancelled: { false })()
            guard let found = MultiSearcher.search(query, options: options, in: sources) else { throw SnapshotError.failed("Cannot search snapshot index") }
            diagnostics = query.diagnostics; present(SearchPresentation(found).supplement(hits, options: options), selection: selection); return
        }
        func mergingSnapshotAppHits(_ base: SearchPresentation, query: Query, sources: [SearchSource]) -> SearchPresentation {
            guard !query.isEmpty, !sources.isEmpty else { return base }
            appSemanticIndex.rebuildSync(sources: sources)
            let appHits = appSemanticIndex.search(query, options: options, sources: sources)
            return appHits.isEmpty ? base : base.mergingAppHits(appHits, options: options)
        }
        if let store, !additionalSources.isEmpty {
            let sources = [SearchSource(id: "startup", displayName: "", isOnline: true, store: store)] + additionalSources
            let parsedQuery = Query.parse(searchField.text, store: store)
            if let found = MultiSearcher.search(parsedQuery, options: options, in: sources) {
                diagnostics = found.query.diagnostics
                present(mergingSnapshotAppHits(SearchPresentation(found), query: parsedQuery, sources: sources), selection: selection)
                return
            }
        }
        let parsedQuery = Query.parse(searchField.text, store: store)
        guard let store, let found = Searcher.search(parsedQuery, options: options, in: store) else { throw SnapshotError.failed("Cannot search snapshot index") }
        diagnostics = parsedQuery.diagnostics
        snapshotNoAccess = state == "no-access"
        let source = SearchSource(id: "startup", displayName: "", isOnline: true, store: store)
        present(mergingSnapshotAppHits(SearchPresentation(found), query: parsedQuery, sources: [source]), selection: selection)
        if state == "syntax" { toggleSyntax(true) }
        if state == "toast", let item = results.selectedItem { footer.showToast(.copiedPath, value: item.path, snapshot: true) }
        if state == "empty" {
            setState(.empty)
            footer.text = L10n.text("footer.results", Presentation.countText(0), Presentation.elapsedText(found.elapsedMs))
        }
    }
    private var selectedURL: URL? {
        guard stateView == nil else { return nil }
        return results.selectedItem.map { URL(fileURLWithPath: $0.path) }
    }
    private func isItemOnline(_ item: ResultItem) -> Bool {
        let current = searchSources.first { $0.id == item.source.id }
        guard item.source.isOnline && (snapshot || current?.isOnline == true) else { return false }
        return snapshot || current?.store === item.source.store
    }
    private func onlineSelectedItems() -> [ResultItem] {
        let items = results.selectedItems
        guard !items.isEmpty else { return [] }
        let online = items.filter(isItemOnline)
        if online.isEmpty, let offline = items.first(where: { !isItemOnline($0) }) {
            let current = searchSources.first { $0.id == offline.source.id }
            if !offline.source.isOnline || (!snapshot && current?.isOnline != true) {
                footer.warning = true; footer.actionable = false
                footer.text = L10n.text("source.unavailable", offline.source.displayName)
            }
        }
        return online
    }
    func handleKey(_ event: NSEvent) -> Bool {
        if (view.window as? SearchPanel)?.hiding == true { return true }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let modifiers = flags.intersection([.command, .control, .option, .shift])
        let command = flags.contains(.command), shift = flags.contains(.shift)
        if searchField.editor.hasMarkedText() { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // A nonactivating panel has no Edit menu to dispatch text shortcuts.
        if (modifiers == .command || modifiers == [.command, .shift]), key == "z",
           let editor = searchField.input.currentEditor() as? NSTextView {
            if modifiers.contains(.shift) { editor.undoManager?.redo() } else { editor.undoManager?.undo() }
            return true
        }
        if modifiers == .command, let editor = searchField.input.currentEditor() {
            switch key {
            case "a": editor.selectAll(nil); setBrowsing(false); return true
            case "c" where !quickLook.isVisible && editor.selectedRange.length > 0: editor.copy(nil); return true
            case "x": editor.cut(nil); return true
            case "v": editor.paste(nil); return true
            default: break
            }
        }
        if command && event.keyCode == 44 { toggleSyntax(); return true }
        if syntaxVisible && event.keyCode == 53 { toggleSyntax(false); return true }
        if syntaxVisible { return false }
        if [126, 125, 116, 121, 115, 119].contains(event.keyCode) { setBrowsing(true) }
        if event.keyCode == 49 && modifiers.isEmpty && quickLook.isVisible {
            quickLook.close(); return true
        }
        if event.keyCode == 49 && modifiers.isEmpty && (browsingResults || searchField.text.isEmpty) && previewWithSpace {
            previewSelected(); return true
        }
        switch event.keyCode {
        case 115: results.select(0, extendingSelection: shift, repeatKey: event.isARepeat); return true
        case 119: results.select((results.result?.count ?? 1) - 1, extendingSelection: shift, repeatKey: event.isARepeat); return true
        case 126:
            if command { results.select(0, extendingSelection: shift, repeatKey: event.isARepeat) }
            else { results.move(-1, extendingSelection: shift, repeatKey: event.isARepeat) }
            return true
        case 125:
            if command { results.select((results.result?.count ?? 1) - 1, extendingSelection: shift, repeatKey: event.isARepeat) }
            else { results.move(1, extendingSelection: shift, repeatKey: event.isARepeat) }
            return true
        case 116: results.page(-1, extendingSelection: shift, repeatKey: event.isARepeat); return true
        case 121: results.page(1, extendingSelection: shift, repeatKey: event.isARepeat); return true
        case 36, 76: if command { revealSelected() } else { openSelected() }; return true
        case 48:
            if modifiers.isEmpty && searchField.acceptGhostSuggestion() {
                setBrowsing(false); updateGhostSuggestion(); startSearch(); return true
            }
            filters.cycle(shift ? -1 : 1); return true
        case 124 where modifiers.isEmpty:
            if let editor = searchField.input.currentEditor(),
               editor.selectedRange.location == (editor.string as NSString).length,
               editor.selectedRange.length == 0,
               searchField.acceptGhostSuggestion() {
                setBrowsing(false); updateGhostSuggestion(); startSearch(); return true
            }
            if (browsingResults || searchField.text.isEmpty),
               let folder = results.selectedAdditional, folder.isFolder, let scope = folder.folderScope {
                enterAdditionalFolder(scope); return true
            }
            return false
        case 123 where modifiers.isEmpty:
            if searchField.text.isEmpty && exitAdditionalFolder() { return true }
            if !searchField.text.isEmpty { setBrowsing(false) }
            return false
        case 51 where modifiers.isEmpty:
            if searchField.text.isEmpty && exitAdditionalFolder() { return true }
            return false
        case 53:
            handleEscape()
            return true
        case 51 where command:
            // While actively editing search text (not browsing results, or when the
            // field editor has a selection or mid-string caret), Command+Delete belongs
            // to native text editing so it never accidentally trashes a file.
            let responder = view.window?.firstResponder
            let editingText = (responder as? NSText)?.isEditable == true || (responder as? NSTextField)?.isEditable == true
            if editingText {
                let editor = searchField.input.currentEditor()
                let hasSearchText = !searchField.text.isEmpty
                let activeEditRange = editor.map {
                    $0.selectedRange.length > 0 || $0.selectedRange.location < ($0.string as NSString).length
                } ?? false
                if activeEditRange || (!browsingResults && hasSearchText) {
                    return false
                }
            }
            // Keep offline-source feedback, but never pass an outdated selection to the recycler.
            let online = onlineSelectedItems()
            if !online.isEmpty && mayTrashDisplayedResults { trash(online) }
            return true
        default: break
        }
        guard command else { return false }
        switch key {
        case "y": previewSelected(); return true
        case "p" where modifiers == .command: togglePreviewPane(); return true
        case "t" where modifiers == .command: openSelectedInTerminal(); return true
        case "e" where modifiers == .command: openSelectedInEditor(); return true
        case "d" where modifiers == .command: toggleBookmarkCurrentQuery(); return true
        case "k" where flags.intersection([.control, .option, .shift]).isEmpty:
            searchField.clearText(); return true
        case "c":
            if modifiers == [.command, .option] { copyPaths(); return true }
            if modifiers == [.command, .shift] { copyNames(); return true }
            if modifiers == .command {
                copyFiles(); return true
            }
            return false
        case "w": hidePanel?(); return true
        case "q" where modifiers == .command: onQuit?(); return true
        case ",": onSettings?(); return true
        case "1"..."9": filters.selectShortcut(key); return true
        default: return false
        }
    }
    private func existingOnlineURLs() -> (online: [ResultItem], urls: [URL])? {
        let online = onlineSelectedItems()
        guard !online.isEmpty else { return nil }
        let urls = online.map { URL(fileURLWithPath: $0.path) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { NSSound.beep(); return nil }
        return (online, urls)
    }
    private func openSelected() {
        if results.selectedCount <= 1, let item = results.selectedAdditional {
            if item.isFolder, let scope = item.folderScope {
                enterAdditionalFolder(scope)
                return
            }
            performAdditional(item, kind: .open); return
        }
        guard stateView == nil, (view.window as? SearchPanel)?.hiding != true, existingOnlineURLs() != nil else { return }
        results.pressOpen { [weak self] in
            guard let self, let (_, stillOnline) = self.existingOnlineURLs() else { return }
            var opened = false
            for url in stillOnline where self.openURL(url) {
                opened = true
                if !self.snapshot { self.frecency.record(path: url.path) }
            }
            if opened { self.hidePanel?() } else { NSSound.beep() }
        }
    }
    private func revealSelected() {
        guard stateView == nil, let (_, urls) = existingOnlineURLs() else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        hidePanel?()
    }
    private func openSelectedInTerminal() {
        guard stateView == nil, let item = onlineSelectedItems().first else { return }
        let isDir = item.flags & SiftFlag.dir != 0 && item.flags & SiftFlag.package == 0
        if DeveloperActions.openInTerminal(path: item.path, isDirectory: isDir) {
            if !snapshot { frecency.record(path: item.path) }
            hidePanel?()
        } else { NSSound.beep() }
    }
    private func openSelectedInEditor() {
        guard stateView == nil else { return }
        let online = onlineSelectedItems()
        guard !online.isEmpty else { return }
        let urls = online.map { URL(fileURLWithPath: $0.path) }
        if DeveloperActions.openInEditor(urls: urls) {
            if !snapshot { for url in urls { frecency.record(path: url.path) } }
            hidePanel?()
        } else { NSSound.beep() }
    }
    private func toggleBookmarkCurrentQuery() {
        guard !snapshot else { return }
        let trimmed = searchField.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { NSSound.beep(); return }
        let saved = savedSearches.toggle(trimmed)
        searchField.hasRecentQueries = !recentQueries.entries.isEmpty || !savedSearches.entries.isEmpty
        footer.showToast(saved ? .savedQuery : .removedSavedQuery, value: trimmed)
    }
    func handleEscape() {
        if syntaxVisible { toggleSyntax(false); return }
        if quickLook.isVisible { quickLook.close(); return }
        if exitAdditionalFolder() { return }
        hidePanel?()
    }
    private func previewSelected() {
        if quickLook.isVisible { quickLook.close(); return }
        guard stateView == nil, existingOnlineURLs() != nil else { return }
        recordCurrentQuery(); quickLook.toggle()
    }
    private func copyFiles() {
        if results.selectedCount <= 1, let item = results.selectedAdditional { performAdditional(item, kind: .copy); return }
        guard stateView == nil, let (online, urls) = existingOnlineURLs() else { return }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(urls as [NSURL]) else { NSSound.beep(); return }
        recordCurrentQuery()
        if urls.count == 1, let first = online.first(where: { $0.path == urls[0].path }) {
            footer.showToast(.copiedFile, value: first.name)
        } else {
            footer.showToast(.copiedFiles, value: Presentation.countText(urls.count))
        }
    }
    private func copyText(field: (ResultItem) -> String, singleToast: ToastKind, multiToast: ToastKind) {
        if results.selectedCount <= 1, let item = results.selectedAdditional { performAdditional(item, kind: .copyName); return }
        guard stateView == nil else { return }
        let items = results.selectedItems
        guard !items.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(items.map(field).joined(separator: "\n"), forType: .string)
        recordCurrentQuery()
        footer.showToast(items.count == 1 ? singleToast : multiToast,
                         value: items.count == 1 ? field(items[0]) : Presentation.countText(items.count))
    }
    private func copyPaths() { copyText(field: \.path, singleToast: .copiedPath, multiToast: .copiedPaths) }
    private func copyNames() { copyText(field: \.name, singleToast: .copiedName, multiToast: .copiedNames) }
    private static func canonicalParentPath(_ url: URL) -> String {
        url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
    }
    private struct TrashFileIdentity: Equatable {
        let device: dev_t, inode: ino_t, generation: UInt32
        let birthSeconds: Int, birthNanoseconds: Int
        init?(_ path: String) {
            var info = stat()
            // The object recycled is the directory entry, not the destination of a symlink.
            guard path.withCString({ lstat($0, &info) }) == 0 else { return nil }
            device = info.st_dev; inode = info.st_ino; generation = info.st_gen
            birthSeconds = info.st_birthtimespec.tv_sec; birthNanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    private struct TrashMenuTarget {
        let row: Int, item: ResultItem, file: TrashFileIdentity
    }

    /// Both keyboard and context actions must target the search actually displayed. A
    /// refresh may have been deferred by mouse tracking even after its worker finished.
    private var mayTrashDisplayedResults: Bool {
        !filters.additionalSelected && displayedSearchIsSettled
    }

    private var displayedSearchIsSettled: Bool {
        guard stateView == nil, pendingNewSearch == nil, !results.hasDeferredContentChange, let shown = results.result,
              !searchField.editor.hasMarkedText() else { return false }
        let options = currentSearchOptions
        let input = searchField.text
        let query = shown.query
        guard shown.matchesSearch(query: query, options: options, additionalOnly: filters.additionalSelected),
              query.raw == Query.normalizePaste(input) else { return false }
        // Existing pasted paths containing spaces can switch between path and token
        // semantics, even when the normalized display text does not change.
        if Query.mayBeSpacedPath(query.raw) {
            return query.clauses == editingQuery(store: shown.store).clauses
        }
        return true
    }

    private func trashFromMenu(_ sender: NSMenuItem) {
        guard mayTrashDisplayedResults,
              let targets = sender.representedObject as? [TrashMenuTarget], !targets.isEmpty else { return }
        for target in targets {
            guard let current = results.item(at: target.row), current.source.id == target.item.source.id,
                  current.source.store === target.item.source.store, current.id == target.item.id,
                  current.path.utf8.elementsEqual(target.item.path.utf8), isItemOnline(current),
                  TrashFileIdentity(target.item.path) == target.file else { return }
        }
        // Never substitute the live selection for the items the menu was opened on.
        trash(targets.map(\.item))
    }

    private func trash(_ online: [ResultItem]) {
        guard stateView == nil, !online.isEmpty else { return }
        var targets: [(item: ResultItem, url: URL)] = []
        for item in online {
            let url = URL(fileURLWithPath: item.path)
            // Recycling removes a directory entry; a dangling link still exists as an entry.
            guard TrashFileIdentity(item.path) != nil else { continue }
            if trashing.insert(url).inserted { targets.append((item, url)) }
        }
        guard !targets.isEmpty else { NSSound.beep(); return }
        let urls = targets.map(\.url)
        recycleItems(urls) { [weak self] recycledURLs, error in
            let finish = { [weak self] in
                guard let self else { return }
                for url in urls { self.trashing.remove(url) }
                let succeeded: [(item: ResultItem, url: URL)]
                if error == nil {
                    succeeded = targets
                } else {
                    let recycledPaths = Set(recycledURLs.keys.map(Self.canonicalParentPath))
                    succeeded = targets.filter { target in
                        recycledURLs[target.url] != nil
                            || recycledPaths.contains(Self.canonicalParentPath(target.url))
                    }
                }
                let failedCount = targets.count - succeeded.count
                if !succeeded.isEmpty {
                    self.cache.removeAll()
                    self.queue.async { [weak self] in self?.sourceCaches.values.forEach { $0.removeAll() } }
                    if let current = self.results.result,
                       let pruned = current.removingFiles(matching: succeeded.map { ($0.item.source.id, $0.item.source.store, $0.item.id) }) {
                        self.results.refresh(pruned, applyingAvailabilityImmediately: true)
                    }
                    self.quickLook.refresh()
                    if self.selectedURL == nil { self.quickLook.close() }
                }
                if failedCount == 0 {
                    if succeeded.count == 1 {
                        self.footer.showToast(.trashed, value: succeeded[0].item.name)
                    } else {
                        self.footer.showToast(.trashedItems, value: Presentation.countText(succeeded.count))
                    }
                } else {
                    NSSound.beep()
                    self.footer.warning = true
                    if succeeded.isEmpty {
                        self.footer.text = targets.count == 1
                            ? L10n.text("trash.failedSingle", targets[0].item.name)
                            : L10n.text("trash.failed", Presentation.countText(failedCount))
                    } else {
                        self.footer.text = L10n.text("trash.partialFailed", Presentation.countText(succeeded.count), Presentation.countText(failedCount))
                    }
                }
            }
            if Thread.isMainThread { finish() } else { DispatchQueue.main.async(execute: finish) }
        }
    }
    private func performAdditional(_ item: AdditionalSearchItem, kind: AdditionalSearchAction.Kind) {
        guard displayedSearchIsSettled, additionalSearchProvider?.isEnabled == true,
              let action = item.actions.first(where: { $0.kind == kind }) else { return }
        let perform = { [weak self] in
            guard let self, self.results.selectedAdditional?.id == item.id, self.additionalSearchProvider?.isEnabled == true else { return }
            self.runAdditional(action)
        }
        if kind == .open { results.pressOpen(perform) } else { perform() }
    }
    private func runAdditional(_ action: AdditionalSearchAction) {
        guard additionalSearchProvider?.isEnabled == true, displayedSearchIsSettled else { return }
        action.perform { [weak self] success in
            guard let self else { return }
            if success { if action.kind == .open { self.hidePanel?() } }
            else { self.footer.warning = true; self.footer.text = L10n.text("search.actionFailed") }
        }
    }
    private struct AdditionalMenuTarget {
        let result: SearchPresentation, itemID: String, action: AdditionalSearchAction
    }
    @objc private func additionalContextAction(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? AdditionalMenuTarget,
              results.result === target.result, target.result.index(additionalID: target.itemID) != nil else { return }
        runAdditional(target.action)
    }
    @objc private func openAdditionalFolderAction(_ sender: NSMenuItem) {
        guard let scope = sender.representedObject as? String else { return }
        enterAdditionalFolder(scope)
    }
    private func contextMenu() -> NSMenu {
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false
        if results.selectedCount <= 1, let selected = results.selectedAdditional {
            if selected.isFolder, let scope = selected.folderScope {
                let item = NSMenuItem(title: L10n.text("topicsOpenFolder"), action: #selector(openAdditionalFolderAction(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = scope; menu.addItem(item)
                return menu
            }
            if let shown = results.result {
                for action in selected.actions {
                    let item = NSMenuItem(title: action.title, action: #selector(additionalContextAction(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = AdditionalMenuTarget(result: shown, itemID: selected.id, action: action)
                    item.isEnabled = displayedSearchIsSettled
                    menu.addItem(item)
                }
            }
            return menu
        }
        let rows = results.selectedRows.compactMap { row in results.item(at: row).map { (row, $0) } }
        let items = rows.map(\.1)
        let count = items.count
        let anyOnline = items.contains(where: { $0.source.isOnline })
        let countText = Presentation.countText(count)
        let definitions: [(tag: Int, title: String, key: String, modifiers: NSEvent.ModifierFlags, enabled: Bool)] = [
            (0, count > 1 ? L10n.text("ctx.openItems", countText) : L10n.text("ctx.open"), "", [], anyOnline),
            (1, L10n.text("ctx.reveal"), "", [], anyOnline),
            (8, L10n.text("ctx.openInTerminal"), "t", .command, anyOnline),
            (9, L10n.text("ctx.openInEditor"), "e", .command, anyOnline),
            (2, L10n.text("ctx.preview"), "", [], anyOnline),
            (10, L10n.text("ctx.togglePreviewPane"), "p", .command, true),
            (-1, "-", "", [], false),
            (3, count > 1 ? L10n.text("ctx.copyFiles", countText) : L10n.text("ctx.copyFile"), "c", .command, anyOnline),
            (4, count > 1 ? L10n.text("ctx.copyPaths", countText) : L10n.text("ctx.copyPath"), "c", [.command, .option], count > 0),
            (5, count > 1 ? L10n.text("ctx.copyNames", countText) : L10n.text("ctx.copyName"), "c", [.command, .shift], count > 0),
            (-1, "-", "", [], false),
            (7, count > 1 ? L10n.text("ctx.trashItems", countText) : L10n.text("ctx.trash"), "", [], anyOnline)
        ]
        for def in definitions {
            if def.tag < 0 { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: def.title, action: #selector(contextAction(_:)), keyEquivalent: def.key)
            item.keyEquivalentModifierMask = def.modifiers
            item.target = self; item.tag = def.tag; item.isEnabled = def.enabled
            if def.tag == 7 {
                let online = rows.filter { isItemOnline($0.1) }
                let targets = online.compactMap { row, result in
                    TrashFileIdentity(result.path).map { TrashMenuTarget(row: row, item: result, file: $0) }
                }
                item.isEnabled = mayTrashDisplayedResults && !targets.isEmpty && targets.count == online.count
                if item.isEnabled { item.representedObject = targets }
            }
            menu.addItem(item)
        }
        if count == 1, let folder = items.first, folder.kind == 1 {
            let item = NSMenuItem(title: L10n.text("ctx.searchInFolder"), action: #selector(searchInFolderAction(_:)), keyEquivalent: "")
            item.target = self; item.isEnabled = folder.source.isOnline && !folder.path.contains("\"")
            menu.insertItem(item, at: 2)
        } else if count == 1, let app = items.first, app.kind == 2, app.source.isOnline {
            let item = NSMenuItem(title: L10n.text("ctx.setAppAliases"), action: #selector(editAppAliasesAction(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = app.path
            menu.insertItem(item, at: 2)
        }
        return menu
    }
    @objc private func editAppAliasesAction(_ sender: NSMenuItem) {
        guard let item = results.selectedItem, item.kind == 2, item.source.isOnline else { return }
        presentAppAliasEditor(appName: item.name, appPath: item.path)
    }
    func presentAppAliasEditor(appName: String, appPath: String) {
        let displayName = appName.hasSuffix(".app") ? String(appName.dropLast(4)) : appName
        let bundleID = AppAliasStore.bundleIdentifier(atAppPath: appPath)
        let current = appAliases.aliases(bundleID: bundleID, path: appPath)

        let alert = NSAlert()
        alert.messageText = L10n.text("appAlias.dialogTitle", displayName)
        alert.informativeText = L10n.text("appAlias.dialogHint")
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.text("action.save"))
        alert.addButton(withTitle: L10n.text("action.cancel"))

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = L10n.text("appAlias.placeholder")
        field.stringValue = AppAliasStore.formatAliases(current)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        presentingDialog = true
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            self.presentingDialog = false
            if response == .alertFirstButtonReturn {
                let parsed = AppAliasStore.parseAliases(field.stringValue)
                self.appAliases.setAliases(parsed, bundleID: bundleID, appName: displayName, appPath: appPath)
                self.appSemanticIndex.rebuildSync(sources: self.searchSources)
                if !self.searchField.text.isEmpty { self.startSearch(preserveSelection: true) }
            }
            self.view.window?.makeKeyAndOrderFront(nil)
            self.searchField.focus()
        }
        if let window = view.window {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }
    @objc private func searchInFolderAction(_ sender: NSMenuItem) { searchInSelectedFolder() }
    private func searchInSelectedFolder() {
        guard stateView == nil, let item = results.selectedItem, item.kind == 1,
              !item.path.contains("\""), !onlineSelectedItems().isEmpty else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory), isDirectory.boolValue else { NSSound.beep(); return }
        recordCurrentQuery()
        searchField.text = "path:\"\(item.path)/\""
        setBrowsing(false); searchField.focus(selectAll: true); startSearch()
    }
    private func recordCurrentQuery() {
        guard !snapshot else { return }
        recentQueries.add(searchField.text)
        searchField.hasRecentQueries = !recentQueries.entries.isEmpty || !savedSearches.entries.isEmpty
    }
    private func showRecentQueries() {
        guard !recentQueries.entries.isEmpty || !savedSearches.entries.isEmpty else { return }
        recentMenu().popUp(positioning: nil, at: NSPoint(x: searchField.bounds.width - 72, y: searchField.bounds.maxY), in: searchField)
    }
    func recentMenu() -> NSMenu {
        let menu = NSMenu(); menu.delegate = self
        let current = searchField.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty {
            let isSaved = savedSearches.contains(current)
            let toggle = NSMenuItem(title: L10n.text(isSaved ? "search.removeSaved" : "search.saveCurrent", current), action: #selector(toggleCurrentSavedQuery(_:)), keyEquivalent: "")
            toggle.target = self; menu.addItem(toggle)
            menu.addItem(.separator())
        }
        let saved = savedSearches.entries
        if !saved.isEmpty {
            let header = NSMenuItem(title: L10n.text("search.savedQueries"), action: nil, keyEquivalent: "")
            header.isEnabled = false; menu.addItem(header)
            for query in saved {
                let item = NSMenuItem(title: "★ " + query, action: #selector(reuseRecentQuery(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = query; menu.addItem(item)
            }
            if !recentQueries.entries.isEmpty { menu.addItem(.separator()) }
        }
        for query in recentQueries.entries {
            let item = NSMenuItem(title: query, action: #selector(reuseRecentQuery(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = query; menu.addItem(item)
        }
        if !recentQueries.entries.isEmpty {
            menu.addItem(.separator())
            let clear = NSMenuItem(title: L10n.text("search.clearRecentQueries"), action: #selector(clearRecentQueries(_:)), keyEquivalent: "")
            clear.target = self; menu.addItem(clear)
        }
        return menu
    }
    @objc private func toggleCurrentSavedQuery(_ item: NSMenuItem) { toggleBookmarkCurrentQuery() }
    @objc private func reuseRecentQuery(_ item: NSMenuItem) {
        guard let query = item.representedObject as? String else { return }
        recentQueries.add(query)
        searchField.text = query; setBrowsing(false); searchField.focus(selectAll: true); startSearch()
    }
    @objc private func clearRecentQueries(_ item: NSMenuItem) {
        recentQueries.clear(); searchField.hasRecentQueries = !savedSearches.entries.isEmpty
    }
    @objc private func contextAction(_ item: NSMenuItem) {
        switch item.tag {
        case 0: openSelected(); case 1: revealSelected(); case 2: previewSelected()
        case 3: copyFiles(); case 4: copyPaths(); case 5: copyNames()
        case 7: trashFromMenu(item); case 8: openSelectedInTerminal(); case 9: openSelectedInEditor()
        case 10: togglePreviewPane(); default: break
        }
    }
    func menuWillOpen(_ menu: NSMenu) { menuTracking = true }
    func menuDidClose(_ menu: NSMenu) { menuTracking = false; hideIfInactive() }
    private func hideIfInactive() {
        if view.window?.isKeyWindow == false && !quickLook.isVisible && !menuTracking && !dragging && !presentingDialog { hidePanel?() }
    }
    func windowDidResignKey(_ notification: Notification) {
        // Quick Look visibility settles after the key-window transition.
        DispatchQueue.main.async { [weak self] in self?.hideIfInactive() }
    }
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        (client as? NSTextField) === searchField.input ? searchField.editor : nil
    }
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { !(quickLook.selectedURLs?().isEmpty ?? (selectedURL == nil)) }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { quickLook.begin(panel) }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { quickLook.end(panel) }
}
