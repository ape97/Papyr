import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers

extension Notification.Name {
    static let papyrPagesChanged = Notification.Name("papyr.pagesChanged")
    static let papyrContentChanged = Notification.Name("papyr.contentChanged")
    /// Pages from another file or a drop were inserted (userInfo "pages"); the window may offer to match their size.
    static let papyrPagesInserted = Notification.Name("papyr.pagesInserted")
}

/// One open document: the PDF, its undo history and every edit operation.
final class PDFFile: ReferenceFileDocument {
    static var readableContentTypes: [UTType] { Formats.readable }
    static var writableContentTypes: [UTType] { [.pdf] }

    var pdf: PDFDocument
    /// Papyr keeps its own history and its own "unsaved" state: the system document stays clean, so macOS never
    /// autosaves over the original. Saving always goes through the Save sheet (overwrite / copy).
    let history = UndoManager()
    var undoManager: UndoManager?
    private(set) var changeCount = 0
    private var savedCount = 0
    var isDirty: Bool {
        guard changeCount != savedCount else { return false }
        var blank = false
        onBody { blank = $0.isBlank }
        return !blank || savedCount != 0
    }
    func markSaved() { savedCount = changeCount; onSaved?() }
    func bumpChange() { changeCount += 1 }
    /// Saved, or closed without saving: the draft of a new document is no longer needed.
    var onSaved: (() -> Void)?
    /// Flowing text of a new document (Write tool); nil once it became plain page content.
    var body: PageBody? {
        didSet {
            guard let oldValue, oldValue !== body else { return }
            MainActor.assumeIsolated { fixedName = oldValue.name; oldValue.detached() }
        }
    }
    private var fixedName: String?
    /// Document of a restored draft: its annotations draw from it.
    var draftObjects: PDFDocument?
    /// Redactions were burned in: the text as it was written must not come out any other way (file name, draft).
    private(set) var isRedacted = false
    /// File name to offer for a new document: its first words, unless something in it is to stay unread.
    var suggestedName: String? {
        guard !isRedacted, Redactor.pending(in: pdf).isEmpty else { return nil }
        var n = fixedName; onBody { n = $0.name }; return n
    }
    let spots = NSMapTable<PDFPage, PageSpot>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    /// Where the file came from (nil for a new, unsaved document).
    var sourceURL: URL?
    /// Set when the file was converted from another format (a Save then asks for a PDF name).
    private(set) var convertedFrom: UTType?
    /// The source was encrypted: saving re-encrypts it (AES-256) instead of writing it in the clear.
    private(set) var wasEncrypted = false
    /// Password the protected source was unlocked with. Memory only – never logged or persisted.
    var unlockPassword: String?
    /// Metadata state (see Metadata.swift): leftovers (XMP...) are blanked on save after "Remove All Metadata"; the producer default is skipped.
    var metaStripped = false
    var metaKeepProducer = false
    /// Owner restrictions of a source that opened without a password were dropped for editing; a save writes the file
    /// without them (the Save sheet says so).
    private(set) var restrictionsLifted = false
    /// Permissions of the protected source as it was unlocked, before lifting; re-used when re-encrypting.
    private(set) var originalPermissions: PDFEncryptor.Permissions?

    /// A new document whose window is yet to give it a text body. SwiftUI also makes one, off the main thread, before
    /// it reads a file, so nothing else may happen here.
    var isNew = false

    init() { pdf = Importer.blankDocument(); undoManager = history; isNew = true }

    required init(configuration: ReadConfiguration) throws {
        pdf = try Importer.document(from: configuration.file, type: configuration.contentType)
        if !configuration.contentType.conforms(to: .pdf) { convertedFrom = configuration.contentType }
        CheckboxRepair.prepare(pdf)
        wasEncrypted = pdf.isEncrypted
        if wasEncrypted, let open = Importer.unrestricted(pdf) { pdf = open; wasEncrypted = false; restrictionsLifted = true }
        undoManager = history
    }

    /// After a password unlock: owner restrictions (no commenting/changes) would silently block every edit, so work on
    /// an unrestricted copy of the pages. The user password and the permissions are kept for re-encrypting on save.
    func liftRestrictionsAfterUnlock() {
        originalPermissions = Self.permissions(of: pdf)
        CheckboxRepair.prepare(pdf)
        if let open = Importer.unrestricted(pdf) { pdf = open }
    }

