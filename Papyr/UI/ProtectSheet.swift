import SwiftUI

/// Password + permissions for an AES-256 protected copy. The password lives only in this sheet's state.
struct ProtectSheet: View {
    @Bindable var ws: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirm = ""
    @State private var reveal = false
    @State private var allowPrinting = true
    @State private var allowCopying = true
    @State private var failure: String?

    private var supported: Bool { PDFEncryptor.isSupported(password) }
    private var matches: Bool { password == confirm }
    private var canSave: Bool { !password.isEmpty && matches && supported }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Protect with Password").font(.headline)
            Text("Saves a copy that opens only with this password (AES-256). The document in this window stays unprotected.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("Password")
                    field("Password", text: $password)
                }
                GridRow {
                    Text("Confirm")
                    field("Repeat password", text: $confirm)
                }
            }
            HStack {
                Toggle("Show password", isOn: $reveal)
                Spacer()
                if !password.isEmpty { strength }
            }
            if !supported {
                Text("Use only letters A–Z, digits, spaces and common symbols – macOS apps cannot open passwords with accented or non-Latin characters.")
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if !confirm.isEmpty && !matches {
                Text("The passwords do not match.").font(.callout).foregroundStyle(.red)
            }
            Divider()
            Toggle("Allow printing", isOn: $allowPrinting)
            Toggle("Allow copying text", isOn: $allowCopying)
            if let failure { Text(failure).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Button("Save Protected Copy…") { save() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command).disabled(!canSave)
            }
        }
        .padding(22)
        .frame(width: 420)
        .onDisappear { password = ""; confirm = "" }
    }

    @ViewBuilder private func field(_ prompt: LocalizedStringKey, text: Binding<String>) -> some View {
        if reveal { TextField(prompt, text: text).textFieldStyle(.roundedBorder) }
        else { SecureField(prompt, text: text).textFieldStyle(.roundedBorder) }
    }

    /// Length-based hint only; nothing leaves the Mac.
    private var strength: some View {
        let n = password.count
        let (label, color): (LocalizedStringKey, Color) =
            n < 8 ? ("Too short", .red) : n < 12 ? ("Fair", .orange) : n < 16 ? ("Good", .green) : ("Strong", .green)
        return Label(label, systemImage: n < 8 ? "exclamationmark.triangle" : "checkmark.shield")
            .font(.callout).foregroundStyle(color)
    }

    private func save() {
        guard canSave else { return }
        failure = nil
        let permissions = PDFEncryptor.Permissions(printing: allowPrinting, copying: allowCopying, modifying: false, annotating: false)
        do {
            guard try Actions.saveProtectedCopy(ws, password: password, permissions: permissions) != nil else { return }
            close()
            ws.show(String(localized: "Protected copy saved."))
        } catch {
            failure = error.localizedDescription
        }
    }

    private func close() {
        password = ""; confirm = ""
        ws.showPasswordSheet = false
        dismiss()
    }
}
