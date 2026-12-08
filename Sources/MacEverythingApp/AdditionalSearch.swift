import AppKit
import MacEverythingCore

public struct AdditionalSearchAction {
    public enum Kind { case open, copy, copyName }
    public let kind: Kind
    public let title: String
    public let perform: (@escaping (Bool) -> Void) -> Void
    public init(kind: Kind, title: String, perform: @escaping (@escaping (Bool) -> Void) -> Void) {
        self.kind = kind; self.title = title; self.perform = perform
    }
}

/// Non-file results share the host list without pretending to be filesystem entries.
public struct AdditionalSearchItem {
    public let id: String
    public let title: String
    public let detail: String
    public let location: String
    public let modified: Date
    public let icon: NSImage
    public let relevance: Int32
    /// Optional provider-owned scope used to remove items when only part of a provider is disabled.
    public let availabilityScope: String?
    /// Virtual folder item representing a browsable subgroup (e.g. an AI platform folder).
    public let isFolder: Bool
    public let folderScope: String?
    private let preparedActions: [AdditionalSearchAction]
    private let actionBuilder: (() -> [AdditionalSearchAction])?
    public var actions: [AdditionalSearchAction] { actionBuilder?() ?? preparedActions }
    public init(id: String, title: String, detail: String, location: String, modified: Date, icon: NSImage,
                relevance: Int32 = 0, availabilityScope: String? = nil, isFolder: Bool = false, folderScope: String? = nil,
                actions: [AdditionalSearchAction]) {
        self.id = id; self.title = title; self.detail = detail; self.location = location
        self.modified = modified; self.icon = icon; self.relevance = relevance; self.availabilityScope = availabilityScope
        self.isFolder = isFolder; self.folderScope = folderScope
        preparedActions = actions; actionBuilder = nil
    }
    init(id: String, title: String, detail: String, location: String, modified: Date, icon: NSImage,
         relevance: Int32 = 0, availabilityScope: String? = nil, isFolder: Bool = false, folderScope: String? = nil,
         actions: @escaping () -> [AdditionalSearchAction]) {
        self.id = id; self.title = title; self.detail = detail; self.location = location
        self.modified = modified; self.icon = icon; self.relevance = relevance; self.availabilityScope = availabilityScope
        self.isFolder = isFolder; self.folderScope = folderScope
        preparedActions = []; actionBuilder = actions
    }
}

public protocol AdditionalSearchProvider: AnyObject {
    var isEnabled: Bool { get }
    var title: String { get }
    var placeholder: String { get }
    var status: String? { get }
    var activeFolderParentTitle: String? { get }
    var activeFolderTitle: String? { get }
    var activeFolderIcon: NSImage? { get }
    var onChange: (() -> Void)? { get set }
    var onStatusChange: (() -> Void)? { get set }
    /// Returns the currently available subset of a previously displayed result collection.
    func availableItems(from items: [AdditionalSearchItem]) -> [AdditionalSearchItem]
    /// Prepared on the main thread; work runs alongside file search and returns the complete matching collection.
    func prepareSearch(_ query: Query, isCancelled: @escaping () -> Bool) -> () throws -> [AdditionalSearchItem]
    func prepareSearch(_ query: Query, isAdditionalTabOnly: Bool, isCancelled: @escaping () -> Bool) -> () throws -> [AdditionalSearchItem]
    @discardableResult func enterFolder(_ scope: String) -> Bool
    @discardableResult func exitFolder() -> Bool
    func visibilityChanged(_ visible: Bool)
    func backgroundIndexingChanged(_ busy: Bool)
    func loadPreview(for itemID: String, completion: @escaping (String, [String]) -> Void)
}
public extension AdditionalSearchProvider {
    var placeholder: String { title }
    var status: String? { nil }
    var activeFolderParentTitle: String? { nil }
    var activeFolderTitle: String? { nil }
    var activeFolderIcon: NSImage? { nil }
    var onStatusChange: (() -> Void)? { get { nil } set { } }
    func availableItems(from items: [AdditionalSearchItem]) -> [AdditionalSearchItem] { isEnabled ? items : [] }
    func prepareSearch(_ query: Query, isAdditionalTabOnly: Bool, isCancelled: @escaping () -> Bool) -> () throws -> [AdditionalSearchItem] {
        prepareSearch(query, isCancelled: isCancelled)
    }
    @discardableResult func enterFolder(_ scope: String) -> Bool { false }
    @discardableResult func exitFolder() -> Bool { false }
    func backgroundIndexingChanged(_ busy: Bool) { }
    func loadPreview(for itemID: String, completion: @escaping (String, [String]) -> Void) { completion("", []) }
}
