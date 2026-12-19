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
        var at = index
        for url in panel.urls {
            let before = ws.file.pdf.pageCount
            do { try ws.file.insertFile(url, after: at) } catch { ws.show(String(localized: "Could not read \(url.lastPathComponent).")) }
            at += ws.file.pdf.pageCount - before
        }
    }

    static func insert(_ ws: Workspace, urls: [URL], after index: Int) {
        var at = index
        for url in urls {
            let before = ws.file.pdf.pageCount
            try? ws.file.insertFile(url, after: at)
            at += ws.file.pdf.pageCount - before
        }
    }

    static func extract(_ ws: Workspace, pages: [PDFPage]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Extract.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ws.file.extract(pages).write(to: url)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Plain copy; pending redactions are burned in first and a protected source stays protected.
    static func saveCopy(_ ws: Workspace) {
        guard let url = askPDFName("Copy.pdf") else { return }
        do {
            try ws.file.applyRedactionsNow()
            try SaveService.write(ws.file.saveData(), to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// AES-256 protected copy. Returns the written file, or nil if the panel was cancelled.
    @discardableResult
    static func saveProtectedCopy(_ ws: Workspace, password: String, permissions: PDFEncryptor.Permissions) throws -> URL? {
        let base = ws.file.sourceURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        guard let url = askPDFName("\(base) (Protected).pdf") else { return nil }
        try ws.file.applyRedactionsNow()
        let data = try PDFEncryptor.encrypt(ws.file.pdf, userPassword: password, ownerPassword: nil, permissions: permissions)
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

    static func exportImages(_ ws: Workspace, pages: [PDFPage]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export Here")
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        for page in pages {
            let n = ws.file.pdf.index(for: page) + 1
            let size = PageGeometry.displaySize(page)
            let img = page.thumbnail(of: CGSize(width: size.width * 3, height: size.height * 3), for: .cropBox)
            if let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent(String(format: "Page %03d.png", n)))
            }
        }
        NSWorkspace.shared.open(dir)
    }

    static func makeDefaultPDFApp(_ ws: Workspace? = nil) {
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: .pdf) { error in
            DispatchQueue.main.async {
                if let error { ws?.show(error.localizedDescription) }
                else { ws?.show(String(localized: "Papyr now opens your PDFs.")) }
            }
        }
    }

    static func print(_ ws: Workspace) {
        ws.canvas?.print(with: NSPrintInfo.shared, autoRotate: true)
    }
}
