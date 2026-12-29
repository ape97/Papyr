import SwiftUI

/// "Check for Updates…" in the app menu: shows the result in Settings, also with the daily check switched off.
struct UpdateCommand: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button("Check for Updates…") { openSettings(); UpdateCheck.shared.checkNow() }
    }
}

/// Install, release notes and skip; used by the notice and by Settings.
private struct UpdateButtons: View {
    private let update = UpdateCheck.shared

    var body: some View {
        HStack(spacing: 8) {
            Button(update.installation == .running ? "Installing…" : "Install") { update.install() }
                .buttonStyle(.borderedProminent)
                .disabled(update.installation == .running || isInstalled)
            Button("Release Notes") { update.openReleasePage() }
            Button("Skip") { update.skip() }.disabled(update.installation == .running || isInstalled)
        }
        .controlSize(.small)
    }

    private var isInstalled: Bool { if case .installed = update.installation { return true }; return false }
}

extension UpdateCheck {
    /// Outcome of the last "Install", if there is something to say.
    var installationMessage: String? {
        switch installation {
        case .failed(let text), .installed(let text): return text
        case .none, .running: return nil
        }
    }
}

/// Small card in the document window and on the start screen, only while there is something to offer or to say.
struct UpdateNotice: View {
    private let update = UpdateCheck.shared

    var body: some View {
        if update.available != nil || update.installation != .none {
            VStack(alignment: .leading, spacing: 8) {
                Label(update.available.map { "Version \($0) available" } ?? "Update", systemImage: "arrow.down.circle.fill")
                    .font(.callout.weight(.medium))
                if let message = update.installationMessage {
                    Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                UpdateButtons()
            }
            .frame(width: 250, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .panelGlass(in: .rect(cornerRadius: 16))
        }
    }
}

/// Settings section: the switch, what it sends, and the last result.
struct UpdateSettings: View {
    private let update = UpdateCheck.shared

    var body: some View {
        Section("Updates") {
            Toggle("Check for updates", isOn: Binding(get: { update.enabled }, set: { update.setEnabled($0) }))
            Text("Once a day, asks GitHub for the latest release number. Nothing else is sent. Nothing is installed until you press Install.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent {
                Button(update.status == .checking ? "Checking…" : "Check Now") { update.checkNow() }
                    .disabled(update.status == .checking)
            } label: {
                Text(statusText).foregroundStyle(update.status == .failed ? .orange : .primary)
                Text("Version \(UpdateCheck.current)")
            }
            if update.available != nil || update.installation != .none {
                if let message = update.installationMessage { Text(message).font(.caption).foregroundStyle(.orange) }
                UpdateButtons()
            }
        }
    }

    private var statusText: String {
        switch update.status {
        case .checking: return "Checking…"
        case .failed: return "Couldn't reach GitHub."
        case .idle:
            if let version = update.available { return "Version \(version) available" }
            if let latest = update.latest, latest == update.skipped, UpdateCheck.isNewer(latest, than: UpdateCheck.current) {
                return "Version \(latest) skipped"
            }
            guard let last = update.lastCheck else { return "Not checked yet" }
            return "Up to date · checked \(last.formatted(.relative(presentation: .named)))"
        }
    }
}
