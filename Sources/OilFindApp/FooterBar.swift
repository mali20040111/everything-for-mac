import AppKit
import QuartzCore
import OilFindCore

private final class KeyHint: FlippedView {
    var key: String { didSet { needsLayout = true; needsDisplay = true } }
    private let label = Theme.label(11.5, .regular, .secondaryLabelColor)
    private let keyFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    private var capWidth: CGFloat { max(20, Theme.textWidth(key, font: keyFont) + 10) }
    private var labelWidth: CGFloat { ceil(label.sizeThatFits(NSSize(width: 400, height: 16)).width) + 4 }
    var desiredWidth: CGFloat { capWidth + 6 + labelWidth }
    func localize(_ text: String) { label.stringValue = text; label.invalidateIntrinsicContentSize(); needsLayout = true }
    init(_ key: String, _ text: String) {
        self.key = key; super.init(frame: .zero)
        label.stringValue = text; label.lineBreakMode = .byClipping
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() { super.layout(); label.frame = NSRect(x: capWidth + 6, y: 1.5, width: max(0, bounds.width - capWidth - 6), height: 16) }
    override func draw(_ dirtyRect: NSRect) {
        let dark = Theme.dark(self)
        let px = Theme.pixel(self)
        let capRect = NSRect(x: 0, y: 0, width: capWidth, height: 19)
        NSColor.labelColor.withAlphaComponent(dark ? 0.10 : 0.06).setFill()
        NSBezierPath(roundedRect: capRect, xRadius: 5, yRadius: 5).fill()
        NSColor.labelColor.withAlphaComponent(dark ? 0.18 : 0.12).setStroke()
        let border = NSBezierPath(roundedRect: capRect.insetBy(dx: px / 2, dy: px / 2), xRadius: 5 - px / 2, yRadius: 5 - px / 2)
        border.lineWidth = px
        border.stroke()
        let size = (key as NSString).size(withAttributes: [.font: keyFont])
        (key as NSString).draw(at: NSPoint(x: (capWidth - size.width) / 2, y: (19 - size.height) / 2), withAttributes: [.font: keyFont, .foregroundColor: NSColor.secondaryLabelColor])
    }
}

private final class StatusDot: FlippedView {
    var color: NSColor = .systemGreen { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        color.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

final class FooterBar: FlippedView {
    private let toast = Theme.label(11.5, .regular, .labelColor)
    private var toastTimer: Timer?
    private var toastContent: (ToastKind, String)?
    private let statusDot = StatusDot(frame: .zero)
    private let status = Theme.label(11.5, .regular, .secondaryLabelColor)
    private let hints = [KeyHint("↩", L10n.text("hint.open")), KeyHint("⌘↩", L10n.text("hint.reveal")), KeyHint("⌘Y", L10n.text("hint.preview")), KeyHint("⌘C", L10n.text("hint.copy"))]
    private let utilityDivider = SeparatorView()
    private let settings = SettingsButton()
    var onSettings: (() -> Void)?
    private let syntax = KeyHint("⌘/", L10n.text("hint.syntax"))
    var fileActions = true { didSet { hints[3].localize(L10n.text(fileActions ? "hint.copy" : "hint.copyResult")); needsLayout = true } }
    var spacePreview = false { didSet { updatePreviewKey() } }
    var previewKey: String { spacePreview ? L10n.text("hint.space") : "⌘Y" }
    private func updatePreviewKey() { hints[2].key = previewKey; needsLayout = true }
    var warning = false {
        didSet {
            status.textColor = warning ? .systemOrange : .secondaryLabelColor
            statusDot.color = warning ? .systemOrange : .systemGreen
            needsLayout = true
        }
    }
    var text: String {
        get { status.stringValue }
        set {
            status.stringValue = newValue
            statusDot.isHidden = newValue.isEmpty
            needsLayout = true
        }
    }
    var actionable = false { didSet { hints.forEach { $0.isHidden = !actionable }; needsLayout = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        statusDot.wantsLayer = true
        status.wantsLayer = true; toast.wantsLayer = true; toast.alphaValue = 0
        toast.lineBreakMode = .byTruncatingMiddle
        addSubview(statusDot); addSubview(status); addSubview(toast); hints.forEach(addSubview); addSubview(utilityDivider); addSubview(syntax); addSubview(settings)
        settings.onPress = { [weak self] in self?.onSettings?() }
        actionable = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func showToast(_ kind: ToastKind, value: String, snapshot: Bool = false) {
        toastContent = (kind, value)
        toastTimer?.invalidate()
        toast.stringValue = Presentation.toastText(kind, value: value, chinese: L10n.chinese)
        let wasVisible = (toast.layer?.presentation()?.opacity ?? Float(toast.alphaValue)) > 0
        Theme.Motion.opacity(statusDot, to: 0, using: snapshot ? nil : Theme.Motion.basic(Theme.Motion.toastIn))
        Theme.Motion.opacity(status, to: 0, using: snapshot ? nil : Theme.Motion.basic(Theme.Motion.toastIn))
        Theme.Motion.opacity(toast, to: 1, using: snapshot ? nil : Theme.Motion.basic(Theme.Motion.toastIn))
        if let layer = toast.layer {
            Theme.Motion.animate(layer, "transform.translation.y", to: 0, using: snapshot ? nil : Theme.Motion.basic(Theme.Motion.toastIn, .easeOut), from: wasVisible ? nil : Theme.Motion.toastOffset)
        }
        if !snapshot {
            toastTimer = Timer.scheduledTimer(withTimeInterval: Theme.Motion.toastIn + Theme.Motion.toastStay, repeats: false) { [weak self] _ in
                guard let self else { return }
                Theme.Motion.opacity(self.toast, to: 0, using: Theme.Motion.basic(Theme.Motion.toastOut))
                Theme.Motion.opacity(self.statusDot, to: 1, using: Theme.Motion.basic(Theme.Motion.toastOut))
                Theme.Motion.opacity(self.status, to: 1, using: Theme.Motion.basic(Theme.Motion.toastOut))
            }
        }
    }
    func localize() {
        updatePreviewKey()
        for (hint, key) in zip(hints, ["open", "reveal", "preview", "copy"]) { hint.localize(L10n.text("hint." + (key == "copy" && !fileActions ? "copyResult" : key))) }
        syntax.localize(L10n.text("hint.syntax")); settings.localize()
        if let (kind, value) = toastContent { toast.stringValue = Presentation.toastText(kind, value: value, chinese: L10n.chinese) }
        needsLayout = true
    }
    deinit { toastTimer?.invalidate() }
    override func layout() {
        super.layout()
        let h = bounds.height
        let px = Theme.pixel(self)
        let activeHints = fileActions ? hints : [hints[0], hints[3]]
        let showActions = actionable && !warning
        hints.forEach { $0.isHidden = !showActions || !activeHints.contains($0) }
        let primaryHints = showActions ? activeHints : []

        // Right utility zone: [divider]  [⌘/ 语法]  [⚙ 设置]
        settings.frame = NSRect(x: bounds.width - 18 - settings.desiredWidth, y: (h - 26) / 2, width: settings.desiredWidth, height: 26)
        let syntaxW = syntax.desiredWidth
        syntax.frame = NSRect(x: settings.frame.minX - 12 - syntaxW, y: (h - 19) / 2, width: syntaxW, height: 19)
        let dividerX = syntax.frame.minX - 14
        utilityDivider.isHidden = primaryHints.isEmpty
        utilityDivider.frame = NSRect(x: dividerX, y: (h - 14) / 2, width: px, height: 14)

        // Left status zone: [dot] [status text]
        let dotSize: CGFloat = 6
        let showDot = !status.stringValue.isEmpty
        statusDot.isHidden = !showDot
        statusDot.frame = NSRect(x: 18, y: (h - dotSize) / 2, width: dotSize, height: dotSize)
        let statusStartX: CGFloat = showDot ? 30 : 18
        let naturalStatusW = status.stringValue.isEmpty ? 0 : Theme.textWidth(status.stringValue, font: status.font!) + 4

        if primaryHints.isEmpty {
            let statusMaxW = max(0, syntax.frame.minX - 16 - statusStartX)
            status.frame = NSRect(x: statusStartX, y: (h - 16) / 2, width: statusMaxW, height: 16)
            toast.frame = NSRect(x: 18, y: (h - 16) / 2, width: max(0, syntax.frame.minX - 34), height: 16)
            return
        }

        // Center primary shortcut zone with balanced spacing between left status and right utilities.
        let sumW = primaryHints.reduce(0) { $0 + $1.desiredWidth }
        let maxAvailForCenterAndStatus = max(0, dividerX - 14 - statusStartX)
        let desiredGap: CGFloat = 16
        let minGap: CGFloat = 10
        let idealStatusW = min(naturalStatusW, max(120, maxAvailForCenterAndStatus - sumW - CGFloat(primaryHints.count - 1) * minGap - 20))
        let centerLeftBound = statusStartX + idealStatusW + 18
        let centerRightBound = dividerX - 16
        let centerSpace = max(0, centerRightBound - centerLeftBound)
        let gap: CGFloat = primaryHints.count > 1
            ? max(minGap, min(desiredGap, (centerSpace - sumW) / CGFloat(primaryHints.count - 1)))
            : 0
        let groupW = sumW + CGFloat(max(0, primaryHints.count - 1)) * gap

        // Center nicely in the middle zone (clamped so it never overlaps status or divider).
        var x = centerLeftBound + max(0, (centerSpace - groupW) / 2)
        if x + groupW > centerRightBound {
            x = max(statusStartX + 40, centerRightBound - groupW)
        }
        status.frame = NSRect(x: statusStartX, y: (h - 16) / 2, width: max(0, x - 16 - statusStartX), height: 16)
        toast.frame = NSRect(x: 18, y: (h - 16) / 2, width: max(0, x - 34), height: 16)

        for hint in primaryHints {
            hint.frame = NSRect(x: x.rounded(), y: (h - 19) / 2, width: hint.desiredWidth, height: 19)
            x += hint.desiredWidth + gap
        }
    }
}
