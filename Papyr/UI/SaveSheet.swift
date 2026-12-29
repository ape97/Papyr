import SwiftUI
import AppKit

/// "Overwrite or copy?" – Enter confirms the preselected (last used) answer.
struct SaveSheet: View {
    @Bindable var ws: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var choice: SaveChoice = .overwrite
    @State private var failure: String?
    @State private var saving = false

    private var file: PDFFile { ws.file }
    private var name: String { file.sourceURL?.lastPathComponent ?? String(localized: "Untitled") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save changes to “\(name)”?").font(.headline)
            if SaveService.hasSource(file) {
                Picker("", selection: $choice) {
                    if SaveService.canOverwrite(file) { Text("Overwrite Original").tag(SaveChoice.overwrite) }
                    Text("Save Copy Next to Original").tag(SaveChoice.copyNext)
                    Text("Save Copy Elsewhere…").tag(SaveChoice.copyElsewhere)
                }
                .pickerStyle(.radioGroup).labelsHidden()
                if choice == .copyNext, let src = file.sourceURL {
                    Text("→ \(SaveService.copyURL(for: src, in: src.deletingLastPathComponent()).lastPathComponent)").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("You'll choose a name and location next.").font(.callout).foregroundStyle(.secondary)
            }
            if ws.redactionCount > 0 {
                Label("\(plural(ws.redactionCount, "redaction mark")) will be applied permanently when you save.", systemImage: "checkmark.shield")
                    .font(.callout).foregroundStyle(.red)
            }
            if file.restrictionsLifted && choice == .overwrite && SaveService.canOverwrite(file) {
                Text("This PDF had editing restrictions; they are removed in the saved file.").font(.callout).foregroundStyle(.secondary)
            }
            if let failure { Text(failure).font(.callout).foregroundStyle(.red) }
            HStack {
                if saving { ProgressView().controlSize(.small); Text("Saving…").font(.callout).foregroundStyle(.secondary) }
                if ws.closeAfterSave || ws.quitAfterSave || ws.updateAnswer != nil {
                    Button("Don't Save", role: .destructive) { discard() }.disabled(saving)
                }
                Spacer()
                Button("Cancel", role: .cancel) { cancel() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button("Save") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(saving)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            let last = SaveService.remembered
            choice = (last == .overwrite && !SaveService.canOverwrite(file)) ? .copyNext : last
        }
        .onDisappear { ws.answerUpdate(false) }   // closed some other way
    }

    private func cancel() {
        ws.closeAfterSave = false; ws.quitAfterSave = false
        ws.answerUpdate(false)
        dismiss()
    }

    private func discard() {
        if ws.updateAnswer != nil {   // before an update nothing is thrown away yet
            ws.discardedAt = file.changeCount
            ws.answerUpdate(true)
            dismiss()
            return
        }
        file.markSaved()
        ws.dirty = false
        dismiss()
        finishPending()
    }

    /// Shows the "Saving…" state first: burn-in, scrubbing and encryption run on the main thread and can take a while.
    private func save() {
        guard !saving else { return }
        saving = true
        failure = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { performSave() }
    }

    private func performSave() {
        defer { saving = false }
        do {
            if SaveService.hasSource(file) { SaveService.remembered = choice }
            guard let saved = try SaveService.save(file, choice: choice) else { return }   // dialog cancelled: stay in the sheet
            if ws.updateAnswer != nil { ws.savedForUpdate = saved }
            ws.dirty = false
            ws.contentChanged()
            dismiss()
            finishPending()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func finishPending() {
        let close = ws.closeAfterSave, quit = ws.quitAfterSave
        ws.closeAfterSave = false; ws.quitAfterSave = false
        ws.answerUpdate(true)
        if close || quit {
            let win = ws.window
            DispatchQueue.main.async {
                win?.close()
                if quit { NSApp.terminate(nil) }
            }
        }
    }
}

/// Keeps the window's edited dot in sync and asks before the window closes with unsaved edits.
struct WindowGuard: NSViewRepresentable {
    let ws: Workspace

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { install(on: v.window) }
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        v.window?.isDocumentEdited = ws.dirty
        // Proxy icon in the title bar: lets the file be dragged out of the window.
        if let window = v.window, window.representedURL == nil, let url = ws.file.sourceURL, !SaveService.isTemporary(url) { window.representedURL = url }
        if ws.window == nil { install(on: v.window) }
    }

    private func install(on window: NSWindow?) {
        guard let window, ws.window == nil else { return }
        ws.window = window
        let g = CloseGuard(ws: ws, original: window.delegate)
        ws.closeGuard = g
        window.delegate = g
    }
}

final class CloseGuard: NSObject, NSWindowDelegate {
    weak var original: NSWindowDelegate?
    weak var ws: Workspace?

    init(ws: Workspace, original: NSWindowDelegate?) { self.ws = ws; self.original = original }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if original?.responds(to: aSelector) == true { return original }
        return super.forwardingTarget(for: aSelector)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let ws, MainActor.assumeIsolated({ ws.dirty }) {
            MainActor.assumeIsolated { ws.closeAfterSave = true; ws.showSaveSheet = true }
            return false
        }
        return original?.windowShouldClose?(sender) ?? true
    }
}
