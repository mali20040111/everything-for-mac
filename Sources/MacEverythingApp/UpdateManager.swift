import AppKit
import MacEverythingCore

enum UpdateState: Equatable {
    case idle, checking, available, downloading(Double), installing, latest, failed(UpdateFailure)
    var busy: Bool {
        switch self { case .checking, .downloading, .installing: return true; default: return false }
    }
    var installing: Bool {
        switch self { case .downloading, .installing: return true; default: return false }
    }
}

final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()
    static let releasesPageURL = URL(string: "https://github.com/mali20040111/everything-for-mac/releases/latest")!
    static let releasesAPIURL = URL(string: "https://api.github.com/repos/mali20040111/everything-for-mac/releases/latest")!
    static var current: UpdateVersion {
        UpdateVersion(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0",
                      build: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "7") ?? 7)
            ?? UpdateVersion("1.3.0", build: 7)!
    }
    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var manifest: UpdateManifest?
    @Published var automatic: Bool { didSet { if !snapshot { preferences.automatic = automatic; schedule() } } }
    var onChange: (() -> Void)?
    private let preferences: UpdatePreferences
    let runningVersion: UpdateVersion
    private let snapshot: Bool
    private var timer: Timer?
    private var windowController: UpdateWindowController?
    private var started = false
    private var readyToRelaunch = false
    var preventsTermination: Bool { state.installing && !readyToRelaunch }
    var canCheck: Bool {
        #if DEBUG
        return false
        #else
        return !state.busy
        #endif
    }
    init(snapshot: Bool = false, preferences: UpdatePreferences = UpdatePreferences(), current: UpdateVersion = UpdateManager.current) {
        self.snapshot = snapshot; self.preferences = preferences
        runningVersion = current
        automatic = snapshot ? true : preferences.automatic
    }
    func start() {
        #if !DEBUG
        started = true; schedule(delay: 30)
        #endif
    }
    func stop() { timer?.invalidate(); timer = nil; started = false }
    private func schedule(delay: TimeInterval = 86_400) {
        timer?.invalidate(); timer = nil
        guard started, automatic else { return }
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.check(manual: false); self?.schedule()
        }
    }
    func check(manual: Bool = true) {
        #if !DEBUG
        guard !snapshot, !state.busy else { return }
        setState(.checking)
        let currentVersion = Self.current
        Task { @MainActor in
            do {
                let latest = try await Self.fetchLatestGitHubRelease(currentVersion: currentVersion.version.text)
                if let latest,
                   preferences.shouldOffer(latest, current: currentVersion, system: ProcessInfo.processInfo.operatingSystemVersion, manual: manual) {
                    manifest = latest; setState(.available); present()
                } else if manual {
                    manifest = nil; setState(.latest); present()
                } else {
                    setState(manifest == nil ? .idle : .available)
                }
            } catch {
                if manual { setState(.failed((error as? UpdateFailure) ?? .network)); present() }
                else { setState(manifest == nil ? .idle : .available) }
            }
        }
        #endif
    }
    static func fetchLatestGitHubRelease(currentVersion: String) async throws -> UpdateManifest? {
        var request = URLRequest(url: releasesAPIURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacEverythingTurbo/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw UpdateFailure.network
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw UpdateFailure.network
        }
        return parseGitHubRelease(data)
    }
    static func parseGitHubRelease(_ data: Data) -> UpdateManifest? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawTag = json["tag_name"] as? String else { return nil }
        let version = rawTag.hasPrefix("v") || rawTag.hasPrefix("V") ? String(rawTag.dropFirst()) : rawTag
        guard SemanticVersion(version) != nil else { return nil }
        let htmlURL = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? releasesPageURL
        let rawBody = (json["body"] as? String) ?? ""
        let bulletLines = rawBody
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") }
            .map { line -> String in
                String(line.dropFirst(2))
                    .replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: "`", with: "")
            }
            .prefix(8)
        let notesList = bulletLines.isEmpty
            ? [L10n.text("update.githubNotesFallback")]
            : Array(bulletLines)
        let published = ((json["published_at"] as? String) ?? "").prefix(10)
        return UpdateManifest(
            version: version,
            build: 0,
            url: htmlURL,
            size: 1,
            sha256: String(repeating: "0", count: 64),
            minimumSystemVersion: "14.0",
            published: published.count == 10 ? String(published) : "2026-01-01",
            notes: UpdateManifest.Notes(zh: notesList, en: notesList)
        )
    }
    func present() {
        if windowController == nil { windowController = UpdateWindowController(model: self) }
        NSApp.activate(ignoringOtherApps: true)
        windowController?.present()
    }
    func dismiss() { windowController?.close() }
    func skip() {
        guard let manifest, !state.busy else { return }
        if !snapshot { preferences.skip(manifest) }
        self.manifest = nil; setState(.idle); dismiss()
    }
    func install() {
        #if !DEBUG
        guard let manifest, !state.busy, !snapshot else { return }
        NSWorkspace.shared.open(manifest.url)
        dismiss()
        #endif
    }
    func openWebsite() { NSWorkspace.shared.open(Self.releasesPageURL) }
    func reportLaunchFailure(_ failure: UpdateFailure) { setState(.failed(failure)); present() }
    private func setState(_ value: UpdateState) { state = value; onChange?() }
    var menuTitle: String {
        switch state {
        case .downloading(let fraction): return L10n.text("update.downloading", Self.percent(fraction))
        case .installing: return L10n.text("update.installing")
        default: return manifest.map { L10n.text("update.menuAvailable", $0.version) } ?? L10n.text("update.check")
        }
    }
    static func percent(_ fraction: Double) -> String { "\(Int(fraction * 100))%" }
    #if DEBUG
    func prepareSnapshot(_ state: UpdateState, manifest: UpdateManifest?) { self.manifest = manifest; setState(state) }
    #endif
    deinit { timer?.invalidate() }
}
