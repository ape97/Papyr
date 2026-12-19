import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// Drag out: selected pages as a fresh PDF file, library files as the untouched original.
@MainActor
enum DragOut {
    nonisolated static let root = FileManager.default.temporaryDirectory.appendingPathComponent("PapyrDragOut", isDirectory: true)
    nonisolated static let maxAge: TimeInterval = 600

    /// "3-5" for a run, "1,3,7" otherwise (1-based, document order).
    static func pageLabel(_ numbers: [Int]) -> String {
        let n = numbers.sorted()
        guard let first = n.first, let last = n.last else { return "" }
        return last - first == n.count - 1 ? (n.count == 1 ? "\(first)" : "\(first)-\(last)") : n.map(String.init).joined(separator: ",")
    }

    /// PDF of `pages` (document order) built like Extract: marks burned in, scrubbed, in its own temp folder.
    static func fileForPages(file: PDFFile, pages: [PDFPage], root: URL = DragOut.root) throws -> URL {
        let ordered = pages.sorted { file.pdf.index(for: $0) < file.pdf.index(for: $1) }
        let numbers = ordered.map { file.pdf.index(for: $0) + 1 }
        let data = try file.exportData(pages: ordered)
        let base = file.sourceURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        let word = numbers.count == 1 ? "page" : "pages"
        let name = "\(base) – \(word) \(pageLabel(numbers)).pdf".replacingOccurrences(of: "/", with: "-")
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        DispatchQueue.main.asyncAfter(deadline: .now() + maxAge) { try? FileManager.default.removeItem(at: dir) }
        return url
    }

    /// File plus PDF data representation, so Finder, Mail and Preview all accept it. Empty provider on failure.
    static func providerForPages(file: PDFFile, pages: [PDFPage]) -> NSItemProvider {
        guard !pages.isEmpty, let url = try? fileForPages(file: file, pages: pages),
              let provider = NSItemProvider(contentsOf: url) else { return NSItemProvider() }
        provider.suggestedName = url.deletingPathExtension().lastPathComponent
        if let data = try? Data(contentsOf: url) {
            provider.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { done in
                done(data, nil)
                return nil
            }
        }
        return provider
    }

    /// The original file, read only; the receiver copies it.
    static func providerForFile(_ url: URL) -> NSItemProvider {
        NSItemProvider(contentsOf: url) ?? NSItemProvider()
    }

    /// Removes drag folders older than `age` seconds (all with 0).
    static func cleanup(root: URL = DragOut.root, olderThan age: TimeInterval = maxAge) {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for d in dirs {
            let date = (try? d.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(date) >= age { try? fm.removeItem(at: d) }
        }
    }
}

/// Small grip under the page list: drag it to hand the selected pages to Finder, Mail or any app.
struct PageDragPill: View {
    let ws: Workspace

    var body: some View {
        let pages = ws.pages.filter { ws.selectedPages.contains(ObjectIdentifier($0)) }
        if !pages.isEmpty {
            Label("Drag \(pages.count == 1 ? "1 page" : "\(pages.count) pages") out", systemImage: "doc.on.doc")
                .font(.caption)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.quaternary, in: Capsule())
                .padding(6)
                .onDrag { DragOut.providerForPages(file: ws.file, pages: pages) }
                .help("Drag the selected pages into Finder, Mail or another app as a PDF")
        }
    }
}
