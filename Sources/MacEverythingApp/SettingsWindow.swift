import AppKit
import SwiftUI
import ServiceManagement
import Carbon
import UniformTypeIdentifiers
import MacEverythingCore

final class SettingsModel: ObservableObject {
    @Published private(set) var language: AppLanguage
    @Published var launchAtLogin: Bool
    @Published private(set) var showMenuBarItem: Bool
    let topics: AITopicManager
    let update: UpdateManager
    let appAliases: AppAliasStore
    private var languageObserver: NSObjectProtocol?
    private var aliasObserver: NSObjectProtocol?
    private let languageDefaults: UserDefaults
    private var coverageExplanation: CoverageExplanation?
    private let snapshot: Bool
    private let preferences: UserDefaults
    @Published var loginError: String?
    @Published var previewWithSpace: Bool
    @Published var showPreviewPane: Bool
    @Published var mcpEnabled: Bool
    @Published var mcpRunning = false
    @Published var excludedExtensionsText: String
    @Published var pinyinEnabled: Bool
    @Published var excludedPaths: [String]
    @Published var appAliasEntries: [AppAliasEntry] = []
    @Published var keyCode: UInt32
    @Published var modifiers: UInt32
    @Published var indexDependencyDirs: Bool
    @Published var indexPackageContents: Bool
    @Published var indexUserLibrary: Bool
    @Published var indexSystemDirs: Bool
    @Published var includeCoreServicesApps: Bool
    @Published var includeTrashAndCaches: Bool
    @Published var indexDiskImages: Bool
    @Published var recording = false
    @Published var shortcutError: String?
    @Published var coverage = CoverageStats()
    @Published var explanation: String?
    @Published var expandedCoverage: Set<String> = []
    @Published var indexedCount = 0
    @Published var scanDate: Date?
    @Published var granted = false
    @Published var rebuilding = false
    weak var manager: IndexManager?
    var externalDrives: ExternalDriveCatalogReading?
    private var disconnectedDriveName: String?
    var additionalSources: (() -> [SearchSource])?
    private var inspectionGeneration = 0
    var onConfigChange: (() -> Void)?
    var onPermissionChange: ((Bool) -> Bool)?
    var onPinyinChange: (() -> Void)?
    var onMenuBarItemChange: ((Bool) -> Void)?
    var onPreviewPaneChange: ((Bool) -> Void)?
    var onDiskImagesChange: (() -> Void)?
    var onMCPChange: ((Bool) -> Void)?
    var mcpRunningProvider: (() -> Bool)?
    var suspendHotKey: (() -> Void)?
    var registerHotKey: ((UInt32, UInt32) -> Bool)?
    var onContentChange: (() -> Void)?
    var onQuit: (() -> Void)?
    private let snapshotStore: IndexStore?
    private var keyMonitor: Any?
    private var timer: Timer?

