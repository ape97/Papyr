import AppKit
import PDFKit

/// PDFView with Papyr's editing tools. Browsing, text selection, form fields and links stay PDFKit's own.
final class CanvasView: PDFView {
    weak var workspace: Workspace?
    private var file: PDFFile? { workspace?.file }

    private enum Drag {
        case move(PDFAnnotation, original: CGRect, start: CGPoint)
        case resize(PDFAnnotation, original: CGRect, anchor: CGPoint)
        case ink([CGPoint])
        case rect(start: CGPoint, current: CGPoint)
        case line(LineFit, start: CGPoint, current: CGPoint, copy: Bool)
    }
    private var drag: Drag?
    private var dragPage: PDFPage?
    private var dragCancelled = false
    private(set) var selected: (annotation: PDFAnnotation, page: PDFPage)?
    private var editor: InlineEditor?
    /// The page the open editor writes to.
    private(set) weak var editorPage: PDFPage?
    /// A line of page text picked with the Text tool (not yet an annotation): drag moves it, Return edits, Delete hides.
    private var lineSelection: (fit: LineFit, page: PDFPage)?
    private var dragCopies = false
    private var resizeStartSize: CGFloat = 0
    /// Where the dragged object is right now (page space). The annotation itself only changes on the drop.
    private var liveRect: CGRect?
    private var guides = AlignmentGuides()
    /// The annotation hidden while its picture is dragged or its text is edited.
    private weak var lifted: PDFAnnotation?
    private let overlay = CanvasOverlay(frame: .zero)
    private var settle = 0
    /// Fill Form: fields per page and whether they are filled, collected once per change.
    private var fieldBoxes: [ObjectIdentifier: [(rect: CGRect, filled: Bool)]] = [:]

    // MARK: Setup

