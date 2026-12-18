import SwiftUI
import PDFKit
import UniformTypeIdentifiers

extension Notification.Name {
    static let papyrPagesChanged = Notification.Name("papyr.pagesChanged")
    static let papyrContentChanged = Notification.Name("papyr.contentChanged")
}

/// One open document: the PDF, its undo history and every edit operation.
final class PDFFile: ReferenceFileDocument {
    static var readableContentTypes: [UTType] {
        var t: [UTType] = [.pdf, .image, .rtf, .plainText, .html]
        t += ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc"].compactMap { UTType($0) }
        return t
    }
    static var writableContentTypes: [UTType] { [.pdf] }

    let pdf: PDFDocument
    /// Set by the view; edits register here so the window shows the document as edited and Undo/Redo work.
    weak var undoManager: UndoManager?
    /// Set when the file was converted from another format (a Save then asks for a PDF name).
    private(set) var convertedFrom: UTType?

    init() { pdf = Importer.blankDocument() }

    required init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        pdf = try Importer.document(from: data, type: configuration.contentType)
        if !configuration.contentType.conforms(to: .pdf) { convertedFrom = configuration.contentType }
    }

    init(document: PDFDocument) { pdf = document }

    func snapshot(contentType: UTType) throws -> Data {
        guard let data = pdf.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    func fileWrapper(snapshot: Data, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: snapshot)
    }

    // MARK: Undo plumbing

    /// Runs `redo` now and records `undo` as its inverse.
    func perform(_ name: String, redo: @escaping () -> Void, undo: @escaping () -> Void, pages: Bool = false) {
        redo()
        record(name, redo: redo, undo: undo, pages: pages)
        notify(pages: pages)
    }

    private func record(_ name: String, redo: @escaping () -> Void, undo: @escaping () -> Void, pages: Bool) {
        undoManager?.registerUndo(withTarget: self) { me in
            undo()
            me.record(name, redo: undo, undo: redo, pages: pages)
            me.notify(pages: pages)
        }
        undoManager?.setActionName(name)
    }

    func notify(pages: Bool) {
        NotificationCenter.default.post(name: pages ? .papyrPagesChanged : .papyrContentChanged, object: self)
    }

    // MARK: Annotations

    func add(_ annotation: PDFAnnotation, to page: PDFPage, name: String = "Add") {
        perform(name, redo: { page.addAnnotation(annotation) }, undo: { page.removeAnnotation(annotation) })
    }

    func add(_ items: [(PDFPage, PDFAnnotation)], name: String) {
        guard !items.isEmpty else { return }
        perform(name, redo: { items.forEach { $0.0.addAnnotation($0.1) } },
                undo: { items.forEach { $0.0.removeAnnotation($0.1) } })
    }

    func remove(_ annotation: PDFAnnotation, from page: PDFPage) {
        perform("Delete", redo: { page.removeAnnotation(annotation) }, undo: { page.addAnnotation(annotation) })
    }

    func move(_ annotation: PDFAnnotation, from old: CGRect, to new: CGRect, name: String = "Move") {
        guard old != new else { return }
        perform(name, redo: { annotation.bounds = new }, undo: { annotation.bounds = old })
    }

    // MARK: Pages

    func index(of page: PDFPage) -> Int { pdf.index(for: page) }

    func rotate(_ pages: [PDFPage], by degrees: Int) {
        perform("Rotate", redo: { pages.forEach { $0.rotation = (($0.rotation + degrees) % 360 + 360) % 360 } },
                undo: { pages.forEach { $0.rotation = (($0.rotation - degrees) % 360 + 360) % 360 } }, pages: true)
    }

    func delete(_ pages: [PDFPage]) {
        guard !pages.isEmpty, pages.count < pdf.pageCount else { return }
        let doc = pdf
        let positions = pages.map { (doc.index(for: $0), $0) }.sorted { $0.0 < $1.0 }
        perform("Delete Pages", redo: { positions.reversed().forEach { doc.removePage(at: doc.index(for: $0.1)) } },
                undo: { positions.forEach { doc.insert($0.1, at: $0.0) } }, pages: true)
    }

    /// Moves `pages` so the first one lands at `destination` (index in the document before the move).
    func move(_ pages: [PDFPage], to destination: Int) {
        let doc = pdf
        let before = (0..<doc.pageCount).compactMap { doc.page(at: $0) }
        let moving = Set(pages.map { ObjectIdentifier($0) })
        let ordered = before.filter { moving.contains(ObjectIdentifier($0)) }
        var rest = before.filter { !moving.contains(ObjectIdentifier($0)) }
        let shift = before.prefix(destination).filter { moving.contains(ObjectIdentifier($0)) }.count
        rest.insert(contentsOf: ordered, at: min(max(destination - shift, 0), rest.count))
        reorder(to: rest, from: before, name: "Move Pages")
    }

    private func reorder(to new: [PDFPage], from old: [PDFPage], name: String) {
        let doc = pdf
        func apply(_ order: [PDFPage]) {
            for i in (0..<doc.pageCount).reversed() { doc.removePage(at: i) }
            order.enumerated().forEach { doc.insert($1, at: $0) }
        }
        perform(name, redo: { apply(new) }, undo: { apply(old) }, pages: true)
    }

    func insert(_ pages: [PDFPage], at index: Int, name: String = "Insert Pages") {
        let doc = pdf
        let i = min(max(index, 0), doc.pageCount)
        perform(name, redo: { pages.enumerated().forEach { doc.insert($1, at: i + $0) } },
                undo: { pages.forEach { doc.removePage(at: doc.index(for: $0)) } }, pages: true)
    }

    func insertBlank(after index: Int) {
        let size = pdf.page(at: min(max(index, 0), pdf.pageCount - 1)).map { PageGeometry.displaySize($0) } ?? Importer.a4.size
        insert([Importer.blankPage(size: size)], at: index + 1, name: "Insert Blank Page")
    }

    func duplicate(_ pages: [PDFPage]) {
        let copies = pages.compactMap { $0.copy() as? PDFPage }
        guard let last = pages.map({ pdf.index(for: $0) }).max() else { return }
        insert(copies, at: last + 1, name: "Duplicate Pages")
    }

    /// Pages of another file (PDF, image, text...) after `index`.
    func insertFile(_ url: URL, after index: Int) throws {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? .pdf
        let data = try Data(contentsOf: url)
        let other = try Importer.document(from: data, type: type)
        let pages = (0..<other.pageCount).compactMap { other.page(at: $0)?.copy() as? PDFPage }
        insert(pages, at: index + 1, name: "Insert Pages")
    }

    func extract(_ pages: [PDFPage]) -> PDFDocument {
        let out = PDFDocument()
        for p in pages.sorted(by: { pdf.index(for: $0) < pdf.index(for: $1) }) {
            if let c = p.copy() as? PDFPage { out.insert(c, at: out.pageCount) }
        }
        return out
    }

    /// Crops every page to `rect` (clamped to each page's own box) as one undo step.
    func crop(_ pages: [PDFPage], to rect: CGRect) {
        let changes = pages.compactMap { p -> (PDFPage, CGRect, CGRect)? in
            let old = p.bounds(for: .cropBox), new = rect.intersection(old)
            return new.width > 10 && new.height > 10 ? (p, old, new) : nil
        }
        guard !changes.isEmpty else { return }
        perform("Crop", redo: { changes.forEach { $0.0.setBounds($0.2, for: .cropBox) } },
                undo: { changes.forEach { $0.0.setBounds($0.1, for: .cropBox) } }, pages: true)
    }

    // MARK: Redaction and OCR (page replacement)

    /// Swaps pages for rebuilt ones; undo swaps them back.
    @discardableResult
    func replace(_ all: [(old: PDFPage, new: PDFPage)], name: String) -> Int {
        let doc = pdf
        // Pages deleted while the (slow) rebuild ran are skipped.
        let pairs = all.filter { doc.index(for: $0.old) != NSNotFound }
        guard !pairs.isEmpty else { return 0 }
        func swap(_ items: [(from: PDFPage, to: PDFPage)]) {
            for item in items {
                let i = doc.index(for: item.from)
                guard i != NSNotFound, i >= 0, i < doc.pageCount else { continue }
                doc.removePage(at: i)
                doc.insert(item.to, at: i)
            }
        }
        perform(name, redo: { swap(pairs.map { ($0.old, $0.new) }) }, undo: { swap(pairs.map { ($0.new, $0.old) }) }, pages: true)
        return pairs.count
    }

    /// Burns all pending redaction marks in. Returns the number of pages rebuilt.
    @MainActor
    func applyRedactions(dpi: CGFloat = 300, recognize: Bool = true, progress: ((Double) -> Void)? = nil) async -> Int {
        let work = Redactor.pending(in: pdf)
        var pairs: [(old: PDFPage, new: PDFPage)] = []
        for (n, item) in work.enumerated() {
            let rects = item.marks.map(\.bounds)
            guard let (image, size) = Redactor.render(item.page, rects: rects, hiding: item.marks, dpi: dpi) else { continue }
            var lines: [OCRLine] = []
            if recognize {
                lines = await Task.detached(priority: .userInitiated) { OCR.recognize(image, pageSize: size) }.value
                let boxes = rects.map { PageGeometry.toDisplay($0, on: item.page) }
                lines.removeAll { l in boxes.contains { $0.intersects(l.rect) } }
            }
            if let page = OCR.rasterPage(image: image, size: size, lines: lines) { pairs.append((item.page, page)) }
            progress?(Double(n + 1) / Double(work.count))
        }
        let done = replace(pairs, name: "Apply Redactions")
        if done > 0 { pdf.documentAttributes = [:] }   // title/author/keywords may leak what was redacted
        return done
    }

    /// Adds a searchable text layer to the given pages.
    @MainActor
    func recognizeText(in pages: [PDFPage], force: Bool = false, progress: ((Double) -> Void)? = nil) async -> Int {
        var pairs: [(old: PDFPage, new: PDFPage)] = []
        let todo = pages.filter { force || !OCR.hasText($0) }
        for (n, page) in todo.enumerated() {
            if let image = OCR.render(page, dpi: 250) {
                let size = PageGeometry.displaySize(page)
                let lines = await Task.detached(priority: .userInitiated) { OCR.recognize(image, pageSize: size) }.value
                if !lines.isEmpty, let new = OCR.searchablePage(from: page, lines: lines) { pairs.append((page, new)) }
            }
            progress?(Double(n + 1) / Double(todo.count))
        }
        return replace(pairs, name: "Recognize Text")
    }
}
