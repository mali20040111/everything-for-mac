import AppKit
import QuartzCore
import MacEverythingCore

private final class KeyHint: FlippedView {
    var key: String { didSet { if key != oldValue { needsLayout = true; needsDisplay = true } } }
    var onPress: (() -> Void)?
    private let label = Theme.label(11.5, .regular, .tertiaryLabelColor)
    private let keyFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    private var capWidth: CGFloat { max(18, ceil(Theme.textWidth(key, font: keyFont)) + 10) }
    private var labelWidth: CGFloat { ceil(label.fittingSize.width) }
    var desiredWidth: CGFloat { 4 + capWidth + 5 + labelWidth + 4 }
    func localize(_ text: String) { label.stringValue = text; needsLayout = true }
    init(_ key: String, _ text: String) {
        self.key = key; super.init(frame: .zero); label.stringValue = text; addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { if onPress != nil { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { if onPress != nil { pressed = true } }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onPress?() }
    }
    override func layout() { super.layout(); label.frame = NSRect(x: 4 + capWidth + 5, y: 2, width: labelWidth, height: 16) }
    override func draw(_ dirtyRect: NSRect) {
        if hovered || pressed {
            NSColor.labelColor.withAlphaComponent(pressed ? 0.11 : 0.06).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: NSRect(x: 4, y: 1, width: capWidth, height: 18), xRadius: 5, yRadius: 5).fill()
        let size = (key as NSString).size(withAttributes: [.font: keyFont])
        (key as NSString).draw(at: NSPoint(x: 4 + (capWidth - size.width) / 2, y: 1 + (18 - size.height) / 2), withAttributes: [.font: keyFont, .foregroundColor: NSColor.secondaryLabelColor])
    }
}

final class FooterBar: FlippedView {
    private let toast = Theme.label(11.5, .regular, .labelColor)
    private var toastTimer: Timer?
    private var toastContent: (ToastKind, String)?
    private let status = Theme.label(11.5, .regular, .tertiaryLabelColor)
    private let hints = [
        KeyHint("↩", L10n.text("hint.open")),
        KeyHint("⌘↩", L10n.text("hint.reveal")),
        KeyHint("⌘Y", L10n.text("hint.preview")),
        KeyHint("⌘C", L10n.text("hint.copy")),
        KeyHint("⌥⌘C", L10n.text("hint.copyPath"))
    ]
    private let settings = SettingsButton()
    private let quitButton = QuitButton()
    var onOpen: (() -> Void)?
    var onReveal: (() -> Void)?
    var onPreview: (() -> Void)?
    var onCopy: (() -> Void)?
    var onCopyPath: (() -> Void)?
    var onSyntax: (() -> Void)?
    var onSettings: (() -> Void)?
    var onQuit: (() -> Void)?
    private let syntax = KeyHint("⌘/", L10n.text("hint.syntax"))
    var fileActions = true { didSet { if fileActions != oldValue { hints[3].localize(L10n.text(fileActions ? "hint.copy" : "hint.copyResult")); needsLayout = true } } }
    var spacePreview = false { didSet { if spacePreview != oldValue { updatePreviewKey() } } }
    var previewKey: String { spacePreview ? L10n.text("hint.space") : "⌘Y" }
    private func updatePreviewKey() { hints[2].key = previewKey; needsLayout = true }
    var warning = false { didSet { if warning != oldValue { status.textColor = warning ? .systemOrange : .tertiaryLabelColor; needsLayout = true } } }
    var text: String { get { status.stringValue } set { if status.stringValue != newValue { status.stringValue = newValue } } }
    var actionable = false { didSet { if actionable != oldValue { hints.forEach { $0.isHidden = !actionable }; needsLayout = true } } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        status.wantsLayer = true; toast.wantsLayer = true; toast.alphaValue = 0
        toast.lineBreakMode = .byTruncatingMiddle
        addSubview(status); addSubview(toast); hints.forEach(addSubview); addSubview(syntax); addSubview(quitButton); addSubview(settings)
        hints[0].onPress = { [weak self] in self?.onOpen?() }
        hints[1].onPress = { [weak self] in self?.onReveal?() }
        hints[2].onPress = { [weak self] in self?.onPreview?() }
        hints[3].onPress = { [weak self] in self?.onCopy?() }
        hints[4].onPress = { [weak self] in self?.onCopyPath?() }
        syntax.onPress = { [weak self] in self?.onSyntax?() }
        settings.onPress = { [weak self] in self?.onSettings?() }
        quitButton.onPress = { [weak self] in self?.onQuit?() }
        actionable = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func showToast(_ kind: ToastKind, value: String, snapshot: Bool = false) {
        toastContent = (kind, value)
        toastTimer?.invalidate()
        toast.stringValue = Presentation.toastText(kind, value: value, chinese: L10n.chinese)
        let wasVisible = (toast.layer?.presentation()?.opacity ?? Float(toast.alphaValue)) > 0
        Theme.Motion.opacity(status, to: 0, using: snapshot ? nil : Theme.Motion.basic(Theme.Motion.toastIn))
        Theme.Motion.opacity(toast, to: 1, using: snapshot ? nil : Theme.Motion.basic(Theme.Motion.toastIn))
        if let layer = toast.layer {
            Theme.Motion.animate(layer, "transform.translation.y", to: 0, using: snapshot ? nil : Theme.Motion.basic(Theme.Motion.toastIn, .easeOut), from: wasVisible ? nil : Theme.Motion.toastOffset)
        }
        if !snapshot {
            toastTimer = Timer.scheduledTimer(withTimeInterval: Theme.Motion.toastIn + Theme.Motion.toastStay, repeats: false) { [weak self] _ in
                guard let self else { return }
                Theme.Motion.opacity(self.toast, to: 0, using: Theme.Motion.basic(Theme.Motion.toastOut))
                Theme.Motion.opacity(self.status, to: 1, using: Theme.Motion.basic(Theme.Motion.toastOut))
            }
        }
    }
    func localize() {
        updatePreviewKey()
        for (hint, key) in zip(hints, ["open", "reveal", "preview", "copy", "copyPath"]) {
            hint.localize(L10n.text("hint." + (key == "copy" && !fileActions ? "copyResult" : key)))
        }
        syntax.localize(L10n.text("hint.syntax")); settings.localize(); quitButton.localize()
        if let (kind, value) = toastContent { toast.stringValue = Presentation.toastText(kind, value: value, chinese: L10n.chinese) }
        needsLayout = true
    }
    deinit { toastTimer?.invalidate() }
    override func layout() {
        super.layout()
        settings.frame = NSRect(x: bounds.width - 18 - settings.desiredWidth, y: 4, width: settings.desiredWidth, height: 26)
        quitButton.frame = NSRect(x: settings.frame.minX - 6 - quitButton.desiredWidth, y: 4, width: quitButton.desiredWidth, height: 26)
        let gap: CGFloat = 6
        let minStatusWidth: CGFloat = 140
        let budget = max(0, quitButton.frame.minX - 10 - (22 + minStatusWidth + 14))
        let candidateActionHints = fileActions ? hints : [hints[0], hints[3]]
        var chosen: [KeyHint] = actionable && !warning ? candidateActionHints + [syntax] : [syntax]
        func totalWidth(_ list: [KeyHint]) -> CGFloat {
            guard !list.isEmpty else { return 0 }
            return list.reduce(0) { $0 + $1.desiredWidth } + CGFloat(list.count - 1) * gap
        }
        // On narrow widths (e.g. preview pane hidden), progressively drop lower-priority hints to protect status text.
        let dropOrder = [hints[2], hints[1], hints[3], hints[4], hints[0]]
        for drop in dropOrder where totalWidth(chosen) > budget {
            chosen.removeAll { $0 === drop }
        }
        for hint in hints { hint.isHidden = !chosen.contains(where: { $0 === hint }) }
        syntax.isHidden = !chosen.contains(where: { $0 === syntax })
        var x = quitButton.frame.minX - 10 - totalWidth(chosen)
        status.frame = NSRect(x: 22, y: 9, width: max(0, x - 34), height: 16)
        toast.frame = status.frame
        for hint in chosen { hint.frame = NSRect(x: x, y: 7, width: hint.desiredWidth, height: 20); x += hint.desiredWidth + gap }
    }
}
