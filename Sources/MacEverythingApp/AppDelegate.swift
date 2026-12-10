import AppKit
import Carbon
import Darwin
import ServiceManagement
import os
import MacEverythingCore

enum AppLog {
    static let logger = Logger(subsystem: "com.mali.maceverything", category: "app")
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let externalDrives: ExternalDriveCatalog
    private let appExtension: ApplicationExtension?
    init(appExtension: ApplicationExtension? = nil, externalDrives: ExternalDriveCatalog = ExternalDriveCatalog()) {
        self.externalDrives = externalDrives
        self.appExtension = appExtension
        super.init()
    }
    private let panel = SearchPanel()
    private let topics = AITopicManager()
    private lazy var topicSearch = AITopicSearchProvider(manager: topics)
    private(set) var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var settingsItem: NSMenuItem?, extensionItem: NSMenuItem?
    private var localizedMenuItems: [(String, NSMenuItem)] = []
    private var languageObserver: NSObjectProtocol?
    private var hotKey: HotKey?
    private var manager: IndexManager?
    private var ipcServer: LocalIPCServer?
    private var settingsController: SettingsWindowController?
    private var updateItem: NSMenuItem?, checkUpdateItem: NSMenuItem?, quitItem: NSMenuItem?
    private var secondaryInstance = false
    private var explicitQuitRequested = false
    private var relaunchAfterTerminate = false
    private var openItem: NSMenuItem?, hotKeyFailureItem: NSMenuItem?
    private var permissionTimer: Timer?
    private var welcomeController: WelcomeWindowController?
    private var welcomeState: WelcomeState?
    private var indexStateStartedAt = ProcessInfo.processInfo.systemUptime
    private var limited = false
    private var countItem: NSMenuItem?, limitedItem: NSMenuItem?, loginItem: NSMenuItem?, rescanItem: NSMenuItem?, mcpItem: NSMenuItem?
    static let dbURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Everything/index.maceverything")
    private static let showRequest = Notification.Name("com.mali.maceverything.show")
    func applicationDidFinishLaunching(_ notification: Notification) {
        LegacyAuthorizationCleanup.run()
        if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            secondaryInstance = true
            explicitQuitRequested = true
            DistributedNotificationCenter.default().postNotificationName(Self.showRequest, object: nil, userInfo: nil, deliverImmediately: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
            return
        }
        // Keep the accessory app resident for global hotkey, FSEvents, and local MCP.
        ProcessInfo.processInfo.disableAutomaticTermination("Everything stays resident for global hotkey, FSEvents, and local MCP")
        ProcessInfo.processInfo.disableSuddenTermination()
        // Custom self-maintained builds do not auto-check official releases to prevent overwriting local changes.
        UpdateManager.shared.onChange = { [weak self] in self?.refreshUpdateMenu() }
        NSApp.setActivationPolicy(.accessory)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reopenRequested(_:)), name: Self.showRequest, object: nil)
        let defaults = UserDefaults.standard
        let key = (defaults.object(forKey: "hotKeyCode") as? NSNumber)?.uint32Value ?? UInt32(kVK_ANSI_F)
        let modifiers = (defaults.object(forKey: "hotKeyModifiers") as? NSNumber)?.uint32Value ?? UInt32(cmdKey | shiftKey)
        hotKey = HotKey(keyCode: key, modifiers: modifiers) { [weak self] in self?.handleHotKey() }
        buildMenu(keyCode: key, modifiers: modifiers)
        panel.searchController.supplementaryProvider = appExtension?.supplementarySearchProvider
        panel.searchController.additionalSearchProvider = topicSearch
        topics.start()
        ipcServer = LocalIPCServer(sourcesProvider: { [weak self] in
            let fetch: () -> [SearchSource] = {
                guard let self else { return [] }
                let primary = self.manager?.store.map { SearchSource(id: "startup", displayName: "", isOnline: true, store: $0) }
                let extras = self.externalDrives.searchSources() + (self.appExtension?.searchSources() ?? [])
                return primary.map { [$0] + extras } ?? extras
            }
            return Thread.isMainThread ? fetch() : DispatchQueue.main.sync(execute: fetch)
        }, topics: topics)
        if defaults.object(forKey: "mcpServerEnabled") as? Bool ?? true {
            _ = ipcServer?.start()
        }
        panel.searchController.additionalSources = { [weak self] in (self?.externalDrives.searchSources() ?? []) + (self?.appExtension?.searchSources() ?? []) }
        let sourcesChanged: () -> Void = { [weak self] in
            self?.panel.searchController.sourcesChanged()
            self?.settingsController?.model.refresh()
        }
        externalDrives.onSourcesChange = sourcesChanged
        appExtension?.onSearchSourcesChange = sourcesChanged
        appExtension?.attachExternalDrives(externalDrives)
        externalDrives.start()
        appExtension?.start(chinese: L10n.chinese, showSettings: { [weak self] in self?.presentSettings() })
        panel.searchController.onSettings = { [weak self] in self?.showSettings() }
        panel.searchController.onQuit = { [weak self] in self?.quit() }
        panel.searchController.onPreviewPaneToggle = { [weak self] in
            guard let self else { return }
            let visible = self.panel.searchController.previewPaneVisible
            if let model = self.settingsController?.model, model.showPreviewPane != visible {
                model.showPreviewPane = visible
            }
        }
        let fullDiskAccess = Permissions.hasFullDiskAccess()
        var state = WelcomeState(didFinishOnboarding: defaults.bool(forKey: "didFinishOnboarding"), skippedFullDiskAccess: defaults.bool(forKey: "skippedFullDiskAccess"), granted: fullDiskAccess)
        let indexRequest = state.launch()
        welcomeState = state
        AppLog.logger.info("launch hotkeyRegistered=\(self.hotKey != nil, privacy: .public) granted=\(fullDiskAccess, privacy: .public) welcome=\(state.isShowing, privacy: .public)")
        if state.isShowing {
            let controller = WelcomeWindowController(granted: fullDiskAccess)
            welcomeController = controller
            controller.model.onStart = { [weak self] in self?.finishWelcome() }
            controller.model.onSettings = { [weak self] in self?.showSettings() }
            controller.present()
            let pTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                guard let self else { return }
                let granted = Permissions.hasFullDiskAccess()
                self.welcomeController?.model.granted = granted
                if granted { self.welcomeController?.model.waiting = false }
                if let limited = self.welcomeState?.permissionDetected(granted) { self.startIndex(limited: limited) }
            }
            pTimer.tolerance = 0.5
            permissionTimer = pTimer
        }
        if let limited = indexRequest { startIndex(limited: limited) }
        if let failure = SystemUpdateFiles().cleanupAfterLaunch(application: Bundle.main.bundleURL, current: UpdateManager.current) {
            UpdateManager.shared.reportLaunchFailure(failure)
        }
    }
    private func finishWelcome(source: PanelSource = .welcome) {
        guard welcomeState?.isShowing == true else { return }
        let detected = welcomeState?.permissionDetected(Permissions.hasFullDiskAccess())
        let finished = welcomeState?.finish()
        let request = detected ?? finished
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "didFinishOnboarding")
        defaults.set(welcomeState?.skippedFullDiskAccess == true, forKey: "skippedFullDiskAccess")
        permissionTimer?.invalidate(); permissionTimer = nil
        welcomeController?.finish(); welcomeController = nil
        if let limited = request { startIndex(limited: limited) }
        panel.show(source: source)
    }
    private func handleHotKey() {
        if welcomeState?.isShowing == true { finishWelcome(source: .hotkey) }
        else {
            if limited { syncFullDiskAccessPermission() }
            panel.toggle(source: .hotkey)
        }
    }

    @discardableResult
    func syncFullDiskAccessPermission(hasAccess: Bool = Permissions.hasFullDiskAccess()) -> Bool {
        let nextLimited = !hasAccess
        guard let manager, nextLimited != limited else { return false }
        limited = nextLimited
        UserDefaults.standard.set(nextLimited, forKey: "skippedFullDiskAccess")
        manager.updateConfig(SettingsPreferences.indexConfig(limited: nextLimited))
        return true
    }

    private func startIndex(limited: Bool) {
        guard manager == nil else { return }
        self.limited = limited
        let manager = IndexManager(config: SettingsPreferences.indexConfig(limited: limited), dbURL: Self.dbURL)
        self.manager = manager; panel.searchController.manager = manager
        settingsController?.model.manager = manager
        panel.searchController.setState(.indexing)
        panel.searchController.searchField.focus()
        indexStateStartedAt = ProcessInfo.processInfo.systemUptime
        manager.onStateChange = { [weak self, weak manager] state in
            guard let self, let manager else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let count = manager.store.map { store in store.read { store.liveCount } } ?? manager.scannedCount
            let name = String(describing: state)
            AppLog.logger.info("index state=\(name, privacy: .public) entries=\(count, privacy: .public) elapsed=\(now - self.indexStateStartedAt, privacy: .public)s")
            self.indexStateStartedAt = now
            self.panel.searchController.managerStateChanged(state)
            if state == .scanning && self.welcomeState?.isShowing != true { self.panel.show(source: .indexing) }
        }
        manager.onIndexChange = { [weak self] in self?.panel.searchController.indexChanged() }
        manager.start()
    }
    func buildMenu(keyCode: UInt32, modifiers: UInt32, preferences: UserDefaults = .standard) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = Theme.symbol("sparkle.magnifyingglass", size: 16, weight: .regular); image.isTemplate = true
        statusItem?.button?.image = image
        statusItem?.menu = makeMenu(keyCode: keyCode, modifiers: modifiers, hotKeyAvailable: hotKey != nil)
        setMenuBarItemVisible(preferences.object(forKey: "showMenuBarItem") as? Bool ?? true)
    }
    func setMenuBarItemVisible(_ visible: Bool) {
        statusItem?.isVisible = visible
    }
    func makeMenu(keyCode: UInt32 = UInt32(kVK_ANSI_F), modifiers: UInt32 = UInt32(cmdKey | shiftKey), hotKeyAvailable: Bool = true) -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false; menu.delegate = self
        statusMenu = menu
        localizedMenuItems.removeAll()
        extensionItem = nil
        func item(_ key: String, _ action: Selector?, _ equivalent: String = "") -> NSMenuItem {
            let value = NSMenuItem(title: L10n.text(key), action: action, keyEquivalent: equivalent)
            value.target = self; value.isEnabled = action != nil; menu.addItem(value)
            localizedMenuItems.append((key, value)); return value
        }
        hotKeyFailureItem = item("menu.hotkeyFailed", nil)
        hotKeyFailureItem?.isHidden = hotKeyAvailable
        openItem = item("menu.open", #selector(showSearch), Shortcut.keyEquivalent(keyCode))
        openItem?.keyEquivalentModifierMask = HotKey.modifierFlags(modifiers)
        menu.addItem(.separator())
        countItem = item("menu.indexing", nil)
        limitedItem = item("menu.limited", #selector(openPermissions))
        rescanItem = item("menu.rescan", #selector(rescan))
        menu.addItem(.separator())
        loginItem = item("menu.loginItem", #selector(toggleLogin))
        mcpItem = item("menu.mcpRunning", #selector(showSettings))
        settingsItem = item("menu.settings", #selector(showSettings), ",")
        refreshExtensionMenu()
        checkUpdateItem = item("update.check", #selector(checkUpdates))
        updateItem = item("update.check", #selector(presentUpdate))
        refreshUpdateMenu()
        menu.addItem(.separator()); quitItem = item("menu.quit", #selector(quit), "q")
        appExtension?.onSettingsMenuItemChange = { [weak self] in self?.refreshExtensionMenu() }
        if languageObserver == nil {
            languageObserver = NotificationCenter.default.addObserver(forName: L10n.changed, object: nil, queue: .main) { [weak self] _ in
                self?.appExtension?.languageDidChange(chinese: L10n.chinese)
                self?.localizeMenu()
            }
        }
        return menu
    }
    private func localizeMenu() {
        for (key, item) in localizedMenuItems { item.title = L10n.text(key) }
        if let menu = statusMenu { menuWillOpen(menu) }
        refreshUpdateMenu()
    }
    private func registerHotKey(keyCode: UInt32, modifiers: UInt32) -> Bool {
        hotKey?.unregister()
        hotKey = HotKey(keyCode: keyCode, modifiers: modifiers) { [weak self] in self?.handleHotKey() }
        hotKeyFailureItem?.isHidden = hotKey != nil
        if hotKey != nil {
            openItem?.keyEquivalent = Shortcut.keyEquivalent(keyCode)
            openItem?.keyEquivalentModifierMask = HotKey.modifierFlags(modifiers)
        }
        if hotKey != nil { welcomeController?.model.updateShortcut(keyCode, modifiers) }
        return hotKey != nil
    }
    @objc func showSettings() { presentSettings() }
    private func presentSettings() {
        topics.refreshProviderAvailability()
        panel.hide(source: .settings)
        NSApp.activate(ignoringOtherApps: true)
        if settingsController == nil {
            let model = SettingsModel(topics: topics, appAliases: panel.searchController.appAliases); model.manager = manager
            model.suspendHotKey = { [weak self] in self?.hotKey?.unregister(); self?.hotKey = nil }
            model.registerHotKey = { [weak self] code, mask in self?.registerHotKey(keyCode: code, modifiers: mask) ?? false }
            model.onConfigChange = { [weak self] in
                guard let self else { return }
                self.limited = !Permissions.hasFullDiskAccess()
                UserDefaults.standard.set(self.limited, forKey: "skippedFullDiskAccess")
                self.manager?.updateConfig(SettingsPreferences.indexConfig(limited: self.limited))
            }
            model.onPermissionChange = { [weak self] granted in
                self?.syncFullDiskAccessPermission(hasAccess: granted) ?? false
            }
            model.onMenuBarItemChange = { [weak self] in self?.setMenuBarItemVisible($0) }
            model.onPreviewPaneChange = { [weak self] in self?.panel.searchController.setPreviewPaneVisible($0) }
            model.onDiskImagesChange = { [weak self] in self?.externalDrives.discoverVolumes() }
            model.onPinyinChange = { [weak self] in self?.panel.searchController.startSearch(preserveSelection: true) }
            model.mcpRunningProvider = { [weak self] in self?.ipcServer?.isRunning ?? false }
            model.onMCPChange = { [weak self] enabled in
                guard let self else { return }
                if enabled { _ = self.ipcServer?.start() } else { self.ipcServer?.stop() }
                self.settingsController?.model.refresh()
            }
            model.onQuit = { [weak self] in self?.quit() }
            settingsController = SettingsWindowController(model: model, appExtension: appExtension, externalDrives: externalDrives)
        }
        settingsController?.present()
    }
    func menuWillOpen(_ menu: NSMenu) {
        syncFullDiskAccessPermission()
        refreshExtensionMenu()
        refreshUpdateMenu()
        if let store = manager?.store { countItem?.title = L10n.text("menu.indexed", Presentation.countText(store.read { store.liveCount })) }
        else { countItem?.title = L10n.text("menu.indexing") }
        limitedItem?.isHidden = !limited
        rescanItem?.isEnabled = manager?.state == .ready && manager?.isRescanning == false
        mcpItem?.title = L10n.text(ipcServer?.isRunning == true ? "menu.mcpRunning" : "menu.mcpStopped")
        loginItem?.state = LoginItemManager.isEnabled ? .on : .off
    }
    private func refreshExtensionMenu() {
        guard let menu = statusMenu, let settingsItem else { return }
        guard let supplied = appExtension?.settingsMenuItem else {
            if let extensionItem { menu.removeItem(extensionItem) }
            extensionItem = nil
            return
        }
        if extensionItem == nil {
            let item = NSMenuItem(title: supplied.title, action: #selector(performExtensionMenuAction), keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: menu.index(of: settingsItem) + 1)
            extensionItem = item
        }
        extensionItem?.title = supplied.title
        extensionItem?.isHidden = !supplied.isVisible
    }
    @objc private func performExtensionMenuAction() { appExtension?.settingsMenuItem?.action() }
    private func refreshUpdateMenu() {
        let update = UpdateManager.shared
        checkUpdateItem?.isEnabled = update.canCheck
        updateItem?.isHidden = update.manifest == nil
        updateItem?.title = update.menuTitle
        updateItem?.isEnabled = !update.state.busy
        quitItem?.isEnabled = !update.preventsTermination
    }
    @objc private func checkUpdates() { UpdateManager.shared.check() }
    @objc private func presentUpdate() { UpdateManager.shared.present() }
    @objc private func showSearch() {
        if welcomeState?.isShowing == true { welcomeController?.present() }
        else {
            if limited { syncFullDiskAccessPermission() }
            panel.show(source: .menu)
        }
    }
    @objc private func reopenRequested(_ notification: Notification) {
        AppLog.logger.info("reopen requested")
        if welcomeState?.isShowing == true { welcomeController?.present() }
        else {
            if limited { syncFullDiskAccessPermission() }
            panel.show(source: .reopen)
        }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if limited { syncFullDiskAccessPermission() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reopenRequested(Notification(name: Self.showRequest)); return true
    }
    @objc private func openPermissions() { Permissions.openSettings() }
    @objc private func rescan() {
        if !syncFullDiskAccessPermission() { manager?.rescan() }
    }
    @objc private func toggleLogin() {
        do {
            try LoginItemManager.setEnabled(!LoginItemManager.isEnabled)
        } catch { NSSound.beep() }
        loginItem?.state = LoginItemManager.isEnabled ? .on : .off
    }
    @objc private func quit() {
        explicitQuitRequested = true
        NSApp.terminate(nil)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if UpdateManager.shared.preventsTermination { return .terminateCancel }
        if !explicitQuitRequested && !secondaryInstance,
           let event = NSAppleEventManager.shared().currentAppleEvent {
            let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value ?? 0
            let senderBundle = pid > 0 ? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier : nil
            let senderPath = pid > 0 ? Self.processPath(pid: pid) : nil
            if Self.shouldRelaunchAfterQuitEvent(explicitQuit: explicitQuitRequested,
                                                 senderBundleID: senderBundle,
                                                 senderPath: senderPath,
                                                 bundlePath: Bundle.main.bundlePath) {
                relaunchAfterTerminate = true
            }
        }
        return .terminateNow
    }
    static func shouldRelaunchAfterQuitEvent(explicitQuit: Bool, senderBundleID: String?, senderPath: String?, bundlePath: String) -> Bool {
        guard !explicitQuit, bundlePath.hasSuffix(".app") else { return false }
        let bundle = (senderBundleID ?? "").lowercased()
        let path = (senderPath ?? "").lowercased()
        if bundle.contains("loginwindow") || path.contains("loginwindow") || path.hasSuffix("/osascript") { return false }
        return bundle == "com.apple.systempreferences"
            || bundle == "com.apple.settings.privacysecurity.extension"
            || bundle.contains("privacysecurity")
            || path.contains("securityprivacyextension")
            || path.contains("system settings.app")
            || path.hasSuffix("/tccd")
    }
    private static func processPath(pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let len = Darwin.proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return nil }
        return String(cString: buf)
    }
    private static func scheduleDetachedRelaunch(bundlePath: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open -g \"$1\"", "_", bundlePath]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { appExtension?.handle(url) }
    }
    func applicationWillTerminate(_ notification: Notification) {
        if !secondaryInstance { ipcServer?.stop(); topics.stop(); appExtension?.stop(); externalDrives.stop(); UpdateManager.shared.stop() }
        settingsController?.model.stopRefreshing(); permissionTimer?.invalidate(); hotKey?.unregister(); manager?.stop()
        if relaunchAfterTerminate {
            Self.scheduleDetachedRelaunch(bundlePath: Bundle.main.bundlePath)
        }
    }
    deinit { if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) } }
}
