import AppKit
import PDFKit

/// The text of a new document: one storage and one layout, a text container and a text view per page (TextKit's classic
/// page setup). While writing, the text views lie exactly over the pages; otherwise the text is real page content,
/// drawn from the same layout. Pictures, signatures and marks are ordinary annotations of those pages.
@MainActor
final class TextBody: NSObject, PageBody, @preconcurrency NSLayoutManagerDelegate, NSTextViewDelegate {
    static let margin: CGFloat = 56

    /// One page of the text.
    private final class Sheet {
        var page: PDFPage
        let container: NSTextContainer
        let view: WriteTextView
        /// Pictures the text flows around (page space).
        var holes: [CGRect] = []
        var imprint = Imprint()
        init(page: PDFPage, container: NSTextContainer, view: WriteTextView) { self.page = page; self.container = container; self.view = view }
    }

    /// What a page's content was drawn from: pages whose imprint did not change are kept.
    private struct Imprint: Equatable {
        var text = NSAttributedString(), holes: [CGRect] = [], size = CGSize.zero
        /// Line indents and justification also depend on the text around the page.
        var startsParagraph = true, endsParagraph = true
    }

    let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let host = WriteHost()
    private weak var file: PDFFile?
    private(set) weak var canvas: CanvasView?
    private var workspace: Workspace? { canvas?.workspace }
    private(set) var paper: PageTools.Paper
    private(set) var writing = false
    /// The first `count` sheets are pages of the document; the rest is kept for text to grow into (and for undo).
    private var sheets: [Sheet] = []
    private var count = 1
    private var overflow = false, queued = false, finishing = false
    private let draft: ComposerDraft?
    private var draftTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    /// A new document in write mode, with the text of a draft that was never saved.
    static func start(in file: PDFFile, folder: URL = ComposerDraft.standard) {
        file.isNew = false
        let draft = ComposerDraft.claim(in: folder)
        let body = TextBody(file, paper: WriteStyle.paper, draft: draft)
        if let text = draft.load() { body.restore(text, objects: draft.loadObjects()) }
    }

