import AppKit
import OilFindCore

final class AITopicSearchProvider: AdditionalSearchProvider {
    private let manager: AITopicManager
    private let icons = AITopicIcons()
    private var chinese: Bool { L10n.chinese }
    var onChange: (() -> Void)?
    var onStatusChange: (() -> Void)?
    var isEnabled: Bool { manager.isEnabled }
    var placeholder: String { L10n.text("topicsPlaceholder", chinese: chinese) }
    var title: String { L10n.text("topicsTitle", chinese: chinese) }
    var status: String? {
        manager.failed ? L10n.text("topicsSyncFailed", chinese: chinese) : manager.indexing ? L10n.text("topicsBuildingShort", chinese: chinese) : nil
    }
    init(manager: AITopicManager) {
        self.manager = manager
        manager.onChange = { [weak self] in self?.onChange?() }
        manager.onStatusChange = { [weak self] in self?.onStatusChange?() }
        manager.onAvailabilityChange = { [weak self] in self?.onChange?() }
    }
    func visibilityChanged(_ visible: Bool) { manager.visibilityChanged(visible) }
    func backgroundIndexingChanged(_ busy: Bool) { manager.backgroundIndexingChanged(busy) }
    func loadPreview(for itemID: String, completion: @escaping (String, [String]) -> Void) {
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
                case .fileName(let bytes), .folderName(let bytes):
                    hasSyntax = true
                    hasFileOnlyFilter = true
                    let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { positiveTerms.append(text) }
                case .ext, .noExtension, .kind, .filesOnly, .foldersOnly, .size, .path, .glob, .regex:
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
        let images = Dictionary(uniqueKeysWithValues: AITopicProvider.allCases.map { ($0, icons.image($0)) })
        let chinese = chinese
        guard let plan = Self.topicQuery(from: query) else {
            return { [] }
        }
        return { [manager] in
            let found = try manager.readSearch(plan.text, isCancelled: isCancelled)
            if isCancelled() { return [] }
            let topics = plan.modifiedRanges.isEmpty ? found.topics : found.topics.filter { topic in
                plan.modifiedRanges.allSatisfy { range in
                    topic.modified >= Double(range.lowerBound) && topic.modified <= Double(range.upperBound)
                }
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
