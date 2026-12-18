import AppKit
import MacEverythingCore

final class FilterBar: FlippedView, NSMenuDelegate {
    // Display order can change without renumbering index kinds or keyboard shortcuts.
    static let categories: [(name: String, filter: SearchFilter, shortcut: String?)] = [
        ("all", .all, "1"), ("file", .files, nil), ("folder", .kind(1), "2"),
        ("app", .kind(2), "3"), ("document", .kind(3), "4"), ("image", .kind(4), "5"),
        ("video", .kind(5), "6"), ("audio", .kind(6), "7"), ("code", .kind(7), "8"),
        ("archive", .kind(8), "9")
    ]
    static let names = categories.map(\.name)
    private var selectedIndex: Int {
        if additionalSelected { return Self.categories.count }
        return Self.categories.firstIndex { $0.filter == options.filter } ?? 0
    }
    private var buttons: [ChromeButton] = []
    private var buttonWidths: [CGFloat] = []
    private let capsule = TintPlate(radius: 13) { view in
        NSColor.controlAccentColor.withAlphaComponent(Theme.dark(view) ? 0.26 : 0.15)
    }
    private var laidOut = false
    private var suppressCapsuleAnimation = false
    private(set) var additionalSelected = false
    var additionalTitle: String? {
        didSet {
            guard additionalTitle != oldValue else { return }
            if additionalTitle == nil { additionalSelected = false }
            buttons.last?.title = additionalTitle ?? ""
            buttons.last?.isHidden = additionalTitle == nil
            if let button = buttons.last { buttonWidths[buttons.count - 1] = Theme.textWidth(button.title, font: button.font!) + 22 }
            refresh(); needsLayout = true
        }
    }
    private let sortButton = ChromeButton("", style: .plain, size: 12, weight: .medium)
    var onChange: (() -> Void)?
    var onMenuTracking: ((Bool) -> Void)?
    var onSortChange: (() -> Void)?
    var options = SearchOptions() { didSet { refresh() } }
    var isEnabled = true {
        didSet { alphaValue = isEnabled ? 1 : 0.4; (buttons + [sortButton]).forEach { $0.isEnabled = isEnabled } }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(capsule)
        for (i, name) in Self.names.enumerated() {
            let button = ChromeButton(L10n.text("filter." + name), style: .filter, size: 12.5, weight: .medium)
            button.onPress = { [weak self] in self?.select(i) }
            buttons.append(button); buttonWidths.append(Theme.textWidth(button.title, font: button.font!) + 22); addSubview(button)
        }
        let additional = ChromeButton("", style: .filter, size: 12.5, weight: .medium)
        additional.isHidden = true; additional.onPress = { [weak self] in self?.select(Self.names.count) }
        buttons.append(additional); buttonWidths.append(0); addSubview(additional)
        sortButton.trailingSymbol = Theme.symbol("arrow.up.arrow.down", size: 10, weight: .medium)
        sortButton.onPress = { [weak self] in self?.showSortMenu() }
        addSubview(sortButton); refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    static func sortName(_ key: SortKey) -> String {
        switch key { case .relevance: return "relevance"; case .name: return "name"; case .modified: return "modified"; case .size: return "size" }
    }
    func localize() {
        for (i, button) in buttons.prefix(Self.names.count).enumerated() {
            button.title = L10n.text("filter." + Self.names[i])
            buttonWidths[i] = Theme.textWidth(button.title, font: button.font!) + 22
        }
        refresh(); needsLayout = true
    }
    private func refresh() {
        let index = selectedIndex
        for (i, button) in buttons.enumerated() { button.active = i == index }
        let sortTitle = L10n.text("sort." + Self.sortName(options.sort))
        let changedSort = sortButton.title != sortTitle
        let symbolName: String
        if options.sort == .relevance { symbolName = "arrow.up.arrow.down" }
        else { symbolName = options.ascending ? "arrow.up" : "arrow.down" }
        sortButton.trailingSymbol = Theme.symbol(symbolName, size: 10, weight: .medium)
        sortButton.title = sortTitle; sortButton.needsDisplay = true
        if laidOut { moveCapsule(animated: !suppressCapsuleAnimation && window?.isVisible == true) }
        if changedSort || sortButton.frame.isEmpty { needsLayout = true }
    }
    override func layout() {
        super.layout()
        var x: CGFloat = 18
        let visibleCount = Self.names.count + (additionalTitle == nil ? 0 : 1)
        let sortWidth = Theme.textWidth(sortButton.title, font: sortButton.font!) + 16
        let available = max(0, bounds.width - 36 - sortWidth - 12 - CGFloat(visibleCount - 1) * 2)
        let natural = buttonWidths.prefix(visibleCount).reduce(0, +)
        let reduction = max(0, (natural - available) / CGFloat(visibleCount))
        for (i, button) in buttons.prefix(visibleCount).enumerated() {
            let width = max(20, buttonWidths[i] - reduction)
            button.frame = NSRect(x: x, y: 7, width: width, height: 26); x += width + 2
        }
        let width = Theme.textWidth(sortButton.title, font: sortButton.font!) + 16
        sortButton.frame = NSRect(x: bounds.width - 18 - width, y: 7, width: width, height: 26)
        laidOut = true; moveCapsule(animated: false)
    }
    private func moveCapsule(animated: Bool) {
        let target = buttons[selectedIndex].frame
        guard capsule.frame != target else { return }
        Theme.Motion.frame(capsule, to: target, using: animated && !Theme.Motion.reduced ? Theme.Motion.chip : nil)
    }
    func select(_ index: Int, notify: Bool = true) {
        guard !isHidden, isEnabled, index >= 0, index < Self.names.count + (additionalTitle == nil ? 0 : 1) else { return }
        additionalSelected = index == Self.names.count
        options.filter = additionalSelected ? .all : Self.categories[index].filter
        if notify { onChange?() }
    }
    @discardableResult
    func resetToAll(animated: Bool = false) -> Bool {
        guard additionalSelected || options.filter != .all else { return false }
        let previous = suppressCapsuleAnimation
        suppressCapsuleAnimation = !animated
        defer { suppressCapsuleAnimation = previous }
        additionalSelected = false
        options.filter = .all
        return true
    }
    func selectShortcut(_ key: String) {
        if let index = Self.categories.firstIndex(where: { $0.shortcut == key }) { select(index) }
    }
    func cycle(_ delta: Int) {
        let count = Self.names.count + (additionalTitle == nil ? 0 : 1)
        select((selectedIndex + delta + count) % count)
    }
    private static let sortChoices: [(key: SortKey, ascending: Bool, l10nKey: String, separatorBefore: Bool)] = [
        (.relevance, false, "sort.relevance", false),
        (.name, true, "sort.nameAsc", true),
        (.name, false, "sort.nameDesc", false),
        (.modified, false, "sort.modifiedDesc", true),
        (.modified, true, "sort.modifiedAsc", false),
        (.size, false, "sort.sizeDesc", true),
        (.size, true, "sort.sizeAsc", false)
    ]
    private func showSortMenu() {
        guard isEnabled else { return }
        let menu = NSMenu(); menu.delegate = self
        for (i, choice) in Self.sortChoices.enumerated() {
            if choice.separatorBefore { menu.addItem(.separator()) }
            let item = NSMenuItem(title: L10n.text(choice.l10nKey), action: #selector(sortSelected(_:)), keyEquivalent: "")
            item.tag = i; item.target = self
            let selected = options.sort == choice.key && (choice.key == .relevance || options.ascending == choice.ascending)
            item.state = selected ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: sortButton.frame.minX, y: sortButton.frame.maxY), in: self)
    }
    @objc private func sortSelected(_ item: NSMenuItem) {
        guard item.tag >= 0, item.tag < Self.sortChoices.count else { return }
        let choice = Self.sortChoices[item.tag]
        options.sort = choice.key
        options.ascending = choice.ascending
        onSortChange?(); onChange?()
    }
    func menuWillOpen(_ menu: NSMenu) { onMenuTracking?(true) }
    func menuDidClose(_ menu: NSMenu) { onMenuTracking?(false) }
}