    func configure() {
        autoScales = true
        displayMode = .singlePageContinuous
        displayDirection = .vertical
        displaysPageBreaks = true
        pageShadowsEnabled = true
        interpolationQuality = .high
        backgroundColor = .underPageBackgroundColor
        pageBreakMargins = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged), name: .PDFViewScaleChanged, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(annotationLayersChanged), name: Self.annotationsDidChange, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(annotationLayersChanged), name: Self.pageDrawingComplete, object: nil)
        // PDFKit reads scans on screen by itself and slips the words into the open page, but not into the saved file: the page
        // then looks searchable and Papyr's own recognition would skip it. (No public switch.)
        if responds(to: NSSelectorFromString("setDocumentAnalysisEnabled:")) { setValue(false, forKey: "documentAnalysisEnabled") }
        observeScrolling()
        overlay.frame = bounds
        addSubview(overlay)
    }

    // MARK: Sharp annotations

    // PDFKit renders each annotation into its own layer at 1 pixel per page point and scales that bitmap, so text
    // annotations look blurry on Retina or when zoomed while page text is re-tiled sharp. Re-render those layers at
    // the on-screen pixel density. PDFKit posts these (private) names once the layers exist.
    private static let annotationsDidChange = Notification.Name("PDFViewAnnotationsDidChange")
    private static let pageDrawingComplete = Notification.Name("PDFPageDrawingComplete")
    private static let maxLayerPixels: CGFloat = 4096 * 4096
    private var sharpenQueued = false

    @objc private func annotationLayersChanged() { queueSharpen() }

    private func queueSharpen() {
        guard !sharpenQueued else { return }
        sharpenQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.sharpenQueued = false
            self?.sharpenAnnotationLayers()
        }
    }

    /// Sets every annotation layer's `contentsScale` to screen scale × zoom (half steps, capped in size).
    func sharpenAnnotationLayers() {
        guard let root = layer, let window else { return }
        let target = ceil(window.backingScaleFactor * scaleFactor * 2) / 2
        func walk(_ l: CALayer) {
            if NSStringFromClass(type(of: l)).hasSuffix("AnnotationEffect") {
                let area = max(l.bounds.width * l.bounds.height, 1)
                let s = max(1, min(target, (Self.maxLayerPixels / area).squareRoot()))
                if abs(l.contentsScale - s) > 0.01 { l.contentsScale = s; l.setNeedsDisplay() }
            }
            l.sublayers?.forEach(walk)
        }
        walk(root)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        queueSharpen()
    }

    private var observingScroll = false
    private func observeScrolling() {
        guard !observingScroll, let clip = documentView?.enclosingScrollView?.contentView else { return }
        observingScroll = true
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged), name: NSView.boundsDidChangeNotification, object: clip)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeScrolling()
        writer?.focus()
    }

    @objc private func viewportChanged() { commitEditor(); queueSharpen(); updateOverlay() }

    // MARK: Written text

    /// The document's text while it is being written.
    private var writer: TextBody? { workspace?.tool == .write ? workspace?.body : nil }

    /// Draws the visible page content again (PDFKit has no public way; its page tiles are plain layers).
    func redrawPages() {
        func walk(_ l: CALayer) {
            if NSStringFromClass(type(of: l)).hasSuffix("LayerTile") {
                l.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)   // PDFKit's own drawing has a margin to cut off, this has none
                l.setNeedsDisplay()
            }
            l.sublayers?.forEach(walk)
        }
        if let root = documentView?.layer { walk(root) }
    }

    /// Runs `work` (page objects replaced, pages added or dropped) and stays exactly where the reader was.
    func keepingView(_ work: () -> Void) {
        guard let clip = documentView?.enclosingScrollView?.contentView else { return work() }
        let at = clip.bounds.origin, page = currentPage
        work()
        layoutDocumentView()
        if let page = page.flatMap({ file?.current($0) }), displayMode == .singlePage || displayMode == .twoUp,
           currentPage !== page, document?.index(for: page) != NSNotFound { go(to: page) }
        if clip.bounds.origin != at { clip.scroll(to: at); clip.enclosingScrollView?.reflectScrolledClipView(clip) }
    }

    /// A placed object (or a handle of the selected one) under the pointer; everything else on the page is text.
    func placedObject(at v: CGPoint) -> Bool {
        guard let page = page(for: v, nearest: false) else { return false }
        let p = convert(v, to: page)
        if let s = selected, s.page === page, Annotate.isResizable(s.annotation),
           handles(for: s.annotation.bounds).contains(where: { hypot($0.x - p.x, $0.y - p.y) < 9 / scaleFactor }) { return true }
        return hit(p, on: page) != nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let found = super.hitTest(point)
        guard let found, editor == nil, !(found is NSScroller), let writer else { return found }
        let v = superview.map { convert(point, from: $0) } ?? point
        if placedObject(at: v) { return self }
        if let page = page(for: v, nearest: false), let text = writer.view(for: page) { return text }
        return found is WriteTextView ? self : found
    }

    private func write(at p: CGPoint, on page: PDFPage) {
        workspace?.tool = .write
        workspace?.body?.setCaret(at: p, on: page)
    }

    override func layout() {
        super.layout()
        writer?.place()
        updateOverlay()
    }

    /// Annotations changed: PDFKit rebuilds their layers on the visible pages (the page content is not drawn again).
    func refresh() {
        if let s = selected, let file { selected = (s.annotation, file.current(s.page)) }
        writer?.place()
        visiblePages.forEach { annotationsChanged(on: $0) }
        fieldBoxes = [:]
        updateOverlay()
    }

    /// An object is being moved, resized or drawn right now.
    var isDragging: Bool { drag != nil }
    /// Alignment guides on screen.
    var guidesShown: Int { overlay.guidesShown }

    /// Escape or another tool in the middle of a drag: everything goes back, letting go does nothing any more.
    private func cancelDrag() {
        guard drag != nil else { return }
        drag = nil
        dragCancelled = true
        if let page = dragPage { drop(on: page) }
        updateOverlay()
    }

    func toolChanged() {
        cancelDrag()
        commitEditor()
        lineSelection = nil
        workspace?.placingDate = false
        if workspace?.tool != .browse { select(nil) }
        if let writer { writer.begin(on: self) } else { workspace?.body?.end() }
        fieldBoxes = [:]
        updateOverlay()
        window?.invalidateCursorRects(for: self)
    }

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        switch workspace?.tool ?? .browse {
        case .draw, .shape, .crop, .region: addCursorRect(visibleRect, cursor: .crosshair)
        case .text: addCursorRect(visibleRect, cursor: .iBeam)
        default: break
        }
    }

    /// Redact: text can be marked directly, everything else with a rectangle; the pointer shows which one it will be.
    override func setCursorFor(_ area: PDFAreaOfInterest) {
        if workspace?.tool == .write, let window {
            (placedObject(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) ? NSCursor.arrow : NSCursor.iBeam).set()
        } else if workspace?.tool == .redact { (area.contains(.textArea) ? NSCursor.iBeam : NSCursor.crosshair).set() } else { super.setCursorFor(area) }
    }

    // MARK: Selection of annotations

    func select(_ item: (PDFAnnotation, PDFPage)?) {
        selected = item.map { ($0.0, file?.current($0.1) ?? $0.1) }
        lineSelection = nil
        workspace?.hasSelectedAnnotation = item != nil
        updateOverlay()
    }

    func deleteSelection() {
        guard let s = selected, let file else { return }
        file.remove(s.annotation, from: s.page)
        select(nil)
        writer?.focus()
    }

    private func hit(_ p: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        let slack = 3 / max(scaleFactor, 0.1)
        if let s = selected, s.page === page, Annotate.isEditable(s.annotation), s.annotation.bounds.insetBy(dx: -slack, dy: -slack).contains(p) { return s.annotation }
        return page.annotations.reversed().first { a in
            Annotate.isEditable(a) && a.contents != Role.cover && !(writer != nil && a.isMarkup) && a.bounds.insetBy(dx: -slack, dy: -slack).contains(p) && Annotate.touches(a, p, slack: 2 * slack)
        }
    }

    private func handles(for b: CGRect) -> [CGPoint] {
        [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)]
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        dragCancelled = false
        let viewPoint = convert(event.locationInWindow, from: nil)
        if let ws = workspace, ws.tool == .fill, ws.forms.mouseDown(event, in: self) { return }
        // Form fields work with every tool: PDFKit handles the click and keeps the keyboard focus in the field.
        if let page = page(for: viewPoint, nearest: false), page.annotation(at: convert(viewPoint, to: page))?.type == "Widget" {
            commitEditor()
            return super.mouseDown(with: event)
        }
        window?.makeFirstResponder(self)
        commitEditor()
        dragCopies = event.modifierFlags.contains(.option)            // Option-drag duplicates text boxes
        guard let ws = workspace, let file else { return super.mouseDown(with: event) }
        guard let page = page(for: viewPoint, nearest: false) else { select(nil); return super.mouseDown(with: event) }
        let p = convert(viewPoint, to: page)
        dragPage = page

        switch ws.tool {
        case .browse:
            if editTextBox(at: p, on: page, event) || beginManipulating(at: p, on: page, onlyMarks: false) { break }
            select(nil)
            if event.clickCount == 2, ws.body?.hasText(at: p, on: page) == true { write(at: p, on: page) } else { super.mouseDown(with: event) }
        case .write:
            if editTextBox(at: p, on: page, event) || beginManipulating(at: p, on: page, onlyMarks: false) { break }
            select(nil)
            super.mouseDown(with: event)
        case .fill:
            select(nil)
            super.mouseDown(with: event)
        case .markup:
            super.mouseDown(with: event)       // PDFKit tracks the text selection; it returns on mouse up
            applyMarkup()
        case .text:
            textMouseDown(at: p, on: page, event: event)
        case .draw:
            drag = .ink([p])
        case .redact:
            // Existing marks stay movable and resizable like any object; empty space starts a new mark.
            if beginManipulating(at: p, on: page, onlyMarks: true) { break }
            select(nil)
            // Over text: PDFKit tracks the selection and it becomes marks. Elsewhere (or with Option): a rectangle.
            if !dragCopies, areaOfInterest(for: viewPoint).contains(.textArea) {
                super.mouseDown(with: event)
                redactSelection()
            } else { drag = .rect(start: p, current: p) }
        case .shape, .crop:
            select(nil)
            drag = .rect(start: p, current: p)
        case .region:
            // A press on the selected area (or its handles) moves/resizes it; anywhere else marks a new area.
            if let s = selected, s.page === page, s.annotation.bounds.insetBy(dx: -9 / scaleFactor, dy: -9 / scaleFactor).contains(p),
               beginManipulating(at: p, on: page, onlyMarks: false) { break }
            select(nil)
            drag = .rect(start: p, current: p)
        case .sign:
            if ws.placingDate { placeDate(at: p, on: page); return }
            if let image = ws.oneTimeSignature ?? ws.selectedSignature.flatMap(SignatureStore.shared.image(for:)) {
                ws.oneTimeSignature = nil
                place(Annotate.imageStamp(image, center: p, width: 170, on: page), on: page, name: String(localized: "Sign"))
            } else { ws.showSignatureSheet = true }
        case .image:
            pickImage(at: p, on: page)
        case .note:
            let a = Annotate.note(at: p, text: "")
            file.add(a, to: page, name: String(localized: "Add Note"))
            beginEditing(note: a, on: page)
        }
    }

    /// Double-click on a text box opens it without the Text tool.
    private func editTextBox(at p: CGPoint, on page: PDFPage, _ event: NSEvent) -> Bool {
        guard event.clickCount == 2, let a = hit(p, on: page), a.type == "FreeText" else { return false }
        select(nil)
        beginEditing(freeText: a, on: page)
        return true
    }

    /// Starts moving/resizing the selected annotation or the one under the pointer. Returns false if there is none.
    private func beginManipulating(at p: CGPoint, on page: PDFPage, onlyMarks: Bool) -> Bool {
        if let s = selected, s.page === page, Annotate.isResizable(s.annotation), !onlyMarks || Annotate.isRedactionMark(s.annotation) {
            let reach = 9 / scaleFactor
            let hs = handles(for: s.annotation.bounds)
            if let i = hs.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) < reach }) {
                resizeStartSize = (s.annotation as? TextLineAnnotation)?.drawFont.pointSize ?? 0
                drag = .resize(s.annotation, original: s.annotation.bounds, anchor: hs[3 - i])
                return true
            }
        }
        if let a = hit(p, on: page), !onlyMarks || Annotate.isRedactionMark(a) {
            select((a, page))
            drag = .move(a, original: a.bounds, start: p)
            return true
        }
        return false
    }

    /// Takes the picture of the object and hides the original: from now on only the picture moves.
    private func lift(_ a: PDFAnnotation, on page: PDFPage, keepOriginal: Bool) {
        guard liveRect == nil else { return }
        settle += 1
        let written = workspace?.body?.pages.contains { $0 === page } == true
        guides = Annotate.isRedactionMark(a) ? AlignmentGuides() : AlignmentGuides(on: page, without: a, margin: written ? TextBody.margin : nil)
        let image = AnnotationSnapshot.image(a, on: page, scale: scaleFactor * (window?.backingScaleFactor ?? 2))
        overlay.update { overlay.setCover(nil); overlay.setPreview(viewRect(a.bounds, on: page), image: image) }
        guard !keepOriginal else { return }
        lifted = a
        a.shouldDisplay = false
        annotationsChanged(on: page)
    }

    /// Shows the original again; the picture stays until PDFKit has drawn it at the new place.
    private func drop(on page: PDFPage) {
        liveRect = nil
        guides = AlignmentGuides()
        let page = file?.current(page) ?? page
        if let a = lifted { a.shouldDisplay = true; lifted = nil; annotationsChanged(on: page) }
        settle += 1
        let mine = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.settle == mine else { return }
            self.overlay.update { self.overlay.setPreview(nil); self.overlay.setCover(nil) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if dragCancelled { return }
        guard let drag, let page = dragPage else { return super.mouseDragged(with: event) }
        let p = convert(convert(event.locationInWindow, from: nil), to: page)
        switch drag {
        case .move(let a, let original, let start):
            if liveRect == nil, hypot(p.x - start.x, p.y - start.y) * scaleFactor < 1.5 { return }      // a click, not a drag
            lift(a, on: page, keepOriginal: dragCopies && copies(a))
            liveRect = caught(original.offsetBy(dx: p.x - start.x, dy: p.y - start.y), event)
        case .resize(let a, let original, let anchor):
            lift(a, on: page, keepOriginal: false)
            let new = caught(resized(a, original: original, anchor: anchor, to: p), of: a, original: original, anchor: anchor, event)
            liveRect = new
            // pictures and text scale; outlines keep their line width, so they are drawn again at the new size
            if a.type != "Stamp", !(a is TextLineAnnotation), let copy = a.copy() as? PDFAnnotation {
                copy.shouldDisplay = true
                copy.bounds = new
                let image = AnnotationSnapshot.image(copy, on: page, scale: scaleFactor * (window?.backingScaleFactor ?? 2))
                overlay.update { overlay.setPreview(previewFrame(new, original: new, on: page), image: image) }
            }
        case .ink(var pts):
            if let last = pts.last, hypot(p.x - last.x, p.y - last.y) < 1.2 / scaleFactor { return }
            pts.append(p); self.drag = .ink(pts)
        case .rect(let start, _):
            self.drag = .rect(start: start, current: p)
        case .line(let fit, let start, _, let copy):
            if liveRect == nil, hypot(p.x - start.x, p.y - start.y) * scaleFactor < 1.5 { return }
            if liveRect == nil { liftLine(fit, on: page) }
            liveRect = fit.cover.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
            self.drag = .line(fit, start: start, current: p, copy: copy)
        }
        updateOverlay()
    }

    /// How near a guide has to be, in page points.
    private var reach: CGFloat { 5 / max(scaleFactor, 0.1) }

    /// The moved object on the guides nearby (Command: free).
    private func caught(_ r: CGRect, _ event: NSEvent) -> CGRect {
        if event.modifierFlags.contains(.command) { guides.free(); return r }
        return guides.snap(r, reach: reach)
    }

    /// The same for a corner. Text boxes keep to the size of their text.
    private func caught(_ r: CGRect, of a: PDFAnnotation, original: CGRect, anchor: CGPoint, _ event: NSEvent) -> CGRect {
        if event.modifierFlags.contains(.command) || a is TextLineAnnotation { guides.free(); return r }
        let corner = CGPoint(x: abs(r.minX - anchor.x) < 0.01 ? r.maxX : r.minX, y: abs(r.minY - anchor.y) < 0.01 ? r.maxY : r.minY)
        return resized(a, original: original, anchor: anchor, to: guides.snap(corner: corner, keeping: a.type == "Stamp" ? anchor : nil, reach: reach))
    }

    /// Option-drag duplicates text boxes, and moved areas while the Move Area tool is active.
    private func copies(_ a: PDFAnnotation) -> Bool {
        a is TextLineAnnotation || ((a as? ImageStampAnnotation)?.image != nil && workspace?.tool == .region)
    }

    private func resized(_ a: PDFAnnotation, original: CGRect, anchor: CGPoint, to p: CGPoint) -> CGRect {
        // measured along the reading direction, so sideways pages behave like upright ones
        let turn = LineFitter.rotation((a as? TextLineAnnotation)?.angle ?? 0), back = turn.inverted()
        let from = original.applying(back), fix = anchor.applying(back), to = p.applying(back)
        var w = abs(to.x - fix.x), h = abs(to.y - fix.y)
        if a.type == "Stamp" || a is TextLineAnnotation {           // aspect kept
            w = max(w, 12)
            h = w * from.height / max(from.width, 1)
        } else { w = max(w, 8); h = max(h, 8) }
        return CGRect(x: to.x >= fix.x ? fix.x : fix.x - w, y: to.y >= fix.y ? fix.y : fix.y - h, width: w, height: h).applying(turn)
    }

    private func liftLine(_ fit: LineFit, on page: PDFPage) {
        settle += 1
        let image = AnnotationSnapshot.image(rect: fit.cover, on: page, scale: scaleFactor * (window?.backingScaleFactor ?? 2)) { ctx in
            guard let run = GlyphRun(fit.text, font: fit.font(for: fit.text) as CTFont, color: fit.style.color, kern: fit.kern) else { return }
            ctx.concatenate(page.transform(for: .cropBox))
            ctx.translateBy(x: fit.origin.x, y: fit.origin.y)
            ctx.concatenate(LineFitter.rotation(fit.angle))
            run.draw(in: ctx, at: .zero)
        }
        overlay.update { overlay.setPreview(viewRect(fit.cover, on: page), image: image) }
    }

    override func mouseUp(with event: NSEvent) {
        if dragCancelled { dragCancelled = false; return }
        guard let drag, let page = dragPage, let ws = workspace, let file else { return super.mouseUp(with: event) }
        self.drag = nil
        let live = liveRect
        switch drag {
        case .resize(let t as TextLineAnnotation, let original, let anchor):
            guard let live, live != original else { drop(on: page); select((t, page)); break }      // a click on a handle
            let turned = t.angle % 180 != 0
            let factor = turned ? live.height / max(original.height, 1) : live.width / max(original.width, 1)
            let oldSize = resizeStartSize, newSize = max(oldSize * factor, 3)
            // the corner opposite the handle stays put while the box takes the exact size of the new text
            t.setSize(newSize)
            let size = t.frame(for: t.contents ?? "", baseline: .zero).size
            t.setSize(oldSize)
            let new = CGRect(x: live.minX >= anchor.x - 0.01 ? anchor.x : anchor.x - size.width,
                             y: live.minY >= anchor.y - 0.01 ? anchor.y : anchor.y - size.height, width: size.width, height: size.height)
            file.perform(String(localized: "Resize Text"), redo: { t.setSize(newSize); t.bounds = new },
                         undo: { t.setSize(oldSize); t.bounds = original })
            drop(on: page)
            select((t, page))
        case .move(let t as TextLineAnnotation, let original, _) where dragCopies:
            if let live, live != original {
                let copy = t.duplicate()
                copy.bounds = live
                file.add(copy, to: page, name: String(localized: "Duplicate Text"))
                select((copy, page))
            }
            drop(on: page)
        case .move(let s as ImageStampAnnotation, let original, _) where dragCopies && copies(s):
            if let live, live != original {
                let copy = ImageStampAnnotation(image: s.image!, bounds: live)
                file.add(copy, to: page, name: String(localized: "Duplicate"))
                select((copy, page))
            } else { select((s, page)) }
            drop(on: page)
        case .move(let a, let original, _), .resize(let a, let original, _):
            if let live { file.move(a, from: original, to: live) }
            drop(on: page)
            select((a, page))
        case .ink(let pts):
            if let a = Annotate.ink(points: pts, color: ws.color, width: ws.lineWidth) { file.add(a, to: page, name: String(localized: "Draw")) }
        case .rect(let s, let c):
            let r = CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y))
            finishRect(r, start: s, end: c, on: page)
        case .line(let fit, let s, let c, let copy):
            if live != nil, hypot(c.x - s.x, c.y - s.y) > 2 / max(scaleFactor, 0.1) {
                placeLine(fit, on: page, offset: CGVector(dx: c.x - s.x, dy: c.y - s.y), copy: copy)
            }
            drop(on: page)
        }
        updateOverlay()
    }

    private func finishRect(_ r: CGRect, start: CGPoint, end: CGPoint, on page: PDFPage) {
        guard let ws = workspace, let file else { return }
        switch ws.tool {
        case .shape:
            guard hypot(r.width, r.height) > 4 else { return }
            file.add(Annotate.shape(ws.shape, from: start, to: end, color: ws.color, width: ws.lineWidth, fill: shapeFill(ws)), to: page, name: String(localized: "Add Shape"))
        case .redact:
            guard r.width > 3, r.height > 3 else { return }
            file.add(Annotate.redactionMark(r), to: page, name: String(localized: "Mark for Redaction"))
        case .crop:
            guard r.width > 20, r.height > 20 else { return }
            file.crop(ws.cropAllPages ? ws.pages : [page], to: r)
            ws.tool = .browse
        case .region:
            switch RegionMove.make(page: page, rect: r) {
            case .tooSmall:                             // a click: pick the area under it
                if let a = hit(end, on: page), a.type == "Stamp" { select((a, page)) }
            case .empty: ws.show(String(localized: "Nothing to move here"))
            case .ready(let cover, let stamp):
                file.add([(page, cover), (page, stamp)], name: String(localized: "Move Area"))
                select((stamp, page))                   // the next drag on it moves it
            }
        default: break
        }
    }

    private func shapeFill(_ ws: Workspace) -> NSColor? {
        ws.shapeFill ? ws.color.withAlphaComponent(ws.fillOpacity) : nil
    }

    // MARK: Date

    /// Today's date (system short format) as text in the font of the surrounding page text.
    private func placeDate(at p: CGPoint, on page: PDFPage) {
        guard let ws = workspace, let file else { return }
        ws.placingDate = false
        var style = FontMatcher.style(near: p, on: page) ?? FontMatcher.fallback
        if let f = ws.fontOverride { style.font = f }
        let text = Date().formatted(date: .numeric, time: .omitted)
        let box = Annotate.textBox(text, topLeft: p, on: page, font: style.font, color: style.color)
        file.add(box, to: page, name: "Add Date")
        ws.tool = .browse
        select((box, page))
    }

    // MARK: View commands

    func zoomToFit() { autoScales = true }
    func actualSize() { autoScales = false; scaleFactor = 1 }

    /// Converts a point of a top-left-origin SwiftUI overlay into this view's coordinates, then to the page under it.
    func pagePoint(fromTopLeft p: CGPoint) -> (page: PDFPage, point: CGPoint)? {
        let v = isFlipped ? p : CGPoint(x: p.x, y: bounds.height - p.y)
        guard let page = page(for: v, nearest: true) else { return nil }
        return (page, convert(v, to: page))
    }

    // MARK: Markup on a text selection

    private func applyMarkup() {
        guard let ws = workspace, let file, let sel = currentSelection, !(sel.string ?? "").isEmpty else { return }
        let color = ws.markup == .highlight ? ws.color.withAlphaComponent(0.45) : ws.color
        let items = Annotate.markup(ws.markup.subtype, selection: sel, color: color)
        file.add(items, name: String(localized: "Markup"))
        clearSelection()
    }

    /// The selected text as redaction marks (Redact tool, or the bar's button for a selection made before).
    func redactSelection() {
        guard let file, let sel = currentSelection, !(sel.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        file.add(Annotate.redactionMarks(sel), name: String(localized: "Mark for Redaction"))
        clearSelection()
    }

    // MARK: Placing images and signatures

    func place(_ stamp: ImageStampAnnotation, on page: PDFPage, name: String) {
        if let ws = workspace, ws.tool != .write { ws.tool = ws.tool == .image && ws.imageFromWriting ? .write : .browse }
        file?.add(stamp, to: page, name: name)
        select((stamp, page))
        if writer != nil { window?.makeFirstResponder(self) }
    }

    func pickImage(at p: CGPoint? = nil, on page: PDFPage? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) else { return }
        placeImage(img, at: p, on: page)
    }

    func placeImage(_ image: NSImage, at p: CGPoint? = nil, on page: PDFPage? = nil) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        guard let target = page ?? currentPage ?? document?.page(at: 0) else { return }
        let box = target.bounds(for: .cropBox)
        let center = p ?? CGPoint(x: box.midX, y: box.midY)
        let width = min(CGFloat(cg.width), PageGeometry.displaySize(target).width * 0.5)
        let stamp = Annotate.imageStamp(cg, center: center, width: max(width, 40), on: target)
        if let body = workspace?.body, body.pages.contains(target) { stamp.wrapsText = true }
        place(stamp, on: target, name: String(localized: "Add Image"))
    }

    @objc func paste(_ sender: Any?) {
        if let writer {                                                  // into the text, like with the insertion point in it
            if WriteTextView.picture(on: .general) == nil { select(nil); writer.focus() }
            return writer.view.paste(sender)
        }
        if let images = NSPasteboard.general.readObjects(forClasses: [NSImage.self]) as? [NSImage], let img = images.first {
            placeImage(img)
        } else { NSSound.beep() }
    }

    /// Text under a pending redaction mark never reaches the pasteboard.
    override func copy(_ sender: Any?) {
        if let sel = currentSelection, Redactor.covers(sel) {
            NSSound.beep()
            workspace?.show(String(localized: "Text under a redaction mark can't be copied."))
            return
        }
        super.copy(sender)
    }

    /// Cmd-P and the system Print item arrive here: print the burned-in copy, never the open document.
    override func printView(_ sender: Any?) {
        if let ws = workspace { Actions.print(ws) } else { NSSound.beep() }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let arrows: [UInt16: CGVector] = [123: CGVector(dx: -step, dy: 0), 124: CGVector(dx: step, dy: 0),
                                          125: CGVector(dx: 0, dy: -step), 126: CGVector(dx: 0, dy: step)]
        if isDragging {                                                  // no other key acts on an object in the air
            if event.keyCode == 53 { cancelDrag() }
            return
        }
        switch event.keyCode {
        case 51, 117:                                                    // delete / forward delete
            if let l = lineSelection {
                file?.add(Annotate.cover(l.fit.cover, color: l.fit.background), to: l.page, name: String(localized: "Delete Text"))
                lineSelection = nil; updateOverlay()
            } else if selected != nil { deleteSelection() } else { super.keyDown(with: event) }
        case 36, 76:                                                     // return: edit the picked text
            if let l = lineSelection { beginEditing(lineFit: l.fit, page: l.page) }
            else if let s = selected, s.annotation.type == "FreeText" { beginEditing(freeText: s.annotation, on: s.page) }
            else { super.keyDown(with: event) }
        case 53:                                                         // escape
            lineSelection = nil
            if writer != nil, selected != nil { select(nil); writer?.focus() } else { select(nil); workspace?.tool = .browse }
        case let k where arrows[k] != nil:                               // arrows nudge (shift: 10 pt)
            // "up" is up for the reader, also on sideways pages
            let page = lineSelection?.page ?? selected?.page
            let v = CGPoint(x: arrows[k]!.dx, y: arrows[k]!.dy).applying(LineFitter.rotation(page?.rotation ?? 0)), d = CGVector(dx: v.x, dy: v.y)
            if let l = lineSelection { placeLine(l.fit, on: l.page, offset: d, copy: false) }
            else if let s = selected { file?.move(s.annotation, from: s.annotation.bounds, to: s.annotation.bounds.offsetBy(dx: d.dx, dy: d.dy)); updateOverlay() }
            else { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }

    // MARK: Text tool

    /// Text tool: click text to pick it, drag to move (Option: duplicate), double-click or Return to edit;
    /// a click on empty space starts new text in the font of the nearest line.
    private func textMouseDown(at p: CGPoint, on page: PDFPage, event: NSEvent) {
        guard let ws = workspace else { return }
        lineSelection = nil
        // 1. a free-text box (or a handle of the selected one)
        if let s = selected, s.page === page, s.annotation.type == "FreeText", beginManipulating(at: p, on: page, onlyMarks: false) {
            if case .resize = drag { return }
            drag = nil
        }
        if let a = page.annotations.reversed().first(where: { $0.type == "FreeText" && $0.bounds.insetBy(dx: -2, dy: -2).contains(p) }) {
            ws.detectedStyle = TextStyle(font: (a as? TextLineAnnotation)?.drawFont ?? a.font ?? FontMatcher.fallback.font, color: a.fontColor ?? .black)
            if event.clickCount >= 2 { drag = nil; select(nil); beginEditing(freeText: a, on: page); return }
            select((a, page))
            drag = .move(a, original: a.bounds, start: p)
            return
        }
        select(nil)
        if ws.body?.hasText(at: p, on: page) == true { return write(at: p, on: page) }
        // 2. a line of page text
        if let whole = page.selectionForLine(at: p), whole.bounds(for: page).insetBy(dx: -2, dy: -2).contains(p) {
            let sel = LineFitter.segment(whole, on: page, near: p)
            if sel.bounds(for: page).insetBy(dx: -3, dy: -3).contains(p), let fit = LineFitter.fit(sel, on: page) {
                ws.fontOverride = nil; ws.colorOverride = nil   // overrides belong to one line, not the next
                ws.detectedStyle = fit.style
                lineSelection = (fit, page)
                if event.clickCount >= 2 { beginEditing(lineFit: fit, page: page); return }
                drag = .line(fit, start: p, current: p, copy: dragCopies)
                updateOverlay()
                return
            }
        }
        // 3. new text, in the font of the nearest text
        var style = FontMatcher.style(near: p, on: page) ?? FontMatcher.fallback
        if let f = ws.fontOverride { style.font = f }
        if let c = ws.colorOverride { style.color = c }
        ws.detectedStyle = style
        beginEditing(newAt: p, style: style, page: page)
    }

    /// The picked line as a movable text box at an offset; the original is covered unless it is a copy.
    private func placeLine(_ fit: LineFit, on page: PDFPage, offset d: CGVector, copy: Bool) {
        guard let file else { return }
        let box = Annotate.lineEdit(fit, text: fit.text)
        box.box.bounds = box.box.bounds.offsetBy(dx: d.dx, dy: d.dy)
        var items: [(PDFPage, PDFAnnotation)] = [(page, box.box)]
        if !copy { items.insert((page, box.cover), at: 0) }
        file.add(items, name: copy ? String(localized: "Duplicate Text") : String(localized: "Move Text"))
        lineSelection = nil
        select((box.box, page))
    }

    /// Applies the context bar's font/colour to the selected text box. Rapid changes (colour wheel drags) fold into
    /// one undo step: the registered closures read a shared box that later calls only update.
    private final class Restyle { var face: NSFont; var color: NSColor; let oldFace: NSFont, oldColor: NSColor, oldBounds: CGRect
        let anchor: CGPoint; let target: TextLineAnnotation; var at = Date()
        init(_ t: TextLineAnnotation, face: NSFont, color: NSColor) {
            target = t; self.face = face; self.color = color; oldFace = t.drawFont; oldColor = t.fontColor ?? .black
            oldBounds = t.bounds; anchor = t.baseline
        }
        func apply() { target.setFace(face); target.fontColor = color; target.bounds = target.frame(for: target.contents ?? "", baseline: anchor) }
    }
    private var restyleBurst: Restyle?

    func restyleSelectedText(font: NSFont?, color: NSColor?) {
        guard let s = selected, let t = s.annotation as? TextLineAnnotation, let file else { return }
        if let b = restyleBurst, b.target === t, Date().timeIntervalSince(b.at) < 1.5 {
            if let font { b.face = font }; if let color { b.color = color }
            b.at = Date(); b.apply(); refresh(); return
        }
        let b = Restyle(t, face: font ?? t.drawFont, color: color ?? t.fontColor ?? .black)
        restyleBurst = b
        file.perform(String(localized: "Text Style"), redo: { b.apply() },
                     undo: { b.target.setFace(b.oldFace); b.target.fontColor = b.oldColor; b.target.bounds = b.oldBounds })
        refresh()
    }

    private func beginEditing(newAt p: CGPoint, style: TextStyle, page: PDFPage) {
        let size = Annotate.measure(" ", font: style.font, width: nil)
        let turn = LineFitter.rotation(page.rotation), c = p.applying(turn.inverted())
        let rect = CGRect(x: c.x, y: c.y - size.height, width: max(size.width, 60), height: size.height).applying(turn)
        startEditor(InlineEditor(text: "", font: style.font, color: style.color, background: nil, multiline: true),
                    rect: rect, page: page) { [weak self] text in
            guard let self, let text, !text.isEmpty, let file = self.file else { return }
            file.add(Annotate.textBox(text, topLeft: p, on: page, font: style.font, color: style.color), to: page, name: String(localized: "Add Text"))
        }
    }

    private func beginEditing(freeText a: PDFAnnotation, on page: PDFPage) {
        let style = TextStyle(font: (a as? TextLineAnnotation)?.drawFont ?? a.font ?? FontMatcher.fallback.font, color: a.fontColor ?? .black)
        workspace?.detectedStyle = style
        let old = a.contents ?? "", oldBounds = a.bounds
        a.shouldDisplay = false
        annotationsChanged(on: page)
        startEditor(InlineEditor(text: old, font: style.font, color: style.color, background: nil, multiline: true),
                    rect: a.bounds, page: page) { [weak self] text in
            a.shouldDisplay = true
            guard let self, let text, let file = self.file else { self?.refresh(); return }
            if text.isEmpty { file.remove(a, from: page); return }
            guard text != old else { self.refresh(); return }
            if let t = a as? TextLineAnnotation {
                let new = t.frame(for: text, baseline: t.baseline)
                file.perform(String(localized: "Edit Text"), redo: { t.contents = text; t.bounds = new },
                             undo: { t.contents = old; t.bounds = oldBounds })
            } else {
                // A box from a reopened file: PDFKit would lay new text out in page direction (sideways on turned pages)
                let turn = LineFitter.rotation(page.rotation), r = oldBounds.applying(turn.inverted())
                // text that the box had wrapped keeps its width
                let wraps = old.components(separatedBy: "\n").contains { ($0 as NSString).size(withAttributes: [.font: style.font]).width > r.width * 1.05 + 2 }
                let box = Annotate.textBox(text, topLeft: CGPoint(x: r.minX, y: r.maxY).applying(turn), on: page, font: style.font, color: style.color,
                                           width: wraps ? r.width - 2 * TextLineAnnotation.pad : nil)
                box.color = a.color
                box.userName = a.userName
                file.perform(String(localized: "Edit Text"), redo: { [unowned file] in let p = file.current(page); p.removeAnnotation(a); p.addAnnotation(box) },
                             undo: { [unowned file] in let p = file.current(page); p.removeAnnotation(box); p.addAnnotation(a) })
            }
        }
    }

    private func beginEditing(lineFit fit: LineFit, page: PDFPage) {
        lineSelection = nil
        updateOverlay()
        startEditor(InlineEditor(text: fit.text, font: fit.style.font, color: fit.style.color, background: fit.background, multiline: false),
                    rect: fit.cover, page: page) { [weak self] new in
            guard let self, let file = self.file, let new, new != fit.text else { return }
            if new.isEmpty {
                file.add(Annotate.cover(fit.cover, color: fit.background), to: page, name: String(localized: "Delete Text")); return
            }
            let (cover, box) = Annotate.lineEdit(fit, text: new)
            file.add([(page, cover), (page, box)], name: String(localized: "Edit Text"))
        }
    }

    private func beginEditing(note a: PDFAnnotation, on page: PDFPage) {
        let font = NSFont.systemFont(ofSize: 13)
        let turn = LineFitter.rotation(page.rotation), n = a.bounds.applying(turn.inverted())
        let rect = CGRect(x: n.maxX + 4, y: n.minY - 40, width: 180, height: 56).applying(turn)
        startEditor(InlineEditor(text: "", font: font, color: .black, background: NSColor(srgbRed: 1, green: 0.97, blue: 0.72, alpha: 1), multiline: true),
                    rect: rect, page: page) { [weak self] text in
            guard let text else { self?.file?.remove(a, from: page); return }
            if text.isEmpty { self?.file?.remove(a, from: page) } else { a.contents = text; self?.file?.notify(pages: false) }
        }
    }

    func startEditor(_ ed: InlineEditor, rect pageRect: CGRect, page: PDFPage, commit: @escaping (String?) -> Void) {
        commitEditor()
        let viewRect = convert(pageRect, from: page)
        ed.configure(frame: viewRect, scale: scaleFactor)
        ed.onFinish = { [weak self] text, apply in
            self?.editor?.removeFromSuperview(); self?.editor = nil; self?.editorPage = nil
            commit(apply ? text : nil)
            self?.workspace?.autoOCR?.kick()
            guard let writer = self?.writer else { self?.window?.makeFirstResponder(self); return }
            if !(self?.window?.firstResponder is WriteTextView) { writer.focus() }          // unless a click into the text ended it
        }
        addSubview(ed)
        editor = ed
        editorPage = page
        window?.makeFirstResponder(ed)
    }

    func commitEditor() { editor?.finish(apply: true) }

    // MARK: Overlay

    private func viewRect(_ r: CGRect, on page: PDFPage) -> CGRect { previewFrame(r, original: r, on: page) }

    /// Place of the preview picture: its margin scales with the object while resizing.
    private func previewFrame(_ r: CGRect, original o: CGRect, on page: PDFPage) -> CGRect {
        let v = convert(r, from: page), m = AnnotationSnapshot.margin * scaleFactor
        let from = convert(o, from: page)
        return v.insetBy(dx: -m * v.width / max(from.width, 0.1), dy: -m * v.height / max(from.height, 0.1))
    }

    /// Frame, handles and drag picture at their current places. Cheap: only moves layers.
    func updateOverlay() {
        let k = scaleFactor
        if displayMode == .singlePage || displayMode == .twoUp { writer?.place() }
        overlay.update {
            // 1. selection frame
            if let s = selected, s.page.document != nil {
                let r = (drag != nil ? liveRect : nil) ?? s.annotation.bounds
                overlay.setFrame(convert(r, from: s.page), handles: Annotate.isResizable(s.annotation) ? handles(for: r).map { convert($0, from: s.page) } : [])
            } else if let l = lineSelection {
                overlay.setFrame(convert(liveRect ?? l.fit.cover, from: l.page))
            } else { overlay.setFrame(nil) }
            if drag != nil, let page = dragPage {
                let box = page.bounds(for: .cropBox)
                func line(_ a: CGPoint, _ b: CGPoint) -> (CGPoint, CGPoint) { (convert(a, from: page), convert(b, from: page)) }
                overlay.setGuides([guides.x.map { line(CGPoint(x: $0, y: box.minY), CGPoint(x: $0, y: box.maxY)) },
                                   guides.y.map { line(CGPoint(x: box.minX, y: $0), CGPoint(x: box.maxX, y: $0)) }].compactMap { $0 })
            } else { overlay.setGuides([]) }
            // 2. fields to fill in
            var open: [CGRect] = [], done: [CGRect] = []
            if let ws = workspace, ws.tool == .fill {
                for page in visiblePages {
                    let id = ObjectIdentifier(page)
                    if fieldBoxes[id] == nil { fieldBoxes[id] = ws.forms.boxes(on: page) }
                    for f in fieldBoxes[id] ?? [] { let v = convert(f.rect, from: page); if f.filled { done.append(v) } else { open.append(v) } }
                }
            }
            overlay.setFields(open: open, filled: done)
            // 3. what is being dragged
            guard let drag, let page = dragPage, let ws = workspace else { return overlay.setShape(nil) }
            var onPage = CGAffineTransform.identity                        // page space -> view
            let o = convert(CGPoint.zero, from: page), x = convert(CGPoint(x: 1000, y: 0), from: page), y = convert(CGPoint(x: 0, y: 1000), from: page)
            onPage = CGAffineTransform(a: (x.x - o.x) / 1000, b: (x.y - o.y) / 1000, c: (y.x - o.x) / 1000, d: (y.y - o.y) / 1000, tx: o.x, ty: o.y)
            switch drag {
            case .move(_, let original, _), .resize(_, let original, _):
                if let r = liveRect {
                    let outline: Bool = if case .resize(let a, _, _) = drag { a.type != "Stamp" && !(a is TextLineAnnotation) } else { false }
                    overlay.setPreview(previewFrame(r, original: outline ? r : original, on: page))
                }
            case .line(let fit, _, _, let copy):
                if let r = liveRect {
                    overlay.setPreview(viewRect(r, on: page))
                    overlay.setCover(copy ? nil : convert(fit.cover, from: page), color: fit.background)
                }
            case .ink(let pts):
                guard pts.count > 1 else { return }
                overlay.setShape(Annotate.smoothPath(pts).cgPath.copy(using: &onPage), stroke: ws.color, width: ws.lineWidth * k)
            case .rect(let s, let c):
                let r = CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y))
                let v = convert(r, from: page)
                switch ws.tool {
                case .redact: overlay.setShape(CGPath(rect: v, transform: nil), fill: .black.withAlphaComponent(0.55))
                case .crop:
                    let path = CGMutablePath()
                    path.addRect(convert(page.bounds(for: .cropBox), from: page)); path.addRect(v)
                    overlay.setShape(path, stroke: .white, width: 1.5, fill: .black.withAlphaComponent(0.35), evenOdd: true)
                case .region:
                    overlay.setShape(CGPath(rect: v, transform: nil), stroke: .controlAccentColor, width: 1.5, fill: .controlAccentColor.withAlphaComponent(0.08), dash: [5, 3])
                case .shape:
                    guard hypot(r.width, r.height) > 1 else { return }
                    overlay.setShape(Annotate.outline(ws.shape, from: s, to: c, width: ws.lineWidth).copy(using: &onPage), stroke: ws.color,
                                     width: ws.lineWidth * k, fill: ws.shape == .arrow || ws.shape == .line ? nil : shapeFill(ws))
                default: overlay.setShape(nil)
                }
            }
        }
    }
}

