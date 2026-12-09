import AppKit
import SwiftUI
import MacEverythingCore

struct ExternalDriveSettings: View {
    @ObservedObject var catalog: ExternalDriveCatalog
    var chinese: Bool
    var window: () -> NSWindow?
    private func text(_ key: String, _ argument: String = "") -> String { L10n.text(key, argument) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(text("drivesEnabled"), isOn: Binding(get: { catalog.enabled }, set: catalog.setEnabled))
                .accessibilityIdentifier("external-drives.enabled")
            Text(text("drivesDescription")).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if catalog.ready && catalog.rows.isEmpty {
                Text(text("drivesEmpty")).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(catalog.rows) { row in
                HStack(spacing: 10) {
                    Image(nsImage: icon(row)).resizable().frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.record.name).lineLimit(1).truncationMode(.middle).help(row.record.path)
                        Text(status(row)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Button(text("driveRemoveAction")) { catalog.confirmRemove(row, window: window()) }
                        .buttonStyle(.borderless)
                    Toggle(row.record.name, isOn: Binding(get: { row.record.enabled }, set: { catalog.setDriveEnabled(row.id, $0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .accessibilityIdentifier("external-drive." + row.id)
                .disabled(!catalog.enabled)
            }
        }
        .disabled(!catalog.ready)
    }
    private func icon(_ row: ExternalDriveCatalog.Row) -> NSImage {
        // Do not touch an offline path, which may now point at a different device.
        if row.status == .connected || row.status == .indexing {
            #if DEBUG
            if !catalog.snapshot { return NSWorkspace.shared.icon(forFile: row.record.path) }
            #else
            return NSWorkspace.shared.icon(forFile: row.record.path)
            #endif
        }
        return NSImage(systemSymbolName: "externaldrive", accessibilityDescription: nil) ?? NSImage()
    }
    private static let zhDateFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日"; return f
    }()
    private static let enDateFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "MMM d"; return f
    }()
    private func status(_ row: ExternalDriveCatalog.Row) -> String {
        switch row.status {
        case .connected, .indexing:
            return text(row.status == .connected ? "driveConnected" : "driveIndexing",
                        Presentation.countText(row.count))
        case .offline:
            let formatter = chinese ? Self.zhDateFormatter : Self.enDateFormatter
            return text("driveOffline", formatter.string(from: row.record.lastConnected))
        case .disabled: return text("driveDisabled")
        }
    }
}