    init(snapshotStore: IndexStore? = nil, snapshot: Bool = false, languageDefaults: UserDefaults = .standard, preferences: UserDefaults = .standard, topics: AITopicManager? = nil, appAliases: AppAliasStore? = nil) {
        self.topics = topics ?? AITopicManager(defaults: preferences)
        self.appAliases = appAliases ?? AppAliasStore(fileURL: snapshot ? nil : AppAliasStore.defaultURL)
        self.snapshot = snapshot
        self.preferences = preferences
        self.languageDefaults = languageDefaults
        self.language = L10n.language
        self.update = snapshot ? UpdateManager(snapshot: true) : .shared
        launchAtLogin = snapshot ? false : LoginItemManager.isEnabled
        showMenuBarItem = preferences.object(forKey: "showMenuBarItem") as? Bool ?? true
        if !snapshot { SettingsPreferences.register() }
        let defaults = UserDefaults.standard
        indexDependencyDirs = !snapshot && defaults.bool(forKey: "indexDependencyDirs")
        indexPackageContents = !snapshot && defaults.bool(forKey: "indexPackageContents")
        indexUserLibrary = !snapshot && defaults.bool(forKey: "indexUserLibrary")
        indexSystemDirs = !snapshot && defaults.bool(forKey: "indexSystemDirs")
        includeCoreServicesApps = !snapshot && defaults.bool(forKey: "includeCoreServicesApps")
        includeTrashAndCaches = !snapshot && defaults.bool(forKey: "includeTrashAndCaches")
        indexDiskImages = !snapshot && defaults.bool(forKey: "indexDiskImages")
        previewWithSpace = snapshot ? true : (preferences.object(forKey: "previewWithSpace") as? Bool ?? true)
        showPreviewPane = snapshot ? false : (preferences.object(forKey: "showPreviewPane") as? Bool ?? true)
        mcpEnabled = snapshot ? false : (preferences.object(forKey: "mcpServerEnabled") as? Bool ?? true)
        excludedExtensionsText = snapshot ? "" : (preferences.stringArray(forKey: "excludedExtensions") ?? []).joined(separator: " ")
        pinyinEnabled = snapshot ? true : defaults.bool(forKey: "pinyinEnabled")
        excludedPaths = snapshot ? [] : ExcludedFolders.adding(defaults.stringArray(forKey: "userExcludedPaths") ?? [], to: [])
        keyCode = snapshot ? Shortcut.defaultKeyCode : UInt32(clamping: defaults.integer(forKey: "hotKeyCode"))
        modifiers = snapshot ? Shortcut.defaultModifiers : UInt32(clamping: defaults.integer(forKey: "hotKeyModifiers"))
        self.snapshotStore = snapshotStore
        self.appAliasEntries = snapshot ? [] : self.appAliases.allEntries()
        aliasObserver = NotificationCenter.default.addObserver(forName: AppAliasStore.changed, object: self.appAliases, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.appAliasEntries = self.appAliases.allEntries()
            self.onContentChange?()
        }
        languageObserver = NotificationCenter.default.addObserver(forName: L10n.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.language = L10n.language
            self.shortcutError = L10n.relocalized(self.shortcutError)
            if let name = self.disconnectedDriveName { self.explanation = L10n.text("explain.disconnectedDrive", name) }
            else if let answer = self.coverageExplanation { self.explanation = L10n.explanation(answer) }
            self.onContentChange?()
        }
        refresh()
    }
    // Grouped Form owns scrolling; the content grows until the specified 600 pt cap.
    var contentHeight: CGFloat {
        min(600, 880 - (granted ? 30 : 0) + CGFloat(max(0, excludedPaths.count - 1)) * 32
            + (loginError == nil ? 0 : 40) + (shortcutError == nil ? 0 : 28))
    }
    func startRefreshing() {
        refresh(); timer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        t.tolerance = 0.5
        timer = t
    }
    func stopRefreshing() { timer?.invalidate(); timer = nil; cancelRecording() }
    func refresh() {
        let wasGranted = granted
        if !snapshot {
            let nextLogin = LoginItemManager.isEnabled
            if launchAtLogin != nextLogin { launchAtLogin = nextLogin }
        }
        let nextGranted = snapshot ? false : Permissions.hasFullDiskAccess()
        if granted != nextGranted { granted = nextGranted }
        let nextMcpRunning = snapshot ? false : (mcpRunningProvider?() ?? false)
        if mcpRunning != nextMcpRunning { mcpRunning = nextMcpRunning }
        let nextRebuilding = manager?.isRescanning == true || manager?.state == .scanning || manager?.state == .loading
        if rebuilding != nextRebuilding { rebuilding = nextRebuilding }
        var stats = CoverageStats()
        let nextCount: Int
        let nextScanDate: Date?
        if let store = snapshotStore ?? manager?.store {
            let values = store.read { (store.liveCount, store.scanFinishedAt, store.coverage) }
            stats = values.2
            nextCount = values.0
            nextScanDate = values.1 == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(values.1))
        } else { nextCount = 0; nextScanDate = nil }
        if indexedCount != nextCount { indexedCount = nextCount }
        if scanDate != nextScanDate { scanDate = nextScanDate }
        let extraSources = additionalSources?() ?? []
        for source in extraSources {
            var excludedTypes = CoverageStats()
            excludedTypes.buckets[.fileType] = source.store.read { source.store.coverage[.fileType] }
            stats.merge(excludedTypes)
        }
        if !snapshot { stats.refreshVolumes(excluding: Set(extraSources.filter(\.isOnline).map { $0.store.rootPath })) }
        if coverage != stats { coverage = stats }
        if wasGranted != granted {
            _ = onPermissionChange?(granted)
            onContentChange?()
        }
    }
    func checkFile(in window: NSWindow?) {
        guard let window else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let path = panel.url?.path else { return }
            self.check(path: path)
        }
    }
    func check(path: String) {
        // Capture extension state on the main thread before inspecting the filesystem.
        let allSources = additionalSources?() ?? []
        let sources = allSources, manager = manager
        let disconnected = externalDrives?.knownDrives.first { drive in
            !drive.isConnected && !allSources.contains { $0.id == drive.id }
                && (path == drive.path || path.hasPrefix(drive.path + "/"))
        }
        inspectionGeneration += 1
        let generation = inspectionGeneration
        DispatchQueue.global(qos: .utility).async {
            let answer = sources.lazy.compactMap { $0.explain(path: path) }.first ?? manager?.explain(path: path) ?? .pending
            DispatchQueue.main.async {
                guard generation == self.inspectionGeneration else { return }
                self.disconnectedDriveName = disconnected?.name
                self.coverageExplanation = answer
                self.explanation = disconnected.map { L10n.text("explain.disconnectedDrive", $0.name) } ?? L10n.explanation(answer)
            }
        }
    }
    func setLogin(_ enabled: Bool) {
        do {
            try LoginItemManager.setEnabled(enabled)
            loginError = nil
        } catch { loginError = error.localizedDescription }
        launchAtLogin = LoginItemManager.isEnabled
        onContentChange?()
    }
    func setShowMenuBarItem(_ enabled: Bool) {
        showMenuBarItem = enabled
        preferences.set(enabled, forKey: "showMenuBarItem")
        onMenuBarItemChange?(enabled)
    }
    func setPreviewWithSpace(_ enabled: Bool) {
        previewWithSpace = enabled
        preferences.set(enabled, forKey: "previewWithSpace")
    }
    func setShowPreviewPane(_ enabled: Bool) {
        showPreviewPane = enabled
        preferences.set(enabled, forKey: "showPreviewPane")
        onPreviewPaneChange?(enabled)
    }
    func setMCPEnabled(_ enabled: Bool) {
        mcpEnabled = enabled
        preferences.set(enabled, forKey: "mcpServerEnabled")
        onMCPChange?(enabled)
        mcpRunning = mcpRunningProvider?() ?? false
    }
    var everythingMode: Bool {
        indexDependencyDirs && indexPackageContents && indexUserLibrary && indexSystemDirs && includeCoreServicesApps && includeTrashAndCaches && indexDiskImages
    }
    func setEverythingMode(_ enabled: Bool) {
        let defaults = UserDefaults.standard
        indexDependencyDirs = enabled; indexPackageContents = enabled; indexUserLibrary = enabled; indexSystemDirs = enabled
        includeCoreServicesApps = enabled; includeTrashAndCaches = enabled; indexDiskImages = enabled
        for key in ["indexDependencyDirs", "indexPackageContents", "indexUserLibrary", "indexSystemDirs", "includeCoreServicesApps", "includeTrashAndCaches", "indexDiskImages"] {
            defaults.set(enabled, forKey: key)
        }
        onConfigChange?()
        onDiskImagesChange?()
        refresh()
    }
    func commitExcludedExtensions() {
        excludedExtensionsText = SettingsPreferences.setExcludedExtensions(excludedExtensionsText, in: preferences)
    }
    func setPinyin(_ enabled: Bool) {
        pinyinEnabled = enabled; UserDefaults.standard.set(enabled, forKey: "pinyinEnabled")
        onPinyinChange?()
    }
    func setLanguage(_ value: AppLanguage) { L10n.setLanguage(value, in: languageDefaults) }
    func setScope(_ key: String, _ enabled: Bool) {
        switch key {
        case "indexDependencyDirs": indexDependencyDirs = enabled
        case "indexPackageContents": indexPackageContents = enabled
        case "indexUserLibrary": indexUserLibrary = enabled
        case "indexSystemDirs": indexSystemDirs = enabled
        case "includeCoreServicesApps": includeCoreServicesApps = enabled
        case "includeTrashAndCaches": includeTrashAndCaches = enabled
        case "indexDiskImages":
            indexDiskImages = enabled
            UserDefaults.standard.set(enabled, forKey: key)
            onDiskImagesChange?(); refresh(); return
        default: preconditionFailure("Unknown scope key")
        }
        UserDefaults.standard.set(enabled, forKey: key)
        onConfigChange?(); refresh()
    }
    func addFolders(in window: NSWindow?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            self.setExcluded(ExcludedFolders.adding(panel.urls.map(\.path), to: self.excludedPaths))
        }
    }
    func removeFolder(_ path: String) { setExcluded(excludedPaths.filter { $0 != path }) }
    private func setExcluded(_ paths: [String]) {
        guard paths != excludedPaths else { return }
        excludedPaths = paths; UserDefaults.standard.set(paths, forKey: "userExcludedPaths")
        onConfigChange?(); onContentChange?()
    }
    func addAppAlias(in window: NSWindow?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let appName = url.deletingPathExtension().lastPathComponent
            self.editAppAlias(appName: appName, appPath: url.path, in: window)
        }
    }
    func editAppAlias(_ entry: AppAliasEntry, in window: NSWindow?) {
        editAppAlias(appName: entry.appName, appPath: entry.appPath, in: window)
    }
    func editAppAlias(appName: String, appPath: String, in window: NSWindow?) {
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

        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let parsed = AppAliasStore.parseAliases(field.stringValue)
            self.appAliases.setAliases(parsed, bundleID: bundleID, appName: displayName, appPath: appPath)
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }
    func removeAppAlias(_ entry: AppAliasEntry) {
        appAliases.removeEntry(key: entry.key)
    }
    func rebuild() {
        let grantedNow = snapshot ? granted : Permissions.hasFullDiskAccess()
        granted = grantedNow
        if onPermissionChange?(grantedNow) != true { manager?.rescan() }
        rebuilding = manager != nil
    }
    func beginRecording(in window: NSWindow?) {
        guard !recording, let window else { return }
        shortcutError = nil; recording = true; suspendHotKey?(); onContentChange?()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, self.recording, let window, event.window === window else { return event }
            self.record(event); return nil
        }
    }
    private func endRecording() {
        recording = false
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        onContentChange?()
    }
    func cancelRecording() {
        guard recording else { return }
        shortcutError = registerHotKey?(keyCode, modifiers) == true ? nil : L10n.text("settings.shortcutConflict")
        endRecording()
    }
    private func record(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) { cancelRecording(); return }
        let reset = event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)
        let code = reset ? Shortcut.defaultKeyCode : UInt32(event.keyCode)
        let mask = reset ? Shortcut.defaultModifiers : HotKey.carbonModifiers(event.modifierFlags)
        guard mask & UInt32(cmdKey | controlKey | optionKey) != 0 else {
            shortcutError = L10n.text("settings.shortcutModifier"); onContentChange?(); return
        }
        if registerHotKey?(code, mask) == true {
            keyCode = code; modifiers = mask
            UserDefaults.standard.set(Int(code), forKey: "hotKeyCode")
            UserDefaults.standard.set(Int(mask), forKey: "hotKeyModifiers")
            shortcutError = nil
        } else {
            _ = registerHotKey?(keyCode, modifiers)
            shortcutError = L10n.text("settings.shortcutConflict")
        }
        endRecording()
    }
    deinit {
        timer?.invalidate()
        if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) }
        if let aliasObserver { NotificationCenter.default.removeObserver(aliasObserver) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }
}

