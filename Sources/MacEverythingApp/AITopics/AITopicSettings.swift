import SwiftUI

struct AITopicSettings: View {
    @ObservedObject var manager: AITopicManager
    private func text(_ key: String, _ value: String? = nil) -> String { value.map { L10n.text(key, $0) } ?? L10n.text(key) }
    private func providerKey(_ provider: AITopicProvider) -> String {
        switch provider {
        case .claude: return "topicsClaudeProvider"
        case .codex: return "topicsCodexProvider"
        case .antigravity: return "topicsAntigravityProvider"
        case .harness: return "topicsHarnessProvider"
        case .workbuddy: return "topicsWorkBuddyProvider"
        case .cursor: return "topicsCursorProvider"
        case .opencode: return "topicsOpenCodeProvider"
        }
    }
    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 5) {
                Toggle(text("topicsEnabled"), isOn: Binding(get: { manager.enabled }, set: manager.setEnabled))
                Text(text("topicsPrivacy")).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Toggle(text("topicsLiveSync"), isOn: Binding(get: { manager.liveSync }, set: manager.setLiveSync))
                    .disabled(!manager.enabled)
                Text(text("topicsLiveSyncHint")).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if manager.visibleProviders.isEmpty {
                Text(text("topicsNoInstalledProviders"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(manager.visibleProviders, id: \.rawValue) { provider in
                    providerRow(providerKey(provider), provider: provider)
                }
            }
            Toggle(text("topicsIncludeArchived"), isOn: Binding(get: { manager.includeArchived }, set: manager.setIncludeArchived))
                .padding(.vertical, 5)
            HStack {
                if manager.indexing {
                    Text(text("topicsBuildingShort")).font(.footnote).foregroundStyle(.secondary)
                } else if manager.failed {
                    Button(text("action.retry")) { manager.syncNow() }
                } else {
                    Text(text("topicsDone", String(manager.count)) + " · " + text("topicsSize", ByteCountFormatter.string(fromByteCount: manager.diskBytes, countStyle: .file)))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Button(text("topicsSyncNow")) { manager.syncNow() }
                    .disabled(!manager.enabled || manager.indexing)
            }
        }
    }
    private func providerRow(_ key: String, provider: AITopicProvider) -> some View {
        let count = manager.providerSummaries[provider]?.count ?? 0
        let label = count > 0 ? "\(text(key)) (\(count))" : text(key)
        return Toggle(label, isOn: Binding(
            get: { manager.isProviderEnabled(provider) },
            set: { manager.setProviderEnabled(provider, enabled: $0) }
        ))
        .padding(.vertical, 5)
    }
}
