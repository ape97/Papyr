import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// Drops from Finder and from other apps: files, PDF data and pictures.
@MainActor
enum DropHandler {
    static let types: [UTType] = [.fileURL, .pdf, .image]

    /// `point` is in the top-left space of the canvas overlay (nil for the sidebar).
    /// Pictures become stamps at the drop point on the canvas, or new pages when `imagesAsPages` is set.
    static func handle(_ ws: Workspace, providers: [NSItemProvider], at point: CGPoint?, imagesAsPages: Bool) -> Bool {
        var accepted = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { dropFile(ws, url: url, at: point, imagesAsPages: imagesAsPages) }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                accepted = true
                p.loadDataRepresentation(forTypeIdentifier: UTType.pdf.identifier) { data, _ in
                    DispatchQueue.main.async {
                        if let data, let doc = try? Importer.document(from: data, type: .pdf) { ws.file.insertPages(of: doc, after: ws.currentPage) }
                    }
                }
            } else if p.canLoadObject(ofClass: NSImage.self) {
                accepted = true
                _ = p.loadObject(ofClass: NSImage.self) { object, _ in
                    guard let image = object as? NSImage else { return }
                    DispatchQueue.main.async { dropImage(ws, image: image, at: point, asPage: imagesAsPages) }
                }
            }
        }
        return accepted
    }

    /// The same from a pasteboard: what lands on the text being written.
    static func handle(_ ws: Workspace, pasteboard pb: NSPasteboard, at point: CGPoint) -> Bool {
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        for url in urls { dropFile(ws, url: url, at: point, imagesAsPages: false) }
        if !urls.isEmpty { return true }
        guard let image = (pb.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first else { return false }
        dropImage(ws, image: image, at: point, asPage: false)
        return true
    }

    private static func dropFile(_ ws: Workspace, url: URL, at point: CGPoint?, imagesAsPages: Bool) {
        Task { @MainActor in
            guard let url = await Actions.downloaded(ws, url) else { return }
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            if !imagesAsPages, let type, type.conforms(to: .image), let img = NSImage(contentsOf: url) {
                dropImage(ws, image: img, at: point, asPage: false)
            } else {
                Actions.insert(ws, urls: [url], after: ws.currentPage)
            }
        }
    }

    private static func dropImage(_ ws: Workspace, image: NSImage, at point: CGPoint?, asPage: Bool) {
        if asPage {
            if let tiff = image.tiffRepresentation, let doc = try? Importer.imageDocument(tiff) { ws.file.insertPages(of: doc, after: ws.currentPage) }
        } else if let point, let hit = ws.canvas?.pagePoint(fromTopLeft: point) {
            ws.canvas?.placeImage(image, at: hit.point, on: hit.page)
        } else {
            ws.canvas?.placeImage(image)
        }
    }
}

extension PDFFile {
    /// Copies every page of `doc` in after page `index` (one undo step).
    func insertPages(of doc: PDFDocument, after index: Int) {
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0).flatMap(CheckboxRepair.copy) }
        guard !pages.isEmpty else { return }
        insert(pages, at: index + 1, name: "Insert Pages")
    }
}