    init(_ file: PDFFile, paper: PageTools.Paper, draft: ComposerDraft? = nil) {
        self.file = file; self.paper = paper; self.draft = draft
        super.init()
        storage.addLayoutManager(layout)
        layout.delegate = self
        addSheets(2)
        view.configure()
        view.delegate = self
        let doc = PDFDocument()
        doc.insert(sheets[0].page, at: 0)
        file.pdf = doc
        file.settle([sheets[0].page])
        file.body = self
        file.onSaved = { draft?.clear() }
        let nc = NotificationCenter.default
        observers = [nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveDraft() }
        }]
        // Once the text is plain page content nobody asks for `edited()`, but the draft must learn of marks and redactions.
        for name in [Notification.Name.papyrPagesChanged, .papyrContentChanged] {
            observers.append(nc.addObserver(forName: name, object: file, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.file?.body !== self else { return }
                    self.scheduleDraft()
                }
            })
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        draft?.release()
    }

    // MARK: PageBody

    var pages: [PDFPage] { sheets.prefix(count).map(\.page) }
    var isBlank: Bool { storage.length == 0 && file?.pdf.pageCount == count && sheets.allSatisfy { $0.page.annotations.isEmpty } }
    var name: String? { storage.string.contains { !$0.isWhitespace } ? Self.fileName(for: storage.string) : nil }

    func willEdit() {
        view.breakUndoCoalescing()
        if !isLaidOut || queued { settle() }
    }

    func edited() {
        guard !finishing else { return }
        var moved = false
        for s in sheets {
            let holes = s.page.annotations.filter(\.wrapsText).map(\.bounds)
            if holes != s.holes { setHoles(holes, on: s); moved = true }
        }
        if writing { queue() } else if moved { finish() } else { show(needed) }
        scheduleDraft()
    }

    func finish() {
        guard let file, !finishing else { return }
        finishing = true
        defer { finishing = false }
        settle()
        let stale = sheets.prefix(count).compactMap { s in let new = imprint(of: s); return new == s.imprint ? nil : (sheet: s, imprint: new) }
        guard !stale.isEmpty, let doc = TextPaginator.pages(of: layout, stale.map(\.sheet.container), pageSize: paper.size, margin: Self.margin) else { return }
        let new = (0..<doc.pageCount).compactMap { doc.page(at: $0) }
        guard new.count == stale.count else { return }
        if writing { new.forEach { VeiledPage.set(true, on: $0) } }
        keepingView { file.renew(zip(stale, new).map { (old: $0.sheet.page, new: $1) }) }
        for (s, page) in zip(stale, new) { s.sheet.page = page; s.sheet.imprint = s.imprint }
        file.post(pages: true)
    }

    func setVeiled(_ on: Bool) { pages.forEach { VeiledPage.set(on && writing, on: $0) } }

    func detached() { stop() }

    // MARK: Writing

    var view: WriteTextView { sheets[0].view }

    func begin(on canvas: CanvasView) {
        self.canvas = canvas
        writing = true
        setVeiled(true)
        place()
        host.isHidden = false
        canvas.redrawPages()
        focus()
    }

    func end() {
        guard writing else { return }
        finish()
        stop()
    }

    private func stop() {
        guard writing else { return }
        writing = false
        setVeiled(false)
        canvas?.redrawPages()
        // the text stays until PDFKit has drawn the pages (same place, so nothing flickers)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.writing else { return }
            self.host.removeFromSuperview()
        }
    }

    func focus() {
        guard writing, let canvas, let window = canvas.window else { return }
        let now = active
        if canvas.displayMode == .singlePage || canvas.displayMode == .twoUp, !canvas.visiblePages.contains(now.page) { canvas.go(to: now.page) }
        if now.view.superview == nil { place() }
        window.makeFirstResponder(now.view)
    }

    /// The sheet with the insertion point.
    private var active: Sheet {
        let at = view.selectedRange().location
        guard storage.length > 0, isLaidOut else { return sheets[0] }
        let c = at >= storage.length && layout.extraLineFragmentTextContainer != nil ? layout.extraLineFragmentTextContainer
            : layout.textContainer(forGlyphAt: layout.glyphIndexForCharacter(at: min(at, storage.length - 1)), effectiveRange: nil)
        return sheets.first { $0.container === c } ?? sheets[0]
    }

    /// Lays the text views over their pages. Zoom needs nothing: the views live in PDFKit's unscaled document view.
    func place() {
        guard writing, let canvas, let doc = canvas.documentView, let pdf = file?.pdf else { return }
        if host.superview !== doc { doc.addSubview(host) }
        if host.frame != doc.bounds { host.frame = doc.bounds }
        let all = canvas.displayMode == .singlePageContinuous || canvas.displayMode == .twoUpContinuous
        let shown = all ? [] : canvas.visiblePages
        for (i, s) in sheets.enumerated() {
            guard i < count, pdf.index(for: s.page) != NSNotFound, all || shown.contains(s.page) else {
                if s.view.superview != nil {
                    if canvas.window?.firstResponder === s.view { canvas.window?.makeFirstResponder(canvas) }
                    s.view.removeFromSuperview()
                }
                continue
            }
            // a point, not the rectangle: PDFKit rounds rectangles to whole pixels
            let r = CGRect(origin: doc.convert(canvas.convert(CGPoint(x: 0, y: paper.size.height), from: s.page), from: canvas), size: paper.size)
            if s.view.frame != r { s.view.frame = r }
            if s.view.superview !== host { host.addSubview(s.view) }
        }
    }

    func view(for page: PDFPage) -> WriteTextView? {
        writing ? sheets.prefix(count).first { $0.page === page }?.view : nil
    }

    /// Picture of a page while it is being written: the page object only gets the new text later. Nil when it is current.
    func thumbnail(of page: PDFPage, height: CGFloat) -> NSImage? {
        guard writing, isLaidOut, let s = sheets.prefix(count).first(where: { $0.page === page }) else { return nil }
        let k = height / paper.size.height
        return NSImage(size: CGSize(width: paper.size.width * k, height: height), flipped: true) { [layout] r in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            NSColor.white.setFill(); r.fill()
            cg.scaleBy(x: k, y: k)
            cg.saveGState()
            cg.translateBy(x: 0, y: r.height / k); cg.scaleBy(x: 1, y: -1)
            for a in page.annotations where a.shouldDisplay { a.draw(with: .cropBox, in: cg) }
            cg.restoreGState()
            let glyphs = layout.glyphRange(for: s.container), at = CGPoint(x: Self.margin, y: Self.margin)
            layout.drawBackground(forGlyphRange: glyphs, at: at)
            layout.drawGlyphs(forGlyphRange: glyphs, at: at)
            return true
        }.rasterized
    }

    func hasText(at p: CGPoint, on page: PDFPage) -> Bool {
        guard let s = sheets.prefix(count).first(where: { $0.page === page }) else { return false }
        let glyphs = layout.glyphRange(for: s.container)
        guard glyphs.length > 0 else { return false }
        let q = CGPoint(x: p.x - Self.margin, y: paper.size.height - p.y - Self.margin)
        let g = layout.glyphIndex(for: q, in: s.container)
        return NSLocationInRange(g, glyphs) && layout.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil).insetBy(dx: -3, dy: -2).contains(q)
    }

    func setCaret(at p: CGPoint, on page: PDFPage) {
        guard let v = view(for: page) else { return }
        v.setSelectedRange(NSRange(location: v.characterIndexForInsertion(at: CGPoint(x: p.x, y: paper.size.height - p.y)), length: 0))
        v.window?.makeFirstResponder(v)
    }

    /// Where a pasted picture goes: the middle of the line with the insertion point.
    var caretPoint: (page: PDFPage, point: CGPoint) {
        let s = active, at = min(view.selectedRange().location, storage.length)
        var line = layout.extraLineFragmentRect
        if at < storage.length || line.isEmpty, storage.length > 0 {
            line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: min(at, storage.length - 1)), effectiveRange: nil)
        }
        return (s.page, CGPoint(x: paper.size.width / 2, y: max(paper.size.height - Self.margin - line.midY, Self.margin)))
    }

    // MARK: Pages

    private var area: CGSize { CGSize(width: paper.size.width - 2 * Self.margin, height: paper.size.height - 2 * Self.margin) }
    /// Everything has a place. Text beyond the last container counts as laid out for TextKit, but stands nowhere.
    private var isLaidOut: Bool {
        storage.length == 0 || layout.firstUnlaidCharacterIndex() >= storage.length
            && layout.textContainer(forGlyphAt: max(layout.numberOfGlyphs - 1, 0), effectiveRange: nil, withoutAdditionalLayout: true) != nil
    }

    private func addSheets(_ n: Int) {
        for _ in 0..<n {
            let c = NSTextContainer(size: area)
            c.lineFragmentPadding = 0
            layout.addTextContainer(c)
            let v = WriteTextView(frame: CGRect(origin: .zero, size: paper.size), textContainer: c)
            v.setUp(for: self)
            let s = Sheet(page: Importer.blankPage(size: paper.size), container: c, view: v)
            s.imprint.size = paper.size
            sheets.append(s)
        }
    }

    /// Pages the text takes up.
    private var needed: Int {
        guard storage.length > 0 else { return 1 }
        let last = layout.extraLineFragmentTextContainer
            ?? layout.textContainer(forGlyphAt: max(layout.numberOfGlyphs - 1, 0), effectiveRange: nil, withoutAdditionalLayout: true)
        return (sheets.lastIndex { $0.container === last } ?? 0) + 1
    }

    func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        if textContainer == nil { overflow = true }
        if textContainer == nil || layoutFinishedFlag { queue() }
    }

    /// Page count follows the text once TextKit has laid it out (in the background for long texts).
    private func queue() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.queued else { return }
            self.queued = false
            if self.isLaidOut { self.show(self.needed) } else if self.overflow { self.settle() }
            if self.writing { self.followCaret() }
        }
    }

    /// More room, doubling: adding pages one by one would lay the rest out again each time. False when it cannot help
    /// (a glyph that fits no page).
    private func grow() -> Bool {
        guard let last = sheets.last, layout.glyphRange(for: last.container).length > 0 else { return false }
        addSheets(sheets.count)
        return true
    }

    /// Finishes the layout and the page count now.
    func settle() {
        queued = false
        while true {
            layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: storage.length))
            if isLaidOut || !grow() { break }
        }
        overflow = false
        show(needed)
    }

    /// Makes the first `n` sheets pages of the document; a page with something placed on it stays.
    private func show(_ n: Int) {
        guard let file, file.body === self else { return }
        let n = max(n, (sheets.lastIndex { !$0.page.annotations.isEmpty } ?? 0) + 1)
        if n >= sheets.count { addSheets(n + 1 - sheets.count) }
        guard n != count else { return }
        let pdf = file.pdf
        keepingView {
            while count < n {
                let page = sheets[count].page
                VeiledPage.set(writing, on: page)
                file.settle([page])
                pdf.insert(page, at: min(pdf.index(for: sheets[count - 1].page) + 1, pdf.pageCount))
                count += 1
            }
            while count > n {
                count -= 1
                let i = pdf.index(for: sheets[count].page)
                if i != NSNotFound { pdf.removePage(at: i) }
            }
        }
        if !finishing { file.post(pages: true) }
    }

    private func keepingView(_ work: () -> Void) { if let canvas { canvas.keepingView(work) } else { work() } }

    private func imprint(of s: Sheet) -> Imprint {
        let r = layout.characterRange(forGlyphRange: layout.glyphRange(for: s.container), actualGlyphRange: nil)
        let text = storage.string as NSString
        func breaks(_ i: Int) -> Bool { i < 0 || i >= text.length || CharacterSet.newlines.contains(Unicode.Scalar(text.character(at: i)) ?? " ") }
        return Imprint(text: storage.attributedSubstring(from: r), holes: s.holes, size: paper.size,
                       startsParagraph: r.length == 0 || breaks(r.location - 1), endsParagraph: r.length == 0 || breaks(NSMaxRange(r) - 1) || NSMaxRange(r) == text.length)
    }

    private func setHoles(_ holes: [CGRect], on s: Sheet) {
        s.holes = holes
        s.container.exclusionPaths = holes.map {
            NSBezierPath(rect: CGRect(x: $0.minX - Self.margin, y: paper.size.height - $0.maxY - Self.margin, width: $0.width, height: $0.height).insetBy(dx: -8, dy: -4))
        }
    }

    /// Another paper size: the text flows anew, placed objects keep their distance to the top edge. One undo step.
    func setPaper(_ new: PageTools.Paper) {
        guard let file, new != paper else { return }
        let old = paper
        file.perform(String(localized: "Page Size"), redo: { [unowned self] in resize(new) }, undo: { [unowned self] in resize(old) }, pages: true)
    }

    private func resize(_ new: PageTools.Paper) {
        let up = new.size.height - paper.size.height
        paper = new
        for s in sheets {
            s.page.annotations.forEach { $0.bounds.origin.y += up }
            s.container.size = area
            s.view.setFrameSize(new.size)
            setHoles(s.holes.map { $0.offsetBy(dx: 0, dy: up) }, on: s)
        }
        finish()
        // Spare pages are not redrawn above, but the text may grow into them at any time.
        for s in sheets.dropFirst(count) { for box in [PDFDisplayBox.mediaBox, .cropBox] { s.page.setBounds(CGRect(origin: .zero, size: new.size), for: box) } }
    }

    // MARK: Text changes

    func undoManager(for view: NSTextView) -> UndoManager? { file?.undoManager }

    func textDidChange(_ notification: Notification) {
        file?.textEdited()
        if writing { queue() } else { finish() }
        if storage.length < 40 { view.needsDisplay = true }          // placeholder
        workspace?.textEdited()
        scheduleDraft()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard writing else { return }
        styleChanged()
        followCaret()
    }

    /// The page being written on is shown and has the keyboard, also when it has just been added.
    private func followCaret() {
        guard isLaidOut, let typing = canvas?.window?.firstResponder as? WriteTextView, typing.layoutManager === layout,
              view.selectedRange().length == 0 else { return }
        let now = active
        guard typing !== now.view, let pdf = file?.pdf, pdf.index(for: now.page) != NSNotFound else { return }
        focus()
        now.view.scrollRangeToVisible(view.selectedRange())
    }

    func styleChanged() { workspace?.refreshWriteStyle() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        workspace?.tool = .browse
        return true
    }

    /// Replaces the whole text (one undo step).
    func setText(_ text: NSAttributedString) {
        let all = NSRange(location: 0, length: storage.length)
        view.breakUndoCoalescing()
        guard view.shouldChangeText(in: all, replacementString: text.string) else { return }
        storage.setAttributedString(text)
        view.didChangeText()
        view.breakUndoCoalescing()
        settle()
    }

    /// File name from the first words.
    nonisolated static func fileName(for text: String) -> String {
        let words = text.split(maxSplits: 5, whereSeparator: { $0.isWhitespace }).prefix(5).joined(separator: " ")
        let clean = String(words.unicodeScalars.filter { !"/:\\?*\"<>|".unicodeScalars.contains($0) && !$0.properties.isDefaultIgnorableCodePoint }.map(Character.init))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.controlCharacters))
        return clean.isEmpty ? "Document" : String(clean.prefix(60))
    }

    // MARK: Draft

    private func restore(_ text: NSAttributedString, objects: PDFDocument?) {
        // Placed objects and marks belong to the paper they were placed on, not to today's default.
        if let size = objects?.page(at: 0)?.bounds(for: .mediaBox).size, let was = PageTools.Paper.match(size)?.paper, was != paper { resize(was) }
        storage.setAttributedString(text)
        file?.draftObjects = objects
        var marks: [(Int, PDFAnnotation)] = []
        for i in 0..<(objects?.pageCount ?? 0) {
            guard let from = objects?.page(at: i) else { continue }
            if i >= sheets.count { addSheets(i + 1 - sheets.count) }
            for a in from.annotations {
                from.removeAnnotation(a)
                if Annotate.isRedactionMark(a) { marks.append((i, a)) } else { sheets[i].page.addAnnotation(a) }
            }
        }
        file?.textEdited()
        edited()
        finish()
        file?.add(marks.map { (sheets[$0.0].page, $0.1) }, name: String(localized: "Mark for Redaction"))
    }

    private func scheduleDraft() {
        guard let draft else { return }
        draftTask?.cancel()
        // Emptied again: at once, a window closed right now would leave the old text behind.
        if isBlank { return draft.clear() }
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.saveDraft() }
        }
    }

    func saveDraft() {
        guard let draft, let file, file.body === self || file.isDirty else { return }
        guard file.isDirty, file.body === self || !file.isRedacted else { return draft.clear() }
        draft.save(storage)
        let used = sheets.lastIndex { !$0.page.annotations.isEmpty }.map { $0 + 1 } ?? 0
        draft.saveObjects(sheets.prefix(used).map(\.page), size: paper.size)
    }
}

