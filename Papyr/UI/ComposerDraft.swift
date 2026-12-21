import AppKit
import PDFKit

/// Draft of a new document that was never saved: the text as flat RTFD data, placed objects as a PDF of empty pages.
/// Every open new document has its own.
struct ComposerDraft {
    let folder: URL
    var name = "draft"
    var file: URL { folder.appendingPathComponent(name + ".rtf") }
    var objects: URL { folder.appendingPathComponent(name + ".objects.pdf") }

    static var standard: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Papyr")
    }

    private static var taken = Set<URL>()

    /// A draft no open document uses: one left behind if there is any, else a new name.
    static func claim(in folder: URL = standard) -> ComposerDraft {
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.wholeMatch(of: /draft(-\d+)?\.rtf/) != nil }.map { String($0.dropLast(4)) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let fresh = (1...).lazy.map { $0 == 1 ? "draft" : "draft-\($0)" }
        let free = left.first { !taken.contains(ComposerDraft(folder: folder, name: $0).file) }
            ?? fresh.first { !taken.contains(ComposerDraft(folder: folder, name: $0).file) }!
        let draft = ComposerDraft(folder: folder, name: free)
        taken.insert(draft.file)
        return draft
    }

    func release() { Self.taken.remove(file) }

    func save(_ text: NSAttributedString) {
        if let data = text.rtfd(from: NSRange(location: 0, length: text.length), documentAttributes: [:]) { write(data, to: file) }
    }

    func load() -> NSAttributedString? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        for type in [NSAttributedString.DocumentType.rtfd, .rtf] {
            if let s = try? NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil) { return s }
        }
        // Unreadable: keep the file for manual recovery instead of letting the next autosave overwrite it.
        let corrupt = folder.appendingPathComponent(name + ".corrupt.rtf")
        try? FileManager.default.removeItem(at: corrupt)
        try? FileManager.default.moveItem(at: file, to: corrupt)
        return nil
    }

    func saveObjects(_ pages: [PDFPage], size: CGSize) {
        guard !pages.isEmpty else { try? FileManager.default.removeItem(at: objects); return }
        let doc = PDFDocument()
        for p in pages {
            let blank = Importer.blankPage(size: size)
            p.annotations.compactMap(Annotate.clone).forEach(blank.addAnnotation)
            doc.insert(blank, at: doc.pageCount)
        }
        if let data = doc.dataRepresentation() { write(data, to: objects) }
    }

    func loadObjects() -> PDFDocument? { PDFDocument(url: objects) }

    func clear() { [file, objects].forEach { try? FileManager.default.removeItem(at: $0) } }

    /// Readable by the owner only, never half written.
    private func write(_ data: Data, to url: URL) {
        let fm = FileManager.default, tmp = url.appendingPathExtension("tmp")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.removeItem(at: tmp)
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        rename(tmp.path, url.path)
    }
}
