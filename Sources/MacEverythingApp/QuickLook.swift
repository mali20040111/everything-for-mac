import AppKit
import Quartz

final class QuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var selectedURL: (() -> URL?)?
    var selectedURLs: (() -> [URL])?
    var onKey: ((NSEvent) -> Bool)?
    var onClose: (() -> Void)?
    private var keyMonitor: Any?
    var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }
    private var previewURLs: [URL] {
        if let urls = selectedURLs?(), !urls.isEmpty { return urls }
        return selectedURL?().map { [$0] } ?? []
    }
    deinit { stopKeyMonitor() }
    func toggle() {
        if isVisible { close() }
        else if !previewURLs.isEmpty {
            // SearchPanel is a nonactivating panel on an accessory app; activate so QLPreviewPanel actually receives Esc/Space.
            NSApp.activate(ignoringOtherApps: true)
            let panel = QLPreviewPanel.shared()!
            panel.makeKeyAndOrderFront(nil)
            panel.updateController()
            startKeyMonitor()
        }
    }
    func close() {
        stopKeyMonitor()
        guard QLPreviewPanel.sharedPreviewPanelExists() else { return }
        let wasVisible = QLPreviewPanel.shared().isVisible
        QLPreviewPanel.shared().orderOut(nil)
        if wasVisible { onClose?() }
    }
    func begin(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
        startKeyMonitor()
    }
    func end(_ panel: QLPreviewPanel) {
        stopKeyMonitor()
        panel.dataSource = nil
        panel.delegate = nil
    }
    private func startKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if self.handleEvent(event) { return nil }
            return event
        }
    }
    private func stopKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
    func refresh() { if isVisible { QLPreviewPanel.shared().reloadData() } }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let urls = previewURLs
        return urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        handleEvent(event)
    }
    private func handleEvent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let modifiers = flags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // Space always dismisses an open Quick Look panel, even if opened via Cmd+Y in input mode.
        if event.keyCode == 49 && modifiers.isEmpty {
            close(); return true
        }
        if event.keyCode == 53 || (flags.contains(.command) && key == "y") {
            close(); return true
        }
        if [125, 126, 116, 121, 115, 119].contains(event.keyCode) {
            let handled = onKey?(event) ?? false; refresh(); return handled
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            close()
            return onKey?(event) ?? false
        }
        if flags.contains(.command) && (key == "c" || event.keyCode == 51) {
            let handled = onKey?(event) ?? false
            if event.keyCode == 51 { refresh() }
            return handled
        }
        return false
    }
}
