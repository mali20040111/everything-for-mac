import AppKit
import QuartzCore

enum QuerySyntaxHighlighter {
    enum TokenKind { case filterName, filterArg, quoted, op, word }
    struct Token { let range: NSRange; let kind: TokenKind }

    static let knownFilters: Set<String> = [
        "ext", "noext", "kind", "file", "folder", "size", "dm",
        "path", "case", "regex", "depth", "len", "parent",
        "ww", "wholeword", "wfn", "wholefilename"
    ]

    static let completionKeywords: [String] = [
        "ext:", "noext:",
        "kind:code", "kind:folder", "kind:app", "kind:doc", "kind:image", "kind:video", "kind:audio", "kind:archive",
        "file:", "folder:",
        "size:>10mb", "size:<1mb", "size:>",
        "dm:today", "dm:yesterday", "dm:week", "dm:month", "dm:7d",
        "path:", "parent:",
        "depth:<=3", "depth:<3", "depth:",
        "len:>20", "len:",
        "case:", "regex:", "ww:", "wfn:"
    ]

    static func tokenize(_ input: String) -> [Token] {
        let chars = Array(input.utf16)
        let len = chars.count
        var tokens: [Token] = []
        var i = 0
        while i < len {
            let c = chars[i]
            if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D { i += 1; continue }
            if c == 0x7C || c == 0x21 { // | or !
                tokens.append(Token(range: NSRange(location: i, length: 1), kind: .op))
                i += 1
                continue
            }
            if c == 0x22 { // "
                let start = i
                i += 1
                while i < len && chars[i] != 0x22 { i += 1 }
                if i < len { i += 1 }
                tokens.append(Token(range: NSRange(location: start, length: i - start), kind: .quoted))
                continue
            }
            let wordStart = i
            while i < len {
                let ch = chars[i]
                if ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D || ch == 0x7C || ch == 0x21 || ch == 0x22 { break }
                i += 1
            }
            if i > wordStart {
                let wordRange = NSRange(location: wordStart, length: i - wordStart)
                let word = (input as NSString).substring(with: wordRange)
                if let colon = word.firstIndex(of: ":"), colon > word.startIndex {
                    let key = String(word[..<colon]).lowercased()
                    if knownFilters.contains(key) {
                        let nameLen = (String(word[..<colon]) as NSString).length + 1
                        tokens.append(Token(range: NSRange(location: wordStart, length: nameLen), kind: .filterName))
                        let argLen = wordRange.length - nameLen
                        if argLen > 0 {
                            tokens.append(Token(range: NSRange(location: wordStart + nameLen, length: argLen), kind: .filterArg))
                        }
                        continue
                    }
                }
                tokens.append(Token(range: wordRange, kind: .word))
            }
        }
        return tokens
    }

    static func attributedString(_ text: String, font: NSFont) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        apply(to: attributed, font: font)
        return attributed
    }

    static func apply(to storage: NSMutableAttributedString, font: NSFont) {
        let full = NSRange(location: 0, length: storage.length)
        guard full.length > 0 else { return }
        storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: full)
        let mediumFont = NSFont.systemFont(ofSize: font.pointSize, weight: .medium)
        let semiboldFont = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        for token in tokenize(storage.string) {
            guard NSMaxRange(token.range) <= storage.length else { continue }
            switch token.kind {
            case .filterName:
                storage.addAttributes([.foregroundColor: NSColor.systemPurple, .font: mediumFont], range: token.range)
            case .filterArg:
                storage.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: token.range)
            case .quoted:
                storage.addAttribute(.foregroundColor, value: NSColor.systemOrange, range: token.range)
            case .op:
                storage.addAttributes([.foregroundColor: NSColor.systemRed, .font: semiboldFont], range: token.range)
            case .word:
                break
            }
        }
    }

    static func ghostSuffix(for input: String, saved: [String], recent: [String]) -> String? {
        guard !input.isEmpty, let lastChar = input.last, !lastChar.isWhitespace else { return nil }
        let lower = input.lowercased()
        for pool in [saved, recent] {
            if let match = pool.first(where: { $0.count > input.count && $0.lowercased().hasPrefix(lower) }) {
                return String(match.dropFirst(input.count))
            }
        }
        let parts = input.split(separator: " ", omittingEmptySubsequences: false)
        guard let lastTokenSub = parts.last, !lastTokenSub.isEmpty else { return nil }
        var token = String(lastTokenSub)
        if token.hasPrefix("!") { token.removeFirst() }
        guard token.count >= 2 else { return nil }
        let lowerToken = token.lowercased()
        if let keyword = completionKeywords.first(where: { $0.count > token.count && $0.hasPrefix(lowerToken) }) {
            return String(keyword.dropFirst(token.count))
        }
        return nil
    }
}

