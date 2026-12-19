import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Panels and file actions that need AppKit.
@MainActor
enum Actions {
    static func insertFile(_ ws: Workspace, after index: Int) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = PDFFile.readableContentTypes
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        insert(ws, urls: panel.urls, after: index)
    }

    static func insert(_ ws: Workspace, urls: [URL], after index: Int) {
        Task { @MainActor in
            var at = index
            for url in urls {
                guard let local = await downloaded(ws, url) else { continue }
                let before = ws.file.pdf.pageCount
                insertOne(ws, local, after: at)
                at += ws.file.pdf.pageCount - before
            }
        }
    }

    /// The file itself once it is readable; an iCloud placeholder is downloaded first (chip, bounded wait).
    static func downloaded(_ ws: Workspace, _ url: URL) async -> URL? {
        guard CloudFile.needsDownload(url) else { return url }
        let own = ws.busy == nil
        if own { ws.busy = "Downloading from iCloud…"; ws.progress = nil }
        defer { if own { ws.busy = nil } }
        do { return try await CloudFile.materialize(url) } catch { ws.show(error.localizedDescription); return nil }
    }

    /// A protected PDF asks for its password (three tries) instead of arriving as blank pages.
    private static func insertOne(_ ws: Workspace, _ url: URL, after index: Int) {
        var password: String?
        for attempt in 0...3 {
            do {
                try ws.file.insertFile(url, after: index, password: password)
                return
            } catch let locked as LockedFile {
                guard attempt < 3 else { ws.show(String(localized: "Not inserted: \(locked.localizedDescription)")); return }
                guard let pw = askPassword(for: url.lastPathComponent, wrong: locked.triedPassword) else { return }
                password = pw
            } catch {
                ws.show(String(localized: "Could not read \(url.lastPathComponent)."))
                return
            }
        }
    }

    private static func askPassword(for name: String, wrong: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = String(localized: "“\(name)” is password protected")
        alert.informativeText = wrong ? String(localized: "Wrong password. Try again.") : String(localized: "Enter its password to insert the pages.")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Insert"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    /// Selected pages as a new PDF: pending redactions burned in, scrubbed and protected like a save.
    static func extract(_ ws: Workspace, pages: [PDFPage]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Extract.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SaveService.write(ws.file.exportData(pages: pages), to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            if let note = ShareActions.liftedNotice(ws.file) { ws.show(note) }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Plain copy; pending redactions are burned in on a copy and a protected source stays protected.
    static func saveCopy(_ ws: Workspace) {
        guard let url = askPDFName("Copy.pdf") else { return }
        do {
            try SaveService.write(ws.file.exportData(), to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            if let note = ShareActions.liftedNotice(ws.file) { ws.show(note) }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// AES-256 protected copy, scrubbed like a save. Returns the written file, or nil if the panel was cancelled.
    @discardableResult
    static func saveProtectedCopy(_ ws: Workspace, password: String, permissions: PDFEncryptor.Permissions) throws -> URL? {
        let base = ws.file.sourceURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        guard let url = askPDFName("\(base) (Protected).pdf") else { return nil }
        let data = try ws.file.exportData(protect: .init(password: password, permissions: permissions))
        try SaveService.write(data, to: url)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return url
    }

    private static func askPDFName(_ name: String) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// PNGs rendered from a redacted copy: pending marks show as burned-in black boxes.
    static func exportImages(_ ws: Workspace, pages: [PDFPage]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export Here")
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        do {
            for (n, png) in try ws.file.exportImages(pages) {
                try png.write(to: dir.appendingPathComponent(String(format: "Page %03d.png", n)))
            }
            NSWorkspace.shared.open(dir)
            if let note = ShareActions.liftedNotice(ws.file) { ws.show(note) }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    static func makeDefaultPDFApp(_ ws: Workspace? = nil) {
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: .pdf) { error in
            DispatchQueue.main.async {
                if let error { ws?.show(error.localizedDescription) }
                else { ws?.show(String(localized: "Papyr now opens your PDFs.")) }
            }
        }
    }

    /// Prints the burned-in copy (pending marks black, text beneath gone), never the open document; "Save as PDF" in
    /// the print panel would otherwise write the covered text. The copy is released when the operation ends.
    static func print(_ ws: Workspace) {
        do {
            let copy = try ws.file.detachedCopy().pdf
            let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo.shared
            guard let op = copy.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
                ws.show(String(localized: "Could not prepare printing."))
                return
            }
            op.run()
        } catch { NSAlert(error: error).runModal() }
    }

    /// Private offscreen view of `detachedCopy()` with the canvas's layout; throws when a mark cannot be burned in.
    static func printView(_ file: PDFFile, like canvas: PDFView?) throws -> PDFView {
        let copy = try file.detachedCopy()
        let view = PDFView(frame: canvas?.bounds ?? NSRect(x: 0, y: 0, width: 600, height: 800))
        view.document = copy.pdf
        if let canvas {
            view.displayMode = canvas.displayMode
            view.displayBox = canvas.displayBox
            view.displaysAsBook = canvas.displaysAsBook
            view.autoScales = canvas.autoScales
            if !canvas.autoScales { view.scaleFactor = canvas.scaleFactor }
            if let p = canvas.currentPage, let i = canvas.document?.index(for: p), i != NSNotFound, let q = copy.pdf.page(at: i) { view.go(to: q) }
        }
        return view
    }
}