/// Carries the text views above PDFKit's page views (which come and go while scrolling).
private final class WriteHost: NSView {
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.zPosition = 1
        appearance = NSAppearance(named: .aqua)         // paper is always light
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The text of one page while writing.
final class WriteTextView: NSTextView {
    private weak var body: TextBody?

    override var textContainerOrigin: NSPoint { NSPoint(x: TextBody.margin, y: TextBody.margin) }

    func setUp(for body: TextBody) {
        self.body = body
        isVerticallyResizable = false
        isHorizontallyResizable = false
    }

    /// Shared by all text views of one layout, so only the first page's view is set up.
    func configure() {
        isRichText = true
        importsGraphics = true
        allowsUndo = true
        usesFontPanel = true
        usesRuler = false
        isAutomaticQuoteSubstitutionEnabled = false
        drawsBackground = false
        insertionPointColor = .black
        typingAttributes = Self.plain
    }

    static let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black]

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let body, body.view === self, body.storage.length == 0 else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: typingAttributes[.font] ?? NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.gray]
        String(localized: "Start typing…").draw(at: textContainerOrigin, withAttributes: attrs)
    }

    /// NSTextView rounds its frame to pixels when it gets its layer: the text would stand beside the page's.
    override var layer: CALayer? {
        get { super.layer }
        set { let f = frame; super.layer = newValue; if frame != f { frame = f } }
    }

    override func mouseDown(with event: NSEvent) {
        body?.canvas?.select(nil)
        super.mouseDown(with: event)
    }

    /// The line being typed stays clear of the tool palette.
    override func scrollToVisible(_ rect: NSRect) -> Bool {
        super.scrollToVisible(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + 150 / max(body?.canvas?.scaleFactor ?? 1, 0.1)))
    }

    // Pictures are placed on the page like everywhere else in the app; text keeps its formatting.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.rtfd, .rtf, .string] }

    override func paste(_ sender: Any?) {
        if !placePicture(from: .general) { super.paste(sender) }
    }

    func placePicture(from pb: NSPasteboard) -> Bool {
        guard let canvas = body?.canvas, let at = body?.caretPoint, let image = Self.picture(on: pb) else { return false }
        canvas.placeImage(image, at: at.point, on: at.page)
        return true
    }

    // Files and pictures that also carry their name or address as text land on the text view instead of the window.
    private func isObject(_ info: NSDraggingInfo) -> Bool {
        let pb = info.draggingPasteboard
        return info.draggingSource as? NSTextView == nil && (pb.types?.contains(.fileURL) == true || Self.picture(on: pb) != nil)
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { isObject(info) ? .copy : super.draggingEntered(info) }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation { isObject(info) ? .copy : super.draggingUpdated(info) }
    override func prepareForDragOperation(_ info: NSDraggingInfo) -> Bool { isObject(info) || super.prepareForDragOperation(info) }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        guard isObject(info) else { return super.performDragOperation(info) }
        guard let canvas = body?.canvas, let ws = canvas.workspace else { return false }
        let p = canvas.convert(info.draggingLocation, from: nil)
        return DropHandler.handle(ws, pasteboard: info.draggingPasteboard, at: canvas.isFlipped ? p : CGPoint(x: p.x, y: canvas.bounds.height - p.y))
    }

    override func concludeDragOperation(_ info: NSDraggingInfo?) {
        if let info, isObject(info) { return }
        super.concludeDragOperation(info)
    }

    override func mouseMoved(with event: NSEvent) { if !overObject(event) { super.mouseMoved(with: event) } }
    override func cursorUpdate(with event: NSEvent) { if !overObject(event) { super.cursorUpdate(with: event) } }

    /// A placed picture lies above the text: arrow instead of the text cursor.
    private func overObject(_ event: NSEvent) -> Bool {
        guard let canvas = body?.canvas, canvas.placedObject(at: canvas.convert(event.locationInWindow, from: nil)) else { return false }
        NSCursor.arrow.set()
        return true
    }

    /// Browsers add the address of a picture as text; other text comes first.
    static func picture(on pb: NSPasteboard) -> NSImage? {
        let types = pb.types ?? []
        if !types.contains(.fileURL) {
            if types.contains(.rtf) || types.contains(.rtfd) { return nil }
            if types.contains(.string), pb.string(forType: .string)?.wholeMatch(of: /\s*(https?|data):\S+\s*/) == nil { return nil }
        }
        return (pb.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first
    }
}

private extension NSImage {
    /// Drawn once, now: a drawing handler would run again later, when the text has moved on.
    var rasterized: NSImage? { cgImage(forProposedRect: nil, context: nil, hints: nil).map { NSImage(cgImage: $0, size: size) } }
}
