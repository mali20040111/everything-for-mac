import AppKit
import MacEverythingCore

final class AITopicSearchProvider: AdditionalSearchProvider {
    private let manager: AITopicManager
    private let icons = AITopicIcons()
    private let folderIcon: NSImage = {
        let img = NSWorkspace.shared.icon(for: .folder)
        img.size = NSSize(width: 28, height: 28)
        return img
    }()
    private var chinese: Bool { L10n.chinese }
    private(set) var activeProvider: AITopicProvider?
    private(set) var activeProject: String?
    private static let projectScopePrefix = "project:"
    var onChange: (() -> Void)?
    var onStatusChange: (() -> Void)?
    var isEnabled: Bool { manager.isEnabled }
    private func projectDisplayName(_ project: String, chinese: Bool) -> String {
        let trimmed = project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return L10n.text("topicsGeneralFolder", chinese: chinese) }
        let last = URL(fileURLWithPath: trimmed).lastPathComponent
        return last.isEmpty ? trimmed : last
    }
    var placeholder: String {
        if let activeProject, activeProvider != nil {
            return L10n.text("topicsPlaceholderInFolder", chinese: chinese, projectDisplayName(activeProject, chinese: chinese))
        }
        if let activeProvider {
            return L10n.text("topicsPlaceholderInFolder", chinese: chinese, activeProvider.name)
        }
        return L10n.text("topicsPlaceholder", chinese: chinese)
    }
    var title: String { L10n.text("topicsTitle", chinese: chinese) }
    var activeFolderParentTitle: String? {
        guard let activeProvider, activeProject != nil else { return nil }
        return activeProvider.name
    }
    var activeFolderTitle: String? {
        if let activeProject, activeProvider != nil {
            return projectDisplayName(activeProject, chinese: chinese)
        }
        return activeProvider?.name
    }
    var activeFolderIcon: NSImage? {
        if activeProject != nil, activeProvider != nil { return folderIcon }
        return activeProvider.map { icons.image($0) }
    }
    var status: String? {
        manager.failed ? L10n.text("topicsSyncFailed", chinese: chinese) : manager.indexing ? L10n.text("topicsBuildingShort", chinese: chinese) : nil
    }
    init(manager: AITopicManager) {
        self.manager = manager
        manager.onChange = { [weak self] in self?.onChange?() }
        manager.onStatusChange = { [weak self] in self?.onStatusChange?() }
        manager.onAvailabilityChange = { [weak self] in
            guard let self else { return }
            if let current = self.activeProvider, !self.manager.isProviderEnabled(current) {
                self.activeProvider = nil
                self.activeProject = nil
            }
            self.onChange?()
        }
    }
    @discardableResult func enterFolder(_ scope: String) -> Bool {
        if scope.hasPrefix(Self.projectScopePrefix) {
            guard activeProvider != nil else { return false }
            activeProject = String(scope.dropFirst(Self.projectScopePrefix.count))
            return true
        }
        guard let provider = AITopicProvider(rawValue: scope), manager.isProviderEnabled(provider) else { return false }
        activeProvider = provider
        activeProject = nil
        return true
    }
    @discardableResult func exitFolder() -> Bool {
        if activeProject != nil {
            activeProject = nil
            return true
        }
        guard activeProvider != nil else { return false }
        activeProvider = nil
        return true
    }
    func visibilityChanged(_ visible: Bool) { manager.visibilityChanged(visible) }
    func backgroundIndexingChanged(_ busy: Bool) { manager.backgroundIndexingChanged(busy) }
    func loadPreview(for itemID: String, completion: @escaping (String, [String]) -> Void) {
        if itemID.hasPrefix("folder:"), let provider = AITopicProvider(rawValue: String(itemID.dropFirst("folder:".count))) {
            manager.search("", provider: provider, limit: 12) { result in
                switch result {
                case .success(let found):
                    let lines = found.topics.map { topic -> String in
                        let title = topic.title.isEmpty ? L10n.text("topicsUntitled") : topic.title
                        let date = Presentation.dateText(Date(timeIntervalSince1970: topic.modified), now: Date(), calendar: .current, chinese: L10n.chinese)
                        let snippet = topic.excerpt.isEmpty ? "" : "\n  " + topic.excerpt
                        return "• \(title)  (\(date))\(snippet)"
                    }
                    completion(provider.name, lines.isEmpty ? [L10n.text("topicsFolderEmpty")] : lines)
                case .failure:
                    completion(provider.name, [])
                }
            }
            return
        }
        if itemID.hasPrefix("project:") {
            let rest = String(itemID.dropFirst("project:".count))
            if let sep = rest.firstIndex(of: ":"),
               let provider = AITopicProvider(rawValue: String(rest[..<sep])) {
                let projectKey = String(rest[rest.index(after: sep)...])
                let subtitle = projectKey.isEmpty
                    ? provider.name
                    : Presentation.abbreviate(path: projectKey, home: NSHomeDirectory())
                manager.search("", provider: provider, limit: 200) { result in
                    switch result {
                    case .success(let found):
                        let matched = found.topics
                            .filter { $0.project.trimmingCharacters(in: .whitespacesAndNewlines) == projectKey }
                            .prefix(12)
                        let lines = matched.map { topic -> String in
                            let title = topic.title.isEmpty ? L10n.text("topicsUntitled") : topic.title
                            let date = Presentation.dateText(Date(timeIntervalSince1970: topic.modified), now: Date(), calendar: .current, chinese: L10n.chinese)
                            let snippet = topic.excerpt.isEmpty ? "" : "\n  " + topic.excerpt
                            return "• \(title)  (\(date))\(snippet)"
                        }
                        completion(subtitle, lines.isEmpty ? [L10n.text("topicsFolderEmpty")] : lines)
                    case .failure:
                        completion(subtitle, [])
                    }
                }
                return
            }
        }
        manager.loadPreview(for: itemID) { topic, messages in
            completion(topic?.project ?? "", messages)
        }
    }
    func availableItems(from items: [AdditionalSearchItem]) -> [AdditionalSearchItem] {
        guard isEnabled else { return [] }
        let scopes = Set(manager.enabledProviders.map(\.rawValue))
        return items.filter { item in item.availabilityScope.map(scopes.contains) ?? false }
    }
    struct TopicQueryPlan: Equatable {
        let text: String
        let terms: [String]
        let modifiedRanges: [ClosedRange<UInt32>]
    }

    static func topicQuery(from query: Query) -> TopicQueryPlan? {
        let raw = query.raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || query.isEmpty {
            return TopicQueryPlan(text: "", terms: [], modifiedRanges: [])
        }
        var hasSyntax = !query.diagnostics.isEmpty
        var hasFileOnlyFilter = false
        var positiveTerms: [String] = []
        var modifiedRanges: [ClosedRange<UInt32>] = []
        for clause in query.clauses {
            if clause.alternatives.count != 1 { hasSyntax = true }
            for atom in clause.alternatives {
                if atom.negated {
                    hasSyntax = true
                    continue
                }
                switch atom.matcher {
                case .name(let bytes, let cs):
                    if cs { hasSyntax = true }
                    let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { positiveTerms.append(text) }
                case .modified(let range):
                    hasSyntax = true
                    modifiedRanges.append(range)
                case .fileName(let bytes), .folderName(let bytes), .kindName(_, let bytes), .wholeWord(let bytes), .wholeName(let bytes):
                    hasSyntax = true
                    hasFileOnlyFilter = true
                    let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { positiveTerms.append(text) }
                case .ext, .noExtension, .kind, .filesOnly, .foldersOnly, .size, .path, .glob, .regex, .depth, .nameLength, .parent:
                    hasSyntax = true
                    hasFileOnlyFilter = true
                }
            }
        }
        if !hasSyntax {
            let terms = AITopicIndex.fold(query.raw).split(whereSeparator: { $0.isWhitespace }).map(String.init)
            return TopicQueryPlan(text: query.raw, terms: terms, modifiedRanges: [])
        }
        if positiveTerms.isEmpty && modifiedRanges.isEmpty && hasFileOnlyFilter {
            return nil
        }
        let text = positiveTerms.joined(separator: " ")
        let terms = AITopicIndex.fold(text).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return TopicQueryPlan(text: text, terms: terms, modifiedRanges: modifiedRanges)
    }

    func prepareSearch(_ query: Query, isCancelled: @escaping () -> Bool) -> () throws -> [AdditionalSearchItem] {
        prepareSearch(query, isAdditionalTabOnly: false, isCancelled: isCancelled)
    }

    func prepareSearch(_ query: Query, isAdditionalTabOnly: Bool, isCancelled: @escaping () -> Bool) -> () throws -> [AdditionalSearchItem] {
        let images = Dictionary(uniqueKeysWithValues: AITopicProvider.allCases.map { ($0, icons.image($0)) })
        let folderIcon = folderIcon
        let chinese = chinese
        let home = NSHomeDirectory()
        let scopedProvider = isAdditionalTabOnly ? activeProvider : nil
        let scopedProject = isAdditionalTabOnly && scopedProvider != nil ? activeProject : nil
        let installedSnapshot = manager.installedProviders
        let enabledSnapshot = manager.enabledProviders
        guard let plan = Self.topicQuery(from: query) else {
            return { [] }
        }
        // Level 0: in the AI Topics tab with an empty query at root level, display one folder per installed/present platform.
        if isAdditionalTabOnly && scopedProvider == nil && plan.text.isEmpty && plan.modifiedRanges.isEmpty {
            return { [manager] in
                let summaries = (try? manager.readProviderSummaries(isCancelled: isCancelled)) ?? [:]
                if isCancelled() { return [] }
                let present = AITopicProvider.allCases.filter { provider in
                    enabledSnapshot.contains(provider) && (installedSnapshot.contains(provider) || (summaries[provider]?.count ?? 0) > 0)
                }
                let sorted = present.sorted { lhs, rhs in
                    let lm = summaries[lhs]?.latestModified ?? 0
                    let rm = summaries[rhs]?.latestModified ?? 0
                    if lm != rm { return lm > rm }
                    return lhs.name < rhs.name
                }
                return sorted.enumerated().map { idx, provider in
                    let info = summaries[provider] ?? (count: 0, latestModified: 0)
                    let detail = info.count > 0
                        ? L10n.text("topicsFolderCount", chinese: chinese, Presentation.countText(info.count))
                        : L10n.text("topicsFolderEmpty", chinese: chinese)
                    let modified = info.latestModified > 0 ? Date(timeIntervalSince1970: info.latestModified) : Date.distantPast
                    return AdditionalSearchItem(
                        id: "folder:" + provider.rawValue,
                        title: provider.name,
                        detail: detail,
                        location: L10n.text("topicsFolderBadge", chinese: chinese),
                        modified: modified,
                        icon: images[provider]!,
                        relevance: Int32(1000 - idx),
                        availabilityScope: provider.rawValue,
                        isFolder: true,
                        folderScope: provider.rawValue,
                        actions: []
                    )
                }
            }
        }
        return { [manager] in
            let found = try manager.readSearch(plan.text, provider: scopedProvider, isCancelled: isCancelled)
            if isCancelled() { return [] }
            // Level 1: inside a platform with an empty query and no project selected, group by project folder when named projects exist.
            if isAdditionalTabOnly, let provider = scopedProvider, scopedProject == nil, plan.text.isEmpty, plan.modifiedRanges.isEmpty {
                var grouped: [String: (count: Int, latestModified: Double)] = [:]
                for topic in found.topics {
                    let key = topic.project.trimmingCharacters(in: .whitespacesAndNewlines)
                    var entry = grouped[key] ?? (count: 0, latestModified: 0)
                    entry.count += 1
                    if topic.modified > entry.latestModified { entry.latestModified = topic.modified }
                    grouped[key] = entry
                }
                let hasNamedProjects = grouped.keys.contains { !$0.isEmpty }
                if hasNamedProjects {
                    let keys = grouped.keys.sorted { lhs, rhs in
                        if lhs.isEmpty != rhs.isEmpty { return !lhs.isEmpty }
                        let lm = grouped[lhs]?.latestModified ?? 0
                        let rm = grouped[rhs]?.latestModified ?? 0
                        if lm != rm { return lm > rm }
                        return lhs < rhs
                    }
                    return keys.enumerated().map { idx, projectKey in
                        let info = grouped[projectKey]!
                        let name: String
                        let detail: String
                        let countText = L10n.text("topicsFolderCount", chinese: chinese, Presentation.countText(info.count))
                        if projectKey.isEmpty {
                            name = L10n.text("topicsGeneralFolder", chinese: chinese)
                            detail = countText
                        } else {
                            let last = URL(fileURLWithPath: projectKey).lastPathComponent
                            name = last.isEmpty ? projectKey : last
                            detail = countText + " · " + Presentation.abbreviate(path: projectKey, home: home)
                        }
                        let modified = info.latestModified > 0 ? Date(timeIntervalSince1970: info.latestModified) : Date.distantPast
                        return AdditionalSearchItem(
                            id: "project:\(provider.rawValue):\(projectKey)",
                            title: name,
                            detail: detail,
                            location: L10n.text("topicsFolderBadge", chinese: chinese),
                            modified: modified,
                            icon: folderIcon,
                            relevance: Int32(1000 - idx),
                            availabilityScope: provider.rawValue,
                            isFolder: true,
                            folderScope: Self.projectScopePrefix + projectKey,
                            actions: []
                        )
                    }
                }
            }
            var topics = plan.modifiedRanges.isEmpty ? found.topics : found.topics.filter { topic in
                plan.modifiedRanges.allSatisfy { range in
                    topic.modified >= Double(range.lowerBound) && topic.modified <= Double(range.upperBound)
                }
            }
            if let scopedProject {
                topics = topics.filter { $0.project.trimmingCharacters(in: .whitespacesAndNewlines) == scopedProject }
            }
            return topics.map { topic in
                let topicKey = topic.key
                let actions = { () -> [AdditionalSearchAction] in
                    let definitions: [(AdditionalSearchAction.Kind, String)] = [(.open, "topicsOpen"), (.copy, "topicsCopyResume"), (.copyName, "topicsCopyTitle")]
                    return definitions.map { (kind: AdditionalSearchAction.Kind, label: String) in
                        AdditionalSearchAction(kind: kind, title: L10n.text(label, chinese: chinese)) { completion in
                            manager.resolve(topicKey) { current in
                                guard let current else { completion(false); return }
                                switch kind {
                                case .open: completion(AITopicActions.open(current))
                                case .copy:
                                    AITopicActions.copyResume(current)
                                    completion(true)
                                case .copyName:
                                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(current.title, forType: .string); completion(true)
                                }
                            }
                        }
                    }
                }
                let project = topic.project.isEmpty ? "" : " · " + URL(fileURLWithPath: topic.project).lastPathComponent
                return AdditionalSearchItem(id: topicKey, title: topic.title.isEmpty ? L10n.text("topicsUntitled", chinese: chinese) : topic.title,
                    detail: topic.excerpt, location: topic.provider.name + project, modified: Date(timeIntervalSince1970: topic.modified),
                    icon: images[topic.provider]!, relevance: Self.relevance(topic, terms: plan.terms), availabilityScope: topic.provider.rawValue, actions: actions)
            }
        }
    }
    private static func relevance(_ topic: AITopic, terms: [String]) -> Int32 {
        let title = AITopicIndex.fold(topic.title)
        guard !terms.isEmpty else { return 0 }
        let scores = terms.map { term -> Int in
            if title == term { return 1000 }
            if title.hasPrefix(term) { return 800 }
            if title.range(of: term) != nil { return 600 }
            return 250
        }
        let length = max(0, title.utf8.count - terms.reduce(0) { $0 + $1.utf8.count })
        let age = Date().timeIntervalSince1970 - topic.modified
        let recent = age <= 86400 ? 60 : age <= 604800 ? 45 : age <= 2592000 ? 30 : age <= 31536000 ? 10 : 0
        let average: Int = scores.reduce(0, +) / scores.count
        let lengthPenalty: Int = 2 * min(length, 64)
        let rank: Int = average - lengthPenalty + 60 + recent
        return Int32(rank)
    }
}
