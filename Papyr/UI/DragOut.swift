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
        if last - first == n.count - 1 { return n.count == 1 ? "\(first)" : "\(first)-\(last)" }
        let list = n.map(String.init).joined(separator: ",")
        return list.count <= 24 ? list : String(list.prefix(24)) + "…"   // keeps the file name far below the 255-byte limit
    }

    /// Safe, readable file name: no path separators, no hidden dot files, bounded length.
    static func fileName(base: String, numbers: [Int]) -> String {
        var b = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while b.hasPrefix(".") { b.removeFirst() }
        if b.isEmpty { b = "Untitled" }
        if b.count > 80 { b = String(b.prefix(80)) }
        return "\(b) – \(numbers.count == 1 ? "page" : "pages") \(pageLabel(numbers)).pdf"
    }

    /// PDF of `pages` (document order) built like Extract: marks burned in, scrubbed, in its own temp folder.
    static func fileForPages(file: PDFFile, pages: [PDFPage], root: URL = DragOut.root) throws -> URL {
        // Pages may have been replaced (background recognition) or removed since the drag began.
        let pages = pages.map(file.current).filter { file.pdf.index(for: $0) != NSNotFound }
        guard !pages.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        let ordered = pages.sorted { file.pdf.index(for: $0) < file.pdf.index(for: $1) }
        let numbers = ordered.map { file.pdf.index(for: $0) + 1 }
        let data = try file.exportData(pages: ordered)
        let base = file.sourceURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        let name = fileName(base: base, numbers: numbers)
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        DispatchQueue.main.asyncAfter(deadline: .now() + maxAge) { try? FileManager.default.removeItem(at: dir) }
        return url
    }

    /// Lazy file provider: nothing is built when the drag starts; the PDF is produced when the receiver asks for it
    /// (on drop), so starting a drag never freezes the window and no second copy is held in memory.
    static func providerForPages(file: PDFFile, pages: [PDFPage]) -> NSItemProvider {
        let provider = NSItemProvider()
        guard !pages.isEmpty else { return provider }
        let numbers = pages.map { file.pdf.index(for: $0) + 1 }.sorted()
        let base = file.sourceURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        provider.suggestedName = String(fileName(base: base, numbers: numbers).dropLast(4))
        nonisolated(unsafe) let pages = pages   // only touched on the main queue below
        provider.registerFileRepresentation(forTypeIdentifier: UTType.pdf.identifier, fileOptions: [], visibility: .all) { done in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    do { done(try fileForPages(file: file, pages: pages), false, nil) } catch { done(nil, false, error) }
                }
            }
            return nil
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