    init(document: PDFDocument) {
        CheckboxRepair.prepare(document)
        pdf = document; wasEncrypted = document.isEncrypted
        if wasEncrypted, let open = Importer.unrestricted(document) { pdf = open; wasEncrypted = false; restrictionsLifted = true }
        undoManager = history
    }

    /// For `copied()`: the boxes of copied pages bring what was loaded for them; `prepare` would take the values of the
    /// loaded file for theirs and undo changes.
    private init(copy: PDFDocument) {
        CheckboxRepair.remember(copy)
        pdf = copy; wasEncrypted = false
        undoManager = history
    }

    /// System path (Duplicate, Rename...): same bytes as an export, pending redactions burned in on a copy.
    func snapshot(contentType: UTType) throws -> Data {
        if pdf.isLocked, let url = sourceURL { return try Data(contentsOf: url) }   // nothing readable to rewrite
        return try exportData()
    }

    /// PDFKit folds form filling into "document changes", so modify rights are never carried over (no escalation).
    static func permissions(of doc: PDFDocument) -> PDFEncryptor.Permissions {
        doc.permissionsStatus == .owner ? .all
            : .init(printing: doc.allowsPrinting, copying: doc.allowsCopying, modifying: false, annotating: doc.allowsCommenting)
    }

    struct Protection { var password: String; var permissions: PDFEncryptor.Permissions }

    /// Bytes to write. A protected source keeps its password (and the permissions it was opened with) but is
    /// upgraded to AES-256; PDFKit alone would write RC4-128. `protect` encrypts with a new password instead;
    /// `clear` skips encryption (only for in-memory steps that encrypt afterwards).
    func saveData(protect: Protection? = nil, clear: Bool = false) throws -> Data {
        try withFinishedPages { try writtenData(protect: protect, clear: clear) }
    }

    private func writtenData(protect: Protection?, clear: Bool) throws -> Data {
        scrubAuthor()
        applyDefaultProducer()
        if !clear, let password = protect?.password ?? (wasEncrypted ? unlockPassword ?? "" : nil) {
            // Re-read a scrubbed copy (XMP, leftovers) when it is readable; a still-locked copy cannot be.
            var source = pdf
            if metaStripped,
               let raw = OutlineWriter.data(pdf, options: pdf.isEncrypted ? [PDFDocumentWriteOption.userPasswordOption: ""] : [:]),
               let clean = PDFDocument(data: scrubbed(raw)), !clean.isLocked, !clean.isEncrypted { source = clean }
            let p = protect?.permissions ?? originalPermissions ?? Self.permissions(of: pdf)
            return try PDFEncryptor.encrypt(source, userPassword: password, ownerPassword: nil, permissions: p)
        }
        guard let data = OutlineWriter.data(pdf) else { throw CocoaError(.fileWriteUnknown) }
        return scrubbed(data)
    }

    // MARK: Exports (copies, extracts, shares, images)

    /// Detached copy for everything that leaves the app outside a real save: pending redactions are burned in on the
    /// copy (the open document stays as it is), metadata and protection state carry over. Throws when the document is
    /// still locked or a mark cannot be burned in.
    func detachedCopy(pages: [PDFPage]? = nil) throws -> PDFFile {
        try withFinishedPages { try copied(pages: pages?.map(current)) }
    }

    private func copied(pages: [PDFPage]?) throws -> PDFFile {
        guard !pdf.isLocked else { throw ExportError.locked }
        let doc: PDFDocument
        if let pages {
            doc = PDFDocument()
            var map = [ObjectIdentifier: PDFPage]()
            for p in pages.sorted(by: { pdf.index(for: $0) < pdf.index(for: $1) }) {
                guard let c = CheckboxRepair.copy(p) else { throw ExportError.unreadable }
                map[ObjectIdentifier(p)] = c
                doc.insert(c, at: doc.pageCount)
            }
            doc.documentAttributes = pdf.documentAttributes
            for c in map.values { PageLinks.retarget(links: PageLinks.links(on: c)) { map[ObjectIdentifier($0)] } }
        } else if pdf.isEncrypted {
            guard let d = Importer.pageCopy(pdf) else { throw ExportError.unreadable }
            doc = d
        } else {
            guard let data = OutlineWriter.data(pdf), let d = PDFDocument(data: data) else { throw ExportError.unreadable }
            doc = d
        }
        let f = PDFFile(copy: doc)
        f.sourceURL = sourceURL
        f.wasEncrypted = wasEncrypted
        f.unlockPassword = unlockPassword
        f.originalPermissions = wasEncrypted ? originalPermissions ?? Self.permissions(of: pdf) : nil
        f.metaStripped = metaStripped
        f.metaKeepProducer = metaKeepProducer
        f.redactionRender = redactionRender
        try f.applyRedactionsNow()
        return f
    }