/// Plain text editor laid over the page while text is being typed.
final class InlineEditor: NSTextView {
    var onFinish: ((String, Bool) -> Void)?
    private var multiline = false
    private var finished = false
    private var baseFont = NSFont.systemFont(ofSize: 12)

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
    }

    convenience init(text: String, font: NSFont, color: NSColor, background: NSColor?, multiline: Bool) {
        // Explicit text stack: an NSTextView created without one cannot hold text.
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 10_000, height: 10_000))
        storage.addLayoutManager(layout); layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        self.multiline = multiline
        self.baseFont = font
        isRichText = false
        string = text
        textColor = color
        drawsBackground = background != nil
        backgroundColor = background ?? .clear
        insertionPointColor = color
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        textContainer?.containerSize = CGSize(width: 10_000, height: 10_000)
        isHorizontallyResizable = true
        isVerticallyResizable = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        focusRingType = .none
        wantsLayer = true
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(frame: NSRect, scale: CGFloat) {
        self.frame = frame
        minSize = frame.size   // never shrink below the original line: the rest of it must stay covered while typing
        font = NSFont(descriptor: baseFont.fontDescriptor, size: baseFont.pointSize * scale) ?? baseFont
        selectAll(nil)
    }

    func finish(apply: Bool) {
        guard !finished else { return }
        finished = true
        onFinish?(string, apply)
    }

    override func didChangeText() {
        super.didChangeText()
        guard let lm = layoutManager, let tc = textContainer else { return }
        let used = lm.usedRect(for: tc)
        var f = frame
        f.size.width = max(f.width, used.width + 12)
        f.size.height = max(f.height, used.height)
        frame = f
    }

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if event.keyCode == 53 { finished = true; onFinish?(string, false); return }
        if isReturn && (!multiline || event.modifierFlags.contains(.command)) { finish(apply: true); return }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let r = super.resignFirstResponder()
        if r { DispatchQueue.main.async { [weak self] in self?.finish(apply: true) } }
        return r
    }
}
