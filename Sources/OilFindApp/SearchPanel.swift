import AppKit
import QuartzCore

final class PanelSurface: FlippedView {
    private let effect = NSVisualEffectView()
    private let snapshot: Bool
    init(snapshot: Bool) {
        self.snapshot = snapshot
        super.init(frame: NSRect(origin: .zero, size: Theme.panelSize))
        wantsLayer = true; layer?.cornerRadius = Theme.corner; layer?.cornerCurve = .continuous; layer?.masksToBounds = true
        if !snapshot {
            effect.material = .popover; effect.blendingMode = .behindWindow; effect.state = .active
            let mask = NSImage(size: NSSize(width: 40, height: 40), flipped: false) { rect in
                NSColor.black.setFill(); NSBezierPath(roundedRect: rect, xRadius: Theme.corner, yRadius: Theme.corner).fill(); return true
            }
            mask.capInsets = NSEdgeInsets(top: Theme.corner, left: Theme.corner, bottom: Theme.corner, right: Theme.corner)
            mask.resizingMode = .stretch; effect.maskImage = mask
            addSubview(effect)
        }
        addSubview(SurfaceTint(snapshot: snapshot))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout(); effect.frame = bounds
        subviews.first(where: { $0 is SurfaceTint })?.frame = bounds
    }
}

private final class SurfaceTint: NSView {
    let snapshot: Bool
    init(snapshot: Bool) { self.snapshot = snapshot; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let dark = Theme.dark(self)
        let r = Theme.corner
        let path = NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r)
        if snapshot {
            NSColor(srgbRed: dark ? 28/255 : 246/255, green: dark ? 30/255 : 247/255, blue: dark ? 36/255 : 251/255, alpha: 1).setFill(); path.fill()
        }
        (dark ? NSColor(srgbRed: 0.06, green: 0.07, blue: 0.11, alpha: 0.28) : NSColor(srgbRed: 0.98, green: 0.99, blue: 1.0, alpha: 0.36)).setFill(); path.fill()

        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        // Subtle architectural header and footer chrome bands (non-flipped coords: top is maxY, bottom is 0).
        let bandColor = dark ? NSColor.white.withAlphaComponent(0.025) : NSColor.black.withAlphaComponent(0.022)
        bandColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: Theme.footerHeight).fill()
        // Subtle Turbo accent highlight along the top edge.
        Theme.turboAccent(self).withAlphaComponent(dark ? 0.45 : 0.32).setFill()
        NSRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2).fill()
        NSGraphicsContext.restoreGraphicsState()

        let pixel = Theme.pixel(self)
        (dark ? NSColor.white.withAlphaComponent(0.15) : NSColor.black.withAlphaComponent(0.10)).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: pixel / 2, dy: pixel / 2), xRadius: r - pixel / 2, yRadius: r - pixel / 2)
        border.lineWidth = pixel; border.stroke()
    }
}

enum PanelSource: String {
    case hotkey, menu, reopen, welcome, settings, indexing, interaction
}