private struct UpdateSettingsRow: View {
    @ObservedObject var update: UpdateManager
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.text("update.auto"), isOn: $update.automatic)
                    Text(L10n.text("update.autoHint")).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(L10n.text("update.check")) { update.check() }.disabled(!update.canCheck)
            }
            Text(UpdateManager.current.version.text).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct LanguagePicker: NSViewRepresentable {
    @ObservedObject var model: SettingsModel
    final class Coordinator: NSObject {
        let model: SettingsModel
        init(_ model: SettingsModel) { self.model = model }
        @objc func selected(_ button: NSPopUpButton) {
            guard AppLanguage.allCases.indices.contains(button.indexOfSelectedItem) else { return }
            model.setLanguage(AppLanguage.allCases[button.indexOfSelectedItem])
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .small; button.font = .systemFont(ofSize: 12.5)
        button.target = context.coordinator; button.action = #selector(Coordinator.selected(_:))
        button.setAccessibilityIdentifier("settings.language")
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let titles = AppLanguage.allCases.map(\.title)
        if button.itemTitles != titles { button.removeAllItems(); button.addItems(withTitles: titles) }
        button.selectItem(at: AppLanguage.allCases.firstIndex(of: model.language)!)
        button.setAccessibilityLabel(L10n.text("settings.language"))
    }
}

private struct SettingsForm: View {
    @ObservedObject var model: SettingsModel
    var appExtension: ApplicationExtension?
    var externalDrives: ExternalDriveCatalog
    var window: () -> NSWindow?
    var body: some View {
        Form {
            Section(L10n.text("settings.general")) {
                HStack {
                    Text(L10n.text("settings.language")); Spacer()
                    LanguagePicker(model: model).frame(width: 140, height: 24)
                }
                UpdateSettingsRow(update: model.update).id(model.language)
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.text("settings.login"), isOn: Binding(get: { model.launchAtLogin }, set: model.setLogin))
                    if let error = model.loginError { hint(error).foregroundStyle(.red) }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.text("settings.showMenuBarItem"), isOn: Binding(get: { model.showMenuBarItem }, set: model.setShowMenuBarItem))
                    hint(L10n.text("settings.showMenuBarItemHint"))
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(L10n.text("settings.quitTitle")); Spacer()
                        Button(L10n.text("menu.quit"), role: .destructive) { model.onQuit?() }
                            .disabled(model.onQuit == nil)
                    }
                    hint(L10n.text("settings.quitHint"))
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(L10n.text("settings.shortcut")); Spacer()
                        ShortcutRecorder(model: model).frame(width: 120, height: 24)
                    }
                    if let error = model.shortcutError { hint(error).foregroundStyle(.red) }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.text("settings.pinyin"), isOn: Binding(get: { model.pinyinEnabled }, set: model.setPinyin))
                    hint(L10n.text("settings.pinyinHint"))
                }
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.text("settings.previewSpace"), isOn: Binding(get: { model.previewWithSpace }, set: model.setPreviewWithSpace))
                    hint(L10n.text("settings.previewSpaceHint"))
                }
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.text("settings.previewPane"), isOn: Binding(get: { model.showPreviewPane }, set: model.setShowPreviewPane))
                    hint(L10n.text("settings.previewPaneHint"))
                }
            }
            Section {
                if model.appAliasEntries.isEmpty {
                    Text(L10n.text("appAlias.empty")).foregroundStyle(.secondary)
                }
                ForEach(model.appAliasEntries) { entry in
                    HStack(spacing: 8) {
                        Image(nsImage: appIcon(for: entry.appPath))
                            .resizable()
                            .frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.appName).lineLimit(1)
                            Text(AppAliasStore.formatAliases(entry.aliases))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer()
                        Button(L10n.text("appAlias.edit")) { model.editAppAlias(entry, in: window()) }
                            .buttonStyle(.borderless)
                        Button { model.removeAppAlias(entry) } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                    }
                }
                Button(L10n.text("appAlias.add")) { model.addAppAlias(in: window()) }
            } header: { Text(L10n.text("appAlias.section")) }
              footer: { hint(L10n.text("appAlias.hint")) }
            Section(L10n.text("mcp.section")) {
                MCPSettingsView(model: model)
            }
            Section(L10n.text("settings.index")) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(L10n.text("settings.indexed")); Spacer()
                        Text(L10n.text("settings.items", Presentation.countText(model.indexedCount)))
                    }
                    if let date = model.scanDate {
                        hint(L10n.text("settings.scanDate", Presentation.dateText(date, now: Date(), calendar: .current, chinese: L10n.chinese)))
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("coverage.title")).font(.subheadline).foregroundStyle(.secondary)
                    coverageRow("noAccess", bucket: model.coverage[.noAccess])
                    if model.coverage.scopeCount > 0 {
                        DisclosureGroup(isExpanded: coverageBinding("scope")) {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(CoverageReason.allCases.filter { $0.scopeKey != nil && model.coverage[$0].count > 0 }, id: \.self) { reason in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(L10n.text("settings.scope." + reason.scopeKey!) + " · " + String(model.coverage[reason].count))
                                            .font(.footnote).foregroundStyle(.secondary)
                                        examples(model.coverage[reason])
                                    }
                                }
                            }
                            .padding(.top, 4).padding(.leading, 12).frame(maxWidth: .infinity, alignment: .leading)
                        } label: { Text(L10n.text("coverage.scope", String(model.coverage.scopeCount))).fixedSize(horizontal: false, vertical: true) }
                    }
                    coverageRow("userExcluded", bucket: model.coverage[.userExcluded])
                    coverageRow("fileType", bucket: model.coverage[.fileType])
                    coverageRow("cloud", bucket: model.coverage[.cloud])
                    coverageRow("volumes", bucket: model.coverage[.volumes])
                    Button(L10n.text("coverage.check")) { model.checkFile(in: window()) }
                    if let explanation = model.explanation { hint(explanation) }
                }
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(L10n.text("settings.permission")); Spacer()
                        Circle().fill(Color(nsColor: model.granted ? .systemGreen : .systemOrange)).frame(width: 8, height: 8)
                        Text(L10n.text(model.granted ? "settings.granted" : "settings.notGranted"))
                    }
                    if !model.granted { Button(L10n.text("settings.openPermissions"), action: Permissions.openSettings) }
                }
                Button(L10n.text(model.rebuilding ? "settings.rebuilding" : "settings.rebuild"), action: model.rebuild)
                    .disabled(model.rebuilding || model.manager == nil)
            }
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.text("settings.everythingMode"), isOn: Binding(get: { model.everythingMode }, set: model.setEverythingMode))
                    hint(L10n.text("settings.everythingModeHint"))
                }
                scopeRow("dependency", key: "indexDependencyDirs", enabled: model.indexDependencyDirs)
                scopeRow("packages", key: "indexPackageContents", enabled: model.indexPackageContents)
                scopeRow("library", key: "indexUserLibrary", enabled: model.indexUserLibrary)
                scopeRow("system", key: "indexSystemDirs", enabled: model.indexSystemDirs)
                scopeRow("coreServices", key: "includeCoreServicesApps", enabled: model.includeCoreServicesApps)
                scopeRow("trashCaches", key: "includeTrashAndCaches", enabled: model.includeTrashAndCaches)
                scopeRow("diskImages", key: "indexDiskImages", enabled: model.indexDiskImages)
            } header: { Text(L10n.text("settings.scope")) }
              footer: { hint(L10n.text("settings.scopeHint")) }
            Section(L10n.text("drivesTitle")) {
                ExternalDriveSettings(catalog: externalDrives, chinese: L10n.chinese, window: window)
            }
            Section(L10n.text("topicsTitle")) {
                AITopicSettings(manager: model.topics)
            }
            if let appExtension { appExtension.settingsSection(window: window) }
            Section {
                if model.excludedPaths.isEmpty { Text(L10n.text("settings.noExcluded")).foregroundStyle(.secondary) }
                ForEach(model.excludedPaths, id: \.self) { path in
                    HStack {
                        Text(Presentation.abbreviate(path: path, home: NSHomeDirectory())).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { model.removeFolder(path) } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                    }
                }
                Button(L10n.text("settings.addFolder")) { model.addFolders(in: window()) }
            } header: { Text(L10n.text("settings.excluded")) }
              footer: { hint(L10n.text("settings.excludedHint")) }
            Section {
                ExcludedExtensionsInput(model: model).frame(height: 24)
            } header: { Text(L10n.text("settings.excludedTypes")) }
              footer: { hint(L10n.text("settings.excludedTypesHint")) }
        }
        .formStyle(.grouped).toggleStyle(.switch)
        .frame(width: 540, height: model.contentHeight)
    }
    private func coverageBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { model.expandedCoverage.contains(key) }, set: { if $0 { model.expandedCoverage.insert(key) } else { model.expandedCoverage.remove(key) } })
    }
    @ViewBuilder private func coverageRow(_ key: String, bucket: CoverageBucket) -> some View {
        if bucket.count > 0 {
            DisclosureGroup(isExpanded: coverageBinding(key)) { examples(bucket).padding(.top, 4).padding(.leading, 12) }
                label: { Text(L10n.text("coverage." + key, String(bucket.count))).fixedSize(horizontal: false, vertical: true) }
        }
    }
    // Left-aligned, one line each; long paths truncate in the middle and show in full on hover.
    private func examples(_ bucket: CoverageBucket) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(bucket.examples, id: \.self) { path in
                Text(path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func scopeRow(_ name: String, key: String, enabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(L10n.text("settings.scope." + name), isOn: Binding(get: { enabled }, set: { model.setScope(key, $0) }))
            hint(L10n.text("settings.scope." + name + "Hint"))
        }
    }
    private func hint(_ text: String) -> some View { Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func appIcon(for path: String) -> NSImage {
        if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.icon(forFile: path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    @ObservedObject var model: SettingsModel
    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.onBegin = { [weak model, weak button] in model?.beginRecording(in: button?.window) }
        button.onCancel = { [weak model] in model?.cancelRecording() }
        return button
    }
    func updateNSView(_ button: RecorderButton, context: Context) {
        button.recording = model.recording
        button.title = model.recording ? L10n.text("settings.record") : Shortcut.symbols(keyCode: model.keyCode, modifiers: model.modifiers)
        button.needsDisplay = true
    }
}

private final class RecorderButton: NSButton {
    var recording = false
    var onBegin: (() -> Void)?, onCancel: (() -> Void)?
    init() {
        super.init(frame: .zero); isBordered = false
        font = .systemFont(ofSize: 12.5, weight: .medium)
        setButtonType(.momentaryPushIn)
        target = self; action = #selector(begin)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { true }
    @objc private func begin() { window?.makeFirstResponder(self); onBegin?() }
    override func mouseDown(with event: NSEvent) { begin() }
    override func keyDown(with event: NSEvent) { if event.keyCode == 49 || event.keyCode == 36 { begin() } else { super.keyDown(with: event) } }
    override func resignFirstResponder() -> Bool { onCancel?(); return super.resignFirstResponder() }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        NSColor.labelColor.withAlphaComponent(0.07).setFill(); path.fill()
        if recording {
            let pixel = 1 / (window?.backingScaleFactor ?? 2)
            NSColor.controlAccentColor.setStroke()
            let border = NSBezierPath(roundedRect: bounds.insetBy(dx: pixel / 2, dy: pixel / 2), xRadius: 6, yRadius: 6)
            border.lineWidth = pixel; border.stroke()
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font!, .foregroundColor: NSColor.labelColor]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The accessory app has no Edit menu to dispatch field-editor commands.
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.charactersIgnoringModifiers?.lowercased() == "z", modifiers == .command || modifiers == [.command, .shift],
           let editor = firstResponder as? NSTextView, editor.isFieldEditor, !editor.hasMarkedText() {
            if modifiers.contains(.shift) { editor.undoManager?.redo() } else { editor.undoManager?.undo() }
            return true
        }
        if modifiers == .command,
           let editor = firstResponder as? NSTextView, editor.isFieldEditor, !editor.hasMarkedText() {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": editor.selectAll(nil); return true
            case "c": editor.copy(nil); return true
            case "x": editor.cut(nil); return true
            case "v": editor.paste(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let model: SettingsModel
    private let appExtension: ApplicationExtension?
    private let externalDrives: ExternalDriveCatalog
    init(model: SettingsModel, appExtension: ApplicationExtension? = nil, externalDrives: ExternalDriveCatalog = ExternalDriveCatalog()) {
        self.model = model
        self.appExtension = appExtension
        self.externalDrives = externalDrives
        model.externalDrives = externalDrives
        model.additionalSources = { [weak appExtension, weak externalDrives] in
            (externalDrives?.searchSources() ?? []) + (appExtension?.searchSources() ?? [])
        }
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: model.contentHeight), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = L10n.text("settings.title"); window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        attachContent()
        model.onContentChange = { [weak self] in self?.resizeToContent() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func attachContent() {
        guard let window else { return }
        window.contentViewController = NSHostingController(rootView: SettingsForm(model: model, appExtension: appExtension, externalDrives: externalDrives, window: { [weak window] in window }))
    }
    func present() {
        guard let window else { return }
        if window.contentViewController == nil { attachContent() }
        if !window.isVisible { model.startRefreshing(); resizeToContent(); window.center() }
        window.makeKeyAndOrderFront(nil)
    }
    private func resizeToContent() {
        guard let window, window.isVisible || window.contentViewController != nil else { return }
        window.title = L10n.text("settings.title")
        window.setContentSize(NSSize(width: 540, height: model.contentHeight))
    }
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        (client as? ExcludedExtensionsField)?.editor
    }
    func windowWillClose(_ notification: Notification) {
        model.stopRefreshing()
        // Tear down the SwiftUI hosting graph when hidden so background @Published changes never trigger offscreen layouts.
        window?.contentViewController = nil
    }
    func windowDidResignKey(_ notification: Notification) { model.cancelRecording() }
    func windowDidBecomeKey(_ notification: Notification) { model.refresh() }
}