final class SearchEditor: NSTextView {
    var handleKey: ((NSEvent) -> Bool)?
    var onLayoutOrTextChange: (() -> Void)?
    private var isHighlighting = false

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), handleKey?(event) == true { return }
        super.keyDown(with: event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !hasMarkedText(), handleKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func didChangeText() {
        super.didChangeText()
        applySyntaxHighlighting()
        onLayoutOrTextChange?()
    }
    func applySyntaxHighlighting() {
        guard !isHighlighting, !hasMarkedText(), let layoutManager else { return }
        let baseFont = font ?? .systemFont(ofSize: 21)
        let full = NSRange(location: 0, length: (string as NSString).length)
        isHighlighting = true
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
        layoutManager.removeTemporaryAttribute(.font, forCharacterRange: full)
        if full.length > 0 {
            let mediumFont = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .medium)
            let semiboldFont = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .semibold)
            for token in QuerySyntaxHighlighter.tokenize(string) {
                guard NSMaxRange(token.range) <= full.length else { continue }
                switch token.kind {
                case .filterName:
                    layoutManager.addTemporaryAttributes([.foregroundColor: NSColor.systemPurple, .font: mediumFont], forCharacterRange: token.range)
                case .filterArg:
                    layoutManager.addTemporaryAttribute(.foregroundColor, value: NSColor.systemBlue, forCharacterRange: token.range)
                case .quoted:
                    layoutManager.addTemporaryAttribute(.foregroundColor, value: NSColor.systemOrange, forCharacterRange: token.range)
                case .op:
                    layoutManager.addTemporaryAttributes([.foregroundColor: NSColor.systemRed, .font: semiboldFont], forCharacterRange: token.range)
                case .word:
                    break
                }
            }
        }
        isHighlighting = false
        needsDisplay = true
    }
}

/// Non-interactive overlay drawn inside SearchField (outside the field editor's tight clip rect)
/// so ghost text and Tab hint badge are never clipped by NSTextField single-line scrolling.
private final class GhostOverlayView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var suffix: String = "" { didSet { if suffix != oldValue { needsDisplay = true } } }
    var textOriginX: CGFloat = 0 { didSet { if abs(textOriginX - oldValue) > 0.25 { needsDisplay = true } } }
    var textBaselineY: CGFloat = 0 { didSet { if abs(textBaselineY - oldValue) > 0.25 { needsDisplay = true } } }
    var font: NSFont = .systemFont(ofSize: 21) { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard !suffix.isEmpty else { return }
        let availableWidth = bounds.width - textOriginX - 4
        guard availableWidth > 14 else { return }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.placeholderTextColor
        ]
        let nsSuffix = suffix as NSString
        let suffixSize = nsSuffix.size(withAttributes: attrs)
        let drawRect = NSRect(x: textOriginX, y: textBaselineY, width: min(ceil(suffixSize.width) + 2, availableWidth), height: ceil(suffixSize.height))
        nsSuffix.draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)

        // Draw a subtle "Tab" hint pill when there is room next to the ghost suffix.
        let badgeX = textOriginX + ceil(suffixSize.width) + 8
        let badgeText = "Tab" as NSString
        let badgeFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: NSColor.tertiaryLabelColor
        ]
        let badgeTextSize = badgeText.size(withAttributes: badgeAttrs)
        let badgeW = ceil(badgeTextSize.width) + 10
        let badgeH: CGFloat = 17
        guard badgeX + badgeW <= bounds.width - 2 else { return }
        let badgeY = textBaselineY + (suffixSize.height - badgeH) / 2
        let pill = NSBezierPath(roundedRect: NSRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH), xRadius: 4, yRadius: 4)
        NSColor.quaternaryLabelColor.withAlphaComponent(0.35).setFill()
        pill.fill()
        badgeText.draw(at: NSPoint(x: badgeX + 5, y: badgeY + (badgeH - badgeTextSize.height) / 2), withAttributes: badgeAttrs)
    }
}