// NSWindow has no public presentation layer. NSAnimation keeps alphaValue at the
// displayed value, allowing a reversal to start from that exact alpha.
private final class WindowFade: NSAnimation, NSAnimationDelegate {
    weak var window: NSWindow?
    let startAlpha: CGFloat, endAlpha: CGFloat
    var completion: (() -> Void)?
    init(window: NSWindow, target: CGFloat, duration: Double, curve: NSAnimation.Curve, completion: (() -> Void)? = nil) {
        self.window = window; startAlpha = window.alphaValue; endAlpha = target; self.completion = completion
        super.init(duration: duration, animationCurve: curve)
        animationBlockingMode = .nonblocking; frameRate = 60; delegate = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var currentProgress: NSAnimation.Progress {
        get { super.currentProgress }
        set {
            super.currentProgress = newValue
            window?.alphaValue = startAlpha + (endAlpha - startAlpha) * CGFloat(currentValue)
        }
    }
    func animationDidEnd(_ animation: NSAnimation) { window?.alphaValue = endAlpha; completion?() }
}

final class SearchPanel: NSPanel {
    let searchController: SearchViewController
    private(set) var hiding = false
    private var animationGeneration = 0
    private var fade: WindowFade?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    init(snapshot: Bool = false) {
        searchController = SearchViewController(snapshot: snapshot)
        super.init(contentRect: NSRect(origin: .zero, size: Theme.panelSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating; collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false; hidesOnDeactivate = false; isOpaque = false; backgroundColor = .clear; hasShadow = true
        isReleasedWhenClosed = false
        contentViewController = searchController; delegate = searchController
        searchController.hidePanel = { [weak self] in self?.hide(source: .interaction) }
        searchController.onPreviewPaneToggle = { [weak self] in self?.updateSizeForPreview(animated: true) }
        if let layer = contentView?.layer {
            let frame = layer.frame; layer.anchorPoint = CGPoint(x: 0.5, y: 0.5); layer.frame = frame
        }
        invalidateShadow()
    }
    func toggle(source: PanelSource = .hotkey) {
        if isVisible && isKeyWindow && !hiding { hide(source: source) } else { show(source: source) }
    }
    private func preferredSize(for screen: NSScreen) -> NSSize {
        let wide = searchController.previewPaneVisible
        let maxW: CGFloat = wide ? 1080 : 800
        let maxH: CGFloat = wide ? 620 : 560
        return NSSize(width: min(maxW, screen.visibleFrame.width - 80), height: min(maxH, screen.visibleFrame.height - 120))
    }
    func updateSizeForPreview(animated: Bool) {
        guard isVisible, let screen = self.screen ?? NSScreen.main else { return }
        let size = preferredSize(for: screen)
        let target = NSRect(x: (frame.midX - size.width / 2).rounded(), y: (frame.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        setFrame(target, display: true, animate: animated && !Theme.Motion.reduced)
        contentView?.needsLayout = true
    }
    func show(source: PanelSource = .interaction) {
        let cold = !isVisible
        if cold {
            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
            let size = preferredSize(for: screen)
            let frame = NSRect(x: (screen.frame.midX - size.width / 2).rounded(), y: (screen.frame.midY - size.height / 2).rounded(), width: size.width, height: size.height)
            setFrame(frame, display: false)
        }
        AppLog.logger.info("panel show source=\(source.rawValue, privacy: .public)")
        animationGeneration += 1; hiding = false; fade?.stop()
        contentView?.layoutSubtreeIfNeeded()
        if let layer = contentView?.layer {
            if cold {
                alphaValue = 0
                let transform = CATransform3DScale(CATransform3DMakeTranslation(0, Theme.Motion.panelInOffset, 0), Theme.Motion.panelInScale, Theme.Motion.panelInScale, 1)
                Theme.Motion.animate(layer, "transform", to: NSValue(caTransform3D: Theme.Motion.reduced ? CATransform3DIdentity : transform), using: nil)
            }
            Theme.Motion.animate(layer, "transform", to: NSValue(caTransform3D: CATransform3DIdentity), using: Theme.Motion.reduced ? nil : Theme.Motion.panelIn)
        }
        orderFrontRegardless(); makeKey()
        searchController.panelWillShow(); searchController.searchField.focus(selectAll: true)
        fade = WindowFade(window: self, target: 1, duration: Theme.Motion.reduced ? Theme.Motion.reducedFade : Theme.Motion.panelInFade, curve: .easeOut)
        fade?.start()
    }
    func hide(source: PanelSource = .interaction) {
        searchController.panelDidHide()
        guard isVisible, !hiding else { return }
        AppLog.logger.info("panel hide source=\(source.rawValue, privacy: .public)")
        animationGeneration += 1; let token = animationGeneration
        hiding = true; fade?.stop(); searchController.results.cancelPress()
        if let layer = contentView?.layer {
            let target = CATransform3DMakeScale(Theme.Motion.panelOutScale, Theme.Motion.panelOutScale, 1)
            Theme.Motion.animate(layer, "transform", to: NSValue(caTransform3D: Theme.Motion.reduced ? CATransform3DIdentity : target), using: Theme.Motion.reduced ? nil : Theme.Motion.basic(Theme.Motion.panelOut, .easeIn))
        }
        fade = WindowFade(window: self, target: 0, duration: Theme.Motion.reduced ? Theme.Motion.reducedFade : Theme.Motion.panelOut, curve: .easeIn) { [weak self] in
            guard let self, self.hiding, self.animationGeneration == token else { return }
            self.orderOut(nil); self.searchController.quickLook.close(); self.hiding = false
        }
        fade?.start()
    }
    override func keyDown(with event: NSEvent) {
        if !searchController.handleKey(event) { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !searchController.searchField.editor.hasMarkedText(), searchController.handleKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }
}
