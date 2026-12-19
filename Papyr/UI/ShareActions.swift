import AppKit
import PDFKit

/// Share sheet and reduced copies. Both work on a snapshot: the open document and the original file stay untouched.
@MainActor
enum ShareActions {
    private static var picker: NSSharingServicePicker?

    static func share(_ ws: Workspace) {
        guard let canvas = ws.canvas else { return }
        let url: URL
        do { url = try Snapshot.tempFile(of: ws.file) } catch { NSAlert(error: error).runModal(); return }
        let picker = NSSharingServicePicker(items: [url])
        Self.picker = picker
        let anchor = NSRect(x: canvas.bounds.maxX - 60, y: canvas.bounds.maxY - 40, width: 1, height: 1)
        picker.show(relativeTo: anchor, of: canvas, preferredEdge: .minY)
    }

    static func saveReducedCopy(_ ws: Workspace) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let base = ws.file.sourceURL?.deletingPathExtension().lastPathComponent ?? "Document"
        panel.nameFieldStringValue = base + " reduced.pdf"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let outcome: Compression.Outcome
        do {
            guard let o = try Compression.writeReducedCopy(of: ws.file, to: url) else { ws.show("Could not save the reduced copy."); return }
            outcome = o
        } catch { NSAlert(error: error).runModal(); return }
        if outcome.after >= outcome.before {
            ws.show("This PDF can't get any smaller.")
        } else {
            ws.show("Reduced from \(Compression.describe(outcome.before)) to \(Compression.describe(outcome.after)).")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