private final class PassiveProgressIndicator: NSProgressIndicator {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class SearchWellView: FlippedView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = Theme.dark(self)
        let px = Theme.pixel(self)
        let fill = dark ? NSColor.white.withAlphaComponent(0.06) : NSColor.white.withAlphaComponent(0.72)
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        Theme.turboAccent(self).withAlphaComponent(dark ? 0.34 : 0.26).setStroke()
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: px / 2, dy: px / 2), xRadius: 12 - px / 2, yRadius: 12 - px / 2)
        ring.lineWidth = px
        ring.stroke()
    }
}

private final class TurboBadgeView: FlippedView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = Theme.dark(self)
        let accent = Theme.turboAccent(self)
        accent.withAlphaComponent(dark ? 0.22 : 0.12).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let px = Theme.pixel(self)
        accent.withAlphaComponent(dark ? 0.42 : 0.28).setStroke()
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: px / 2, dy: px / 2), xRadius: 6 - px / 2, yRadius: 6 - px / 2)
        ring.lineWidth = px
        ring.stroke()
        let text = "TURBO" as NSString
        let font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: accent, .kern: 0.7]
        let size = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }
}

final class SearchField: FlippedView, NSTextFieldDelegate {
    let input = NSTextField()
    let editor = SearchEditor()
    private let searchWell = SearchWellView(frame: .zero)
    private let turboBadge = TurboBadgeView(frame: .zero)
    private let ghostOverlay = GhostOverlayView(frame: .zero)
    private let glass = NSImageView()
    private let recent = NSButton()
    private let clear = NSButton()
    private let progress = PassiveProgressIndicator()
    var placeholder: String? { didSet { if placeholder != oldValue { localize() } } }
    private var selectionObserver: NSObjectProtocol?
    private var clearVisible = false, progressVisible = false
    var onSelectionChange: (() -> Void)?
    var onChange: (() -> Void)?
    var onClear: (() -> Void)?
    var onRecent: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?
    var hasRecentQueries = false { didSet { recent.isHidden = !hasRecentQueries; needsLayout = true } }
    var indexing = false { didSet { updateAccessory() } }
    var ghostSuffix: String? {
        didSet { updateGhostOverlay() }
    }
    var text: String {
        get { input.stringValue }
        set {
            let baseFont = input.font ?? .systemFont(ofSize: 21)
            input.attributedStringValue = QuerySyntaxHighlighter.attributedString(newValue, font: baseFont)
            if input.currentEditor() === editor {
                editor.applySyntaxHighlighting()
            }
            updateAccessory()
            updateGhostOverlay()
        }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        glass.image = Theme.symbol("magnifyingglass", size: 18, weight: .semibold)
        glass.contentTintColor = Theme.turboAccent(self)
        input.font = .systemFont(ofSize: 20); input.textColor = .labelColor
        input.allowsEditingTextAttributes = false
        input.isBordered = false; input.drawsBackground = false; input.focusRingType = .none
        input.cell?.isScrollable = true; input.cell?.usesSingleLineMode = true
        input.lineBreakMode = .byClipping
        input.placeholderAttributedString = NSAttributedString(string: placeholder ?? L10n.text("placeholder"), attributes: [.font: input.font!, .foregroundColor: NSColor.placeholderTextColor])
        input.delegate = self
        editor.isFieldEditor = true
        editor.onLayoutOrTextChange = { [weak self] in self?.updateGhostOverlay() }
        selectionObserver = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: editor, queue: .main) { [weak self] _ in
            self?.updateGhostOverlay()
            self?.onSelectionChange?()
        }
        editor.handleKey = { [weak self] event in self?.onKey?(event) ?? false }
        ghostOverlay.font = input.font!
        recent.isBordered = false; recent.image = Theme.symbol("clock", size: 15, weight: .regular)
        recent.contentTintColor = .tertiaryLabelColor; recent.target = self; recent.action = #selector(showRecent)
        recent.isHidden = true; recent.toolTip = L10n.text("search.recentQueries")
        recent.setAccessibilityLabel(L10n.text("search.recentQueries"))
        clear.isBordered = false; clear.image = Theme.symbol("xmark.circle.fill", size: 15, weight: .regular)
        clear.contentTintColor = .tertiaryLabelColor; clear.target = self; clear.action = #selector(clearText)
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped = false
        [clear, progress].forEach { $0.wantsLayer = true; $0.alphaValue = 0 }
        turboBadge.wantsLayer = true
        [searchWell, glass, input, ghostOverlay, turboBadge, recent, clear, progress].forEach(addSubview)
        updateAccessory()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        glass.contentTintColor = Theme.turboAccent(self)
    }
    func localize() {
        input.placeholderAttributedString = NSAttributedString(string: placeholder ?? L10n.text("placeholder"), attributes: [.font: input.font!, .foregroundColor: NSColor.placeholderTextColor])
        recent.toolTip = L10n.text("search.recentQueries")
        recent.setAccessibilityLabel(L10n.text("search.recentQueries"))
    }
    override func layout() {
        super.layout()
        searchWell.frame = NSRect(x: 14, y: 10, width: max(0, bounds.width - 28), height: bounds.height - 20)
        glass.frame = NSRect(x: 27, y: (bounds.height - 20) / 2, width: 20, height: 20)
        let trailingReserve: CGFloat = hasRecentQueries ? 148 : 118
        input.frame = NSRect(x: 56, y: (bounds.height - 28) / 2, width: max(0, bounds.width - 56 - trailingReserve), height: 28)
        ghostOverlay.frame = input.frame
        let badgeW: CGFloat = 48, badgeH: CGFloat = 18
        let badgeX = hasRecentQueries ? bounds.width - 80 - badgeW : bounds.width - 28 - badgeW
        turboBadge.frame = NSRect(x: badgeX, y: (bounds.height - badgeH) / 2, width: badgeW, height: badgeH)
        recent.frame = NSRect(x: bounds.width - 70, y: (bounds.height - 16) / 2, width: 16, height: 16)
        clear.frame = NSRect(x: bounds.width - 44, y: (bounds.height - 16) / 2, width: 16, height: 16)
        progress.frame = NSRect(x: bounds.width - 44, y: (bounds.height - 16) / 2, width: 16, height: 16)
        updateGhostOverlay()
    }
    private func updateGhostOverlay() {
        guard let suffix = ghostSuffix, !suffix.isEmpty, !editor.hasMarkedText() else {
            ghostOverlay.suffix = ""
            return
        }
        let currentText = text
        guard !currentText.isEmpty else {
            ghostOverlay.suffix = ""
            return
        }
        let baseFont = input.font ?? .systemFont(ofSize: 21)
        if input.currentEditor() === editor {
            let nsLen = (editor.string as NSString).length
            let sel = editor.selectedRange()
            guard sel.location == nsLen && sel.length == 0 else {
                ghostOverlay.suffix = ""
                return
            }
            if let lm = editor.layoutManager, let tc = editor.textContainer {
                lm.ensureLayout(for: tc)
                let glyphCount = lm.numberOfGlyphs
                if glyphCount > 0 {
                    var rect = lm.boundingRect(forGlyphRange: NSRange(location: glyphCount - 1, length: 1), in: tc)
                    rect.origin.x += editor.textContainerOrigin.x
                    rect.origin.y += editor.textContainerOrigin.y
                    let inOverlay = ghostOverlay.convert(rect, from: editor)
                    if inOverlay.maxX >= 0 && inOverlay.maxX < ghostOverlay.bounds.width - 14 {
                        ghostOverlay.font = baseFont
                        ghostOverlay.textOriginX = ceil(inOverlay.maxX)
                        ghostOverlay.textBaselineY = inOverlay.origin.y
                        ghostOverlay.suffix = suffix
                        return
                    }
                    ghostOverlay.suffix = ""
                    return
                }
            }
        }
        let styled = QuerySyntaxHighlighter.attributedString(currentText, font: baseFont)
        let measured = styled.size()
        ghostOverlay.font = baseFont
        ghostOverlay.textOriginX = ceil(measured.width) + 2
        ghostOverlay.textBaselineY = max(0, (ghostOverlay.bounds.height - measured.height) / 2)
        ghostOverlay.suffix = suffix
    }
    func focus(selectAll: Bool = false) {
        window?.makeFirstResponder(input)
        if selectAll { input.selectText(nil) }
        else if let current = input.currentEditor() {
            let end = (current.string as NSString).length
            current.selectedRange = NSRange(location: end, length: 0)
        }
        editor.applySyntaxHighlighting()
        updateGhostOverlay()
    }
    func acceptGhostSuggestion() -> Bool {
        guard let suffix = ghostSuffix, !suffix.isEmpty else { return false }
        let updated = text + suffix
        ghostSuffix = nil
        text = updated
        if let current = input.currentEditor() {
            let end = (updated as NSString).length
            current.selectedRange = NSRange(location: end, length: 0)
        }
        updateGhostOverlay()
        return true
    }
    deinit { if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) } }
    func controlTextDidBeginEditing(_ obj: Notification) { editor.applySyntaxHighlighting(); updateGhostOverlay() }
    func controlTextDidEndEditing(_ obj: Notification) {
        ghostSuffix = nil
        let baseFont = input.font ?? .systemFont(ofSize: 21)
        input.attributedStringValue = QuerySyntaxHighlighter.attributedString(input.stringValue, font: baseFont)
        onSelectionChange?()
    }
    func controlTextDidChange(_ obj: Notification) { editor.applySyntaxHighlighting(); updateAccessory(); onChange?(); updateGhostOverlay() }
    @objc func clearText() { onClear?(); ghostSuffix = nil; text = ""; focus(); onChange?() }
    @objc private func showRecent() { onRecent?() }
    private func accessory(_ view: NSView, visible: Bool) {
        let animate = window?.isVisible == true
        view.isHidden = false
        Theme.Motion.opacity(view, to: visible ? 1 : 0, using: animate ? Theme.Motion.basic(Theme.Motion.crossfade) : nil)
        if let layer = view.layer {
            let frame = layer.frame; layer.anchorPoint = CGPoint(x: 0.5, y: 0.5); layer.frame = frame
            Theme.Motion.animate(layer, "transform.scale", to: visible ? 1 : Theme.Motion.accessoryScale, using: animate ? Theme.Motion.basic(Theme.Motion.crossfade) : nil)
        }
    }
    private func updateAccessory() {
        let showClear = !indexing && !text.isEmpty
        turboBadge.isHidden = indexing || !text.isEmpty
        if clearVisible != showClear { clearVisible = showClear; accessory(clear, visible: showClear) }
        clear.isEnabled = showClear
        if progressVisible != indexing {
            progressVisible = indexing
            if indexing { progress.startAnimation(nil) }
            accessory(progress, visible: indexing)
            if !indexing {
                DispatchQueue.main.asyncAfter(deadline: .now() + Theme.Motion.crossfade) { [weak self] in
                    if self?.indexing == false { self?.progress.stopAnimation(nil) }
                }
            }
        }
    }
}
