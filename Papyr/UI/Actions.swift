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

    static func saveCopy(_ ws: Workspace, password: String? = nil) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Copy.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var options: [PDFDocumentWriteOption: Any] = [:]
        if let password, !password.isEmpty {
            options[.userPasswordOption] = password
            options[.ownerPasswordOption] = password
        }
        if ws.file.pdf.write(to: url, withOptions: options) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        else { ws.show(String(localized: "Could not save the copy.")) }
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