    /// File bytes of `detachedCopy`, scrubbed and protected like a save (`protect`: a new password instead).
    func exportData(pages: [PDFPage]? = nil, protect: Protection? = nil) throws -> Data {
        try detachedCopy(pages: pages).saveData(protect: protect)
    }

    /// PNGs (page number, bytes) rendered from the redacted copy at `scale` × the page size.
    func exportImages(_ pages: [PDFPage], scale: CGFloat = 3) throws -> [(number: Int, png: Data)] {
        let pages = finished(pages)
        let numbers = pages.map { pdf.index(for: $0) + 1 }.sorted()
        let copy = try detachedCopy(pages: pages)
        return try numbers.enumerated().map { i, n in
            guard let page = copy.pdf.page(at: i) else { throw ExportError.unreadable }
            let size = PageGeometry.displaySize(page)
            let img = page.thumbnail(of: CGSize(width: size.width * scale, height: size.height * scale), for: .cropBox)
            guard let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw ExportError.unreadable
            }
            return (n, png)
        }
    }

    /// PDFKit stamps new annotations with the macOS account's full name; never write that into the file.
    private func scrubAuthor() {
        let me = NSFullUserName()
        guard !me.isEmpty else { return }
        for i in 0..<pdf.pageCount {
            for a in pdf.page(at: i)?.annotations ?? [] where a.userName == me { a.userName = nil }
        }
    }

    func fileWrapper(snapshot: Data, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: snapshot)
    }

    // MARK: Undo plumbing

    /// Runs `redo` now and records `undo` as its inverse. `fixing`: pages the edit rebuilds, turns or drops; written
    /// text on them becomes plain page content in the same step.
    func perform(_ name: String, redo: @escaping () -> Void, undo: @escaping () -> Void, pages: Bool = false, fixing: [PDFPage] = []) {
        onBody { $0.willEdit() }
        var redo = redo, undo = undo, pages = pages
        if let text = body, holdsBody(fixing) {
            let make = redo, back = undo
            redo = { [unowned self] in onBody { $0.finish() }; make(); body = nil }
            undo = { [unowned self] in back(); body = text }
            pages = true
        }
        redo()
        changeCount += 1
        record(name, redo: redo, undo: undo, pages: pages)
        notify(pages: pages)
    }

    private func record(_ name: String, redo: @escaping () -> Void, undo: @escaping () -> Void, pages: Bool) {
        undoManager?.registerUndo(withTarget: self) { me in
            me.onBody { $0.willEdit() }
            undo()
            me.changeCount += 1
            me.record(name, redo: undo, undo: redo, pages: pages)
            me.notify(pages: pages)
        }
        undoManager?.setActionName(name)
    }

    /// Pages background recognition leaves alone: rebuilt ones (a redacted page keeps the text it was given, nothing
    /// is read into it again) and those of the text being written.
    private var settled = Set<ObjectIdentifier>()
    func settle(_ pages: [PDFPage]) { pages.forEach { settled.insert(ObjectIdentifier($0)) } }
    func isSettled(_ page: PDFPage) -> Bool { settled.contains(ObjectIdentifier(page)) }

    /// Swaps in a rebuilt page without undo step, change count or dirty state (automatic OCR). The text layer reaches
    /// the file with the next real save. Undo steps find the new page by `current`. Returns false when the page is gone,
    /// settled, or the document is locked.
    @discardableResult
    func replaceSilently(_ old: PDFPage, with new: PDFPage) -> Bool {
        let i = pdf.index(for: old)
        guard i != NSNotFound, !isSettled(old), !pdf.isLocked else { return false }
        // Outline entries and links still name the old page object; move them to the new one. Indexed before the
        // swap (PDFKit resolves targets lazily and loses them once the page is gone).
        let index: PageLinks.Index
        if let c = linkIndex, c.change == changeCount, c.doc === pdf { index = c.index } else { index = PageLinks.Index(pdf) }
        pdf.removePage(at: i)
        pdf.insert(new, at: i)
        takeOver(old, new)
        index.add(linksOn: new)
        index.retarget([(old, new)])
        linkIndex = (changeCount, pdf, index)
        return true
    }

    /// Link index kept for one edit state (auto-OCR swaps many pages in a row without changing it).
    private var linkIndex: (change: Int, doc: PDFDocument, index: PageLinks.Index)?

    func notify(pages: Bool) {
        onBody { $0.edited() }
        post(pages: pages)
    }

    func post(pages: Bool) {
        NotificationCenter.default.post(name: pages ? .papyrPagesChanged : .papyrContentChanged, object: self)
    }

    // MARK: Annotations

    func add(_ annotation: PDFAnnotation, to page: PDFPage, name: String = "Add") {
        add([(page, annotation)], name: name)
    }

    /// Redaction marks make written text plain page content: it must not flow out from under them.
    func add(_ items: [(PDFPage, PDFAnnotation)], name: String) {
        guard !items.isEmpty else { return }
        perform(name, redo: { [unowned self] in items.forEach { current($0.0).addAnnotation($0.1) } },
                undo: { [unowned self] in items.forEach { current($0.0).removeAnnotation($0.1) } },
                fixing: items.filter { Annotate.isRedactionMark($0.1) }.map(\.0))
    }

    func remove(_ annotation: PDFAnnotation, from page: PDFPage) {
        perform("Delete", redo: { [unowned self] in current(page).removeAnnotation(annotation) },
                undo: { [unowned self] in current(page).addAnnotation(annotation) })
    }

    func move(_ annotation: PDFAnnotation, from old: CGRect, to new: CGRect, name: String = "Move") {
        guard old != new else { return }
        perform(name, redo: { annotation.bounds = new }, undo: { annotation.bounds = old })
    }

    // MARK: Pages

    func index(of page: PDFPage) -> Int { pdf.index(for: page) }

    func rotate(_ pages: [PDFPage], by degrees: Int) {
        let pages = finished(pages)
        func turn(_ pages: [PDFPage], _ by: Int) { pages.forEach { $0.rotation = (($0.rotation + by) % 360 + 360) % 360 } }
        perform("Rotate", redo: { [unowned self] in turn(pages.map(current), degrees) },
                undo: { [unowned self] in turn(pages.map(current), -degrees) }, pages: true, fixing: pages)
    }

    func delete(_ pages: [PDFPage]) {
        guard !pages.isEmpty, pages.count < pdf.pageCount else { return }
        let pages = finished(pages)
        let doc = pdf
        let positions = pages.map { (doc.index(for: $0), $0) }.sorted { $0.0 < $1.0 }
        perform("Delete Pages", redo: { [unowned self] in positions.reversed().forEach { doc.removePage(at: doc.index(for: current($0.1))) } },
                undo: { [unowned self] in positions.forEach { doc.insert(current($0.1), at: min($0.0, doc.pageCount)) } }, pages: true, fixing: pages)
    }

    /// Moves `pages` (kept in document order) so they land before the page that is at `destination` now.
    /// Only the moved pages are touched – no rebuild of the whole page tree, so it stays fast on huge files.
    func move(_ pages: [PDFPage], to destination: Int) {
        let doc = pdf, pages = finished(pages)
        let moving = pages.map { (doc.index(for: $0), $0) }.sorted { $0.0 < $1.0 }
        guard !moving.isEmpty else { return }
        let shift = moving.filter { $0.0 < destination }.count
        let target = min(max(destination - shift, 0), doc.pageCount - moving.count)
        let originals = moving
        if originals.enumerated().allSatisfy({ $0.element.0 == target + $0.offset }) { return }   // already there
        perform("Move Pages", redo: { [unowned self] in
            originals.reversed().forEach { doc.removePage(at: doc.index(for: current($0.1))) }
            originals.enumerated().forEach { doc.insert(current($1.1), at: min(target + $0, doc.pageCount)) }
        }, undo: { [unowned self] in
            originals.forEach { doc.removePage(at: doc.index(for: current($0.1))) }
            originals.forEach { doc.insert(current($0.1), at: min($0.0, doc.pageCount)) }
        }, pages: true)
    }

    func insert(_ pages: [PDFPage], at index: Int, name: String = "Insert Pages") {
        let doc = pdf
        let i = min(max(index, 0), doc.pageCount)
        perform(name, redo: { [unowned self] in pages.enumerated().forEach { doc.insert(current($1), at: min(i + $0, doc.pageCount)) } },
                undo: { [unowned self] in pages.forEach { doc.removePage(at: doc.index(for: current($0))) } }, pages: true)
        if name == "Insert Pages" { NotificationCenter.default.post(name: .papyrPagesInserted, object: self, userInfo: ["pages": pages]) }
    }

    func insertBlank(after index: Int) {
        let size = pdf.page(at: min(max(index, 0), pdf.pageCount - 1)).map { PageGeometry.displaySize($0) } ?? Importer.a4.size
        insert([Importer.blankPage(size: size)], at: index + 1, name: "Insert Blank Page")
    }

    func duplicate(_ pages: [PDFPage]) {
        let pages = finished(pages)
        let copies = pages.compactMap(CheckboxRepair.copy)
        guard let last = pages.map({ pdf.index(for: $0) }).max() else { return }
        insert(copies, at: last + 1, name: "Duplicate Pages")
    }

    /// Pages of another file (PDF, image, text...) after `index`.
    /// A protected PDF needs `password`; it throws `LockedFile` instead of inserting blank pages.
    func insertFile(_ url: URL, after index: Int, password: String? = nil) throws {
        let other = try Importer.document(at: url)
        if other.isLocked {
            guard let password, other.unlock(withPassword: password) else { throw LockedFile(name: url.lastPathComponent, triedPassword: password != nil) }
        }
        let pages = (0..<other.pageCount).compactMap { other.page(at: $0).flatMap(CheckboxRepair.copy) }
        guard !pages.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        insert(pages, at: index + 1, name: "Insert Pages")
    }

    func extract(_ pages: [PDFPage]) -> PDFDocument {
        let out = PDFDocument(), pages = finished(pages)
        for p in pages.sorted(by: { pdf.index(for: $0) < pdf.index(for: $1) }) {
            if let c = CheckboxRepair.copy(p) { out.insert(c, at: out.pageCount) }
        }
        return out
    }

    /// Crops every page to `rect` (clamped to each page's own box) as one undo step.
    func crop(_ pages: [PDFPage], to rect: CGRect) {
        let changes = finished(pages).compactMap { p -> (PDFPage, CGRect, CGRect)? in
            let old = p.bounds(for: .cropBox), new = rect.intersection(old)
            return new.width > 10 && new.height > 10 ? (p, old, new) : nil
        }
        guard !changes.isEmpty else { return }
        perform("Crop", redo: { [unowned self] in changes.forEach { current($0.0).setBounds($0.2, for: .cropBox) } },
                undo: { [unowned self] in changes.forEach { current($0.0).setBounds($0.1, for: .cropBox) } }, pages: true, fixing: changes.map(\.0))
    }

    // MARK: Redaction and OCR (page replacement)

    /// Swaps pages for rebuilt ones; undo swaps them back.
    @discardableResult
    func replace(_ all: [(old: PDFPage, new: PDFPage)], name: String) -> Int {
        let doc = pdf
        // Pages deleted while the (slow) rebuild ran are skipped.
        let olds = finished(all.map(\.old))
        let pairs = zip(olds, all).map { (old: $0, new: $1.new) }.filter { doc.index(for: $0.old) != NSNotFound }
        guard !pairs.isEmpty else { return 0 }
        settle(pairs.map(\.new))
        func swap(_ items: [(from: PDFPage, to: PDFPage)]) {
            // Outline entries and links name page objects: move them along (redo and undo alike). Indexed before the
            // swap: PDFKit resolves a target lazily and loses it once its page is gone.
            let links = PageLinks.Index(doc)
            var done: [(from: PDFPage, to: PDFPage)] = []
            for item in items {
                let i = doc.index(for: item.from)
                guard i != NSNotFound, i >= 0, i < doc.pageCount else { continue }
                doc.removePage(at: i)
                doc.insert(item.to, at: i)
                links.add(linksOn: item.to)
                done.append(item)
            }
            links.retarget(done)
        }
        perform(name, redo: { [unowned self] in swap(pairs.map { (current($0.old), current($0.new)) }) },
                undo: { [unowned self] in swap(pairs.map { (current($0.new), current($0.old)) }) },
                pages: true, fixing: pairs.map(\.old))
        return pairs.count
    }

    /// Renders a page for redaction; replaceable so tests can simulate a failed render.
    var redactionRender: (PDFPage, [CGRect], [PDFAnnotation], CGFloat) -> (CGImage, CGSize)? = {
        Redactor.render($0, rects: $1, hiding: $2, dpi: $3)
    }

    /// Burns all pending redaction marks in. Returns the number of pages rebuilt.
    @MainActor
    func applyRedactions(dpi: CGFloat = 300, recognize: Bool = true, progress: ((Double) -> Void)? = nil) async -> Int {
        onBody { $0.finish() }
        let work = Redactor.pending(in: pdf)
        var pairs: [(old: PDFPage, new: PDFPage)] = []
        for (n, item) in work.enumerated() {
            let rects = item.marks.map(\.bounds)
            guard let (image, size) = redactionRender(item.page, rects, item.marks, dpi) else { continue }
            var lines: [OCRLine] = []
            if recognize {
                lines = await Task.detached(priority: .userInitiated) { OCR.recognize(image, pageSize: size) }.value
                let boxes = rects.map { PageGeometry.toDisplay($0, on: item.page) }
                lines.removeAll { l in boxes.contains { Redactor.cuts($0, l.rect) } }
            }
            if let page = OCR.rasterPage(image: image, size: size, lines: lines) { pairs.append((item.page, page)) }
            progress?(Double(n + 1) / Double(work.count))
        }
        let done = replace(pairs, name: "Apply Redactions")
        if done > 0 { pdf.documentAttributes = [:]; metaStripped = true; isRedacted = true }   // Info and XMP may leak what was redacted
        return done
    }

    /// Same as `applyRedactions` but blocking – used when saving, where every mark must be burned in before the bytes
    /// are written. Throws when a mark is left over (a page failed to render), so nothing unredacted gets saved.
    @discardableResult
    func applyRedactionsNow(dpi: CGFloat = 300) throws -> Int {
        try withFinishedPages { try burnRedactions(dpi: dpi) }
    }

    private func burnRedactions(dpi: CGFloat) throws -> Int {
        var pairs: [(old: PDFPage, new: PDFPage)] = []
        for item in Redactor.pending(in: pdf) {
            let rects = item.marks.map(\.bounds)
            guard let (image, size) = redactionRender(item.page, rects, item.marks, dpi) else { continue }
            var lines = OCR.recognize(image, pageSize: size)
            let boxes = rects.map { PageGeometry.toDisplay($0, on: item.page) }
            lines.removeAll { l in boxes.contains { Redactor.cuts($0, l.rect) } }
            if let page = OCR.rasterPage(image: image, size: size, lines: lines) { pairs.append((item.page, page)) }
        }
        let done = replace(pairs, name: "Apply Redactions")
        if done > 0 { pdf.documentAttributes = [:]; metaStripped = true; isRedacted = true }
        let left = Redactor.pending(in: pdf).count
        if left > 0 { throw RedactionError(pages: left) }
        return done
    }

    /// Adds a searchable text layer to the given pages.
    @MainActor
    func recognizeText(in pages: [PDFPage], force: Bool = false, progress: ((Double) -> Void)? = nil) async -> Int {
        var pairs: [(old: PDFPage, new: PDFPage)] = []
        let todo = finished(pages).filter { force || !OCR.hasText($0) }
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

struct RedactionError: LocalizedError {
    let pages: Int
    var errorDescription: String? {
        String(localized: "Redaction failed on \(pages) page(s), so nothing was saved. Try again, or remove the marks on those pages.")
    }
}

enum ExportError: LocalizedError {
    case locked, unreadable
    var errorDescription: String? {
        switch self {
        case .locked: String(localized: "Unlock the PDF first.")
        case .unreadable: String(localized: "The document could not be copied.")
        }
    }
}

/// A protected PDF to insert: no or a wrong password.
struct LockedFile: LocalizedError {
    let name: String
    let triedPassword: Bool
    var errorDescription: String? {
        triedPassword ? String(localized: "Wrong password for “\(name)”.") : String(localized: "“\(name)” is password protected.")
    }
}
