import AppKit
import QuartzCore

enum QuerySyntaxHighlighter {
    enum TokenKind { case filterName, filterArg, quoted, op, word }
    struct Token { let range: NSRange; let kind: TokenKind }

    static let knownFilters: Set<String> = [
        "ext", "noext", "kind", "file", "folder", "dir",
        "app", "application", "exe",
        "doc", "document",
        "image", "img", "pic", "picture", "photo",
        "video", "movie",
        "audio", "music",
        "code",
        "archive", "zip",
        "size", "dm",
        "path", "case", "regex", "depth", "len", "parent",
        "ww", "wholeword", "wfn", "wholefilename"
    ]

    static let completionKeywords: [String] = [
        "ext:", "noext:",
        "kind:code", "kind:folder", "kind:app", "kind:doc", "kind:image", "kind:video", "kind:audio", "kind:archive",
        "file:", "folder:", "dir:",
        "app:", "application:", "exe:",
        "music:", "audio:",
        "video:", "movie:",
        "image:", "pic:", "photo:",
        "doc:", "document:",
        "code:",
        "archive:", "zip:",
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

    static func attributes(for kind: TokenKind, mediumFont: NSFont, semiboldFont: NSFont) -> [NSAttributedString.Key: Any]? {
        switch kind {
        case .filterName: return [.foregroundColor: NSColor.systemPurple, .font: mediumFont]
        case .filterArg: return [.foregroundColor: NSColor.systemBlue]
        case .quoted: return [.foregroundColor: NSColor.systemOrange]
        case .op: return [.foregroundColor: NSColor.systemRed, .font: semiboldFont]
        case .word: return nil
        }
    }

    static func apply(to storage: NSMutableAttributedString, font: NSFont) {
        let full = NSRange(location: 0, length: storage.length)
        guard full.length > 0 else { return }
        storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: full)
        let mediumFont = NSFont.systemFont(ofSize: font.pointSize, weight: .medium)
        let semiboldFont = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        for token in tokenize(storage.string) {
            guard NSMaxRange(token.range) <= storage.length,
                  let attrs = attributes(for: token.kind, mediumFont: mediumFont, semiboldFont: semiboldFont) else { continue }
            storage.addAttributes(attrs, range: token.range)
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
    var onPointerInteraction: (() -> Void)?
    private var isHighlighting = false

    override func mouseDown(with event: NSEvent) {
        onPointerInteraction?()
        super.mouseDown(with: event)
    }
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
                guard NSMaxRange(token.range) <= full.length,
                      let attrs = QuerySyntaxHighlighter.attributes(for: token.kind, mediumFont: mediumFont, semiboldFont: semiboldFont) else { continue }
                layoutManager.addTemporaryAttributes(attrs, forCharacterRange: token.range)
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
    var font: NSFont = .systemFont(ofSize: 21) { didSet { if font != oldValue { needsDisplay = true } } }

    private var availableWidth: CGFloat { bounds.width - textOriginX - 4 }
    var drawableSuffix: String? {
        !suffix.isEmpty && !isHidden && availableWidth > 14 ? suffix : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let suffix = drawableSuffix else { return }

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

final class SearchField: FlippedView, NSTextFieldDelegate {
    let input = NSTextField()
    let editor = SearchEditor()
    private let ghostOverlay = GhostOverlayView(frame: .zero)
    private let glass = NSImageView()
    private let recent = NSButton()
    private let clear = NSButton()
    private let progress = PassiveProgressIndicator()
    var placeholder: String? { didSet { if placeholder != oldValue { localize() } } }
    private var selectionObserver: NSObjectProtocol?
    private var clearVisible = false, progressVisible = false
    var onSelectionChange: (() -> Void)?
    var onEditorInteraction: (() -> Void)?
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
        glass.image = Theme.symbol("magnifyingglass", size: 19, weight: .medium)
        glass.contentTintColor = .secondaryLabelColor
        input.font = .systemFont(ofSize: 21); input.textColor = .labelColor
        input.allowsEditingTextAttributes = false
        input.isBordered = false; input.drawsBackground = false; input.focusRingType = .none
        input.cell?.isScrollable = true; input.cell?.usesSingleLineMode = true
        input.lineBreakMode = .byClipping
        input.delegate = self
        editor.isFieldEditor = true
        editor.allowsUndo = true
        editor.onLayoutOrTextChange = { [weak self] in self?.updateGhostOverlay() }
        editor.onPointerInteraction = { [weak self] in self?.onEditorInteraction?() }
        selectionObserver = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: editor, queue: .main) { [weak self] _ in
            self?.updateGhostOverlay()
            self?.onSelectionChange?()
        }
        editor.handleKey = { [weak self] event in self?.onKey?(event) ?? false }
        ghostOverlay.font = input.font!
        recent.isBordered = false; recent.image = Theme.symbol("clock", size: 15, weight: .regular)
        recent.contentTintColor = .tertiaryLabelColor; recent.target = self; recent.action = #selector(showRecent)
        recent.isHidden = true
        clear.isBordered = false; clear.image = Theme.symbol("xmark.circle.fill", size: 15, weight: .regular)
        clear.contentTintColor = .tertiaryLabelColor; clear.target = self; clear.action = #selector(clearText)
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped = false
        [clear, progress].forEach { $0.wantsLayer = true; $0.alphaValue = 0 }
        [glass, input, ghostOverlay, recent, clear, progress].forEach(addSubview)
        clear.setAccessibilityElement(false)
        localize()
        updateAccessory()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func localize() {
        input.placeholderAttributedString = NSAttributedString(string: placeholder ?? L10n.text("placeholder"), attributes: [.font: input.font!, .foregroundColor: NSColor.placeholderTextColor])
        recent.toolTip = L10n.text("search.recentQueries")
        recent.setAccessibilityLabel(L10n.text("search.recentQueries"))
        let clearLabel = L10n.text("search.clearText")
        clear.toolTip = clearLabel
        clear.setAccessibilityLabel(clearLabel)
    }
    override func layout() {
        super.layout()
        glass.frame = NSRect(x: 24, y: (bounds.height - 22) / 2, width: 22, height: 22)
        input.frame = NSRect(x: 58, y: (bounds.height - 29) / 2, width: max(0, bounds.width - (hasRecentQueries ? 140 : 112)), height: 29)
        ghostOverlay.frame = input.frame
        recent.frame = NSRect(x: bounds.width - 72, y: (bounds.height - 16) / 2, width: 16, height: 16)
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
        guard input.currentEditor() === editor, !editor.hasMarkedText(),
              ghostSuffix?.isEmpty == false else { return false }
        // The caret or layout may have moved since completion was computed.
        // Only consume a suffix the overlay can actually show at this insertion point.
        updateGhostOverlay()
        guard let suffix = ghostOverlay.drawableSuffix else { return false }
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
    func controlTextDidChange(_ obj: Notification) { updateAccessory(); onChange?() }
    @objc func clearText() { onClear?(); ghostSuffix = nil; text = ""; focus(); onChange?() }
    @objc private func showRecent() { onRecent?() }
    private func accessory(_ view: NSView, visible: Bool) {
        let animate = window?.isVisible == true
        view.isHidden = false
        Theme.Motion.opacity(view, to: visible ? 1 : 0, using: animate ? Theme.Motion.basic(Theme.Motion.crossfade) : nil)
        if let layer = view.layer {
            if layer.anchorPoint != CGPoint(x: 0.5, y: 0.5) {
                let frame = layer.frame; layer.anchorPoint = CGPoint(x: 0.5, y: 0.5); layer.frame = frame
            }
            Theme.Motion.animate(layer, "transform.scale", to: visible ? 1 : Theme.Motion.accessoryScale, using: animate ? Theme.Motion.basic(Theme.Motion.crossfade) : nil)
        }
    }
    private func updateAccessory() {
        let showClear = !indexing && !text.isEmpty
        if clearVisible != showClear {
            clearVisible = showClear
            clear.setAccessibilityElement(showClear)
            accessory(clear, visible: showClear)
        }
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
