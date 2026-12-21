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
    private(set) var selected: (annotation: PDFAnnotation, page: PDFPage)?
    private var editor: InlineEditor?
    /// A line of page text picked with the Text tool (not yet an annotation): drag moves it, Return edits, Delete hides.
    private var lineSelection: (fit: LineFit, page: PDFPage)?
    private var dragCopies = false
    private var resizeStartSize: CGFloat = 0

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
        observeScrolling()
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
    }

    @objc private func viewportChanged() { commitEditor(); queueSharpen() }

    func refresh() {
        documentView?.needsDisplay = true
        needsDisplay = true
    }

    func toolChanged() {
        commitEditor()
        lineSelection = nil
        workspace?.placingDate = false
        if workspace?.tool != .browse { select(nil) }
        window?.invalidateCursorRects(for: self)
    }

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        switch workspace?.tool ?? .browse {
        case .draw, .shape, .redact, .crop, .region: addCursorRect(visibleRect, cursor: .crosshair)
        case .text: addCursorRect(visibleRect, cursor: .iBeam)
        default: break
        }
    }

    // MARK: Selection of annotations

    func select(_ item: (PDFAnnotation, PDFPage)?) {
        selected = item
        lineSelection = nil
        workspace?.hasSelectedAnnotation = item != nil
        refresh()
    }

    func deleteSelection() {
        guard let s = selected, let file else { return }
        file.remove(s.annotation, from: s.page)
        select(nil)
    }

    private func hit(_ p: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        let slack = 3 / max(scaleFactor, 0.1)
        return page.annotations.reversed().first { a in
            Annotate.isEditable(a) && a.contents != Role.cover && a.bounds.insetBy(dx: -slack, dy: -slack).contains(p)
        }
    }

    private func handles(for a: PDFAnnotation) -> [CGPoint] {
        let b = a.bounds
        return [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)]
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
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
            if !beginManipulating(at: p, on: page, onlyMarks: false) {
                select(nil)
                super.mouseDown(with: event)
            }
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
            if !beginManipulating(at: p, on: page, onlyMarks: true) {
                select(nil)
                drag = .rect(start: p, current: p)
            }
        case .shape, .crop:
            drag = .rect(start: p, current: p)
        case .region:
            // A press on the selected area (or its handles) moves/resizes it; anywhere else marks a new area.
            if let s = selected, s.page === page, s.annotation.bounds.insetBy(dx: -9 / scaleFactor, dy: -9 / scaleFactor).contains(p),
               beginManipulating(at: p, on: page, onlyMarks: false) { break }
            select(nil)
            drag = .rect(start: p, current: p)
        case .sign:
            if ws.placingDate { placeDate(at: p, on: page); return }
            if let item = ws.selectedSignature, let image = SignatureStore.shared.image(for: item) {
                place(Annotate.imageStamp(image, center: p, width: 170), on: page, name: String(localized: "Sign"))
            } else { ws.showSignatureSheet = true }
        case .image:
            pickImage(at: p, on: page)
        case .note:
            let a = Annotate.note(at: p, text: "")
            file.add(a, to: page, name: String(localized: "Add Note"))
            beginEditing(note: a, on: page)
        }
    }

    /// Starts moving/resizing the selected annotation or the one under the pointer. Returns false if there is none.
    private func beginManipulating(at p: CGPoint, on page: PDFPage, onlyMarks: Bool) -> Bool {
        if let s = selected, s.page === page, Annotate.isResizable(s.annotation), !onlyMarks || Annotate.isRedactionMark(s.annotation) {
            let reach = 9 / scaleFactor
            let hs = handles(for: s.annotation)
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

    override func mouseDragged(with event: NSEvent) {
        guard let drag, let page = dragPage else { return super.mouseDragged(with: event) }
        let p = convert(convert(event.locationInWindow, from: nil), to: page)
        switch drag {
        case .move(let a, let original, let start):
            a.bounds = original.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
        case .resize(let t as TextLineAnnotation, let original, let anchor):
            // text scales with the box (aspect kept), the corner opposite the handle stays put
            let w = max(abs(p.x - anchor.x), 12)
            t.setSize(max(resizeStartSize * w / max(original.width, 1), 3))
            let size = t.frame(for: t.contents ?? "", baseline: .zero).size
            t.bounds = CGRect(x: p.x >= anchor.x ? anchor.x : anchor.x - size.width, y: p.y >= anchor.y ? anchor.y : anchor.y - size.height,
                              width: size.width, height: size.height)
        case .resize(let a, let original, let anchor):
            var w = abs(p.x - anchor.x), h = abs(p.y - anchor.y)
            if a.type == "Stamp" {
                let aspect = original.width / max(original.height, 1)
                w = max(w, 12); h = w / aspect
            } else { w = max(w, 8); h = max(h, 8) }
            let x = p.x >= anchor.x ? anchor.x : anchor.x - w
            let y = p.y >= anchor.y ? anchor.y : anchor.y - h
            a.bounds = CGRect(x: x, y: y, width: w, height: h)
        case .ink(var pts):
            if let last = pts.last, hypot(p.x - last.x, p.y - last.y) < 1.2 / scaleFactor { return }
            pts.append(p); self.drag = .ink(pts)
        case .rect(let start, _):
            self.drag = .rect(start: start, current: p)
        case .line(let fit, let start, _, let copy):
            self.drag = .line(fit, start: start, current: p, copy: copy)
        }
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag, let page = dragPage, let ws = workspace, let file else { return super.mouseUp(with: event) }
        self.drag = nil
        switch drag {
        case .resize(let t as TextLineAnnotation, let original, _):
            let new = t.bounds, newSize = t.drawFont.pointSize, oldSize = resizeStartSize
            if new == original && newSize == oldSize { select((t, page)); break }   // click on a handle without dragging
            file.perform(String(localized: "Resize Text"), redo: { t.setSize(newSize); t.bounds = new },
                         undo: { t.setSize(oldSize); t.bounds = original })
            select((t, page))
        case .move(let t as TextLineAnnotation, let original, _) where dragCopies:
            let copy = t.duplicate()
            copy.bounds = t.bounds
            t.bounds = original
            if copy.bounds != original { file.add(copy, to: page, name: String(localized: "Duplicate Text")); select((copy, page)) }
        case .move(let s as ImageStampAnnotation, let original, _) where dragCopies && s.image != nil && ws.tool == .region:
            let copy = ImageStampAnnotation(image: s.image!, bounds: s.bounds)
            s.bounds = original
            if copy.bounds != original { file.add(copy, to: page, name: String(localized: "Duplicate")); select((copy, page)) }
            else { select((s, page)) }
        case .move(let a, let original, _), .resize(let a, let original, _):
            let new = a.bounds
            a.bounds = original
            file.move(a, from: original, to: new)
            select((a, page))
        case .ink(let pts):
            if let a = Annotate.ink(points: pts, color: ws.color, width: ws.lineWidth) { file.add(a, to: page, name: String(localized: "Draw")) }
        case .rect(let s, let c):
            let r = CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y))
            finishRect(r, start: s, end: c, on: page)
        case .line(let fit, let s, let c, let copy):
            if hypot(c.x - s.x, c.y - s.y) > 2 / max(scaleFactor, 0.1) {
                placeLine(fit, on: page, offset: CGVector(dx: c.x - s.x, dy: c.y - s.y), copy: copy)
            }
        }
        refresh()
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
        let h = Annotate.measure(text, font: style.font, width: nil).height
        let box = Annotate.textBox(text, origin: CGPoint(x: p.x, y: p.y - h), font: style.font, color: style.color)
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

    // MARK: Placing images and signatures

    func place(_ stamp: ImageStampAnnotation, on page: PDFPage, name: String) {
        file?.add(stamp, to: page, name: name)
        workspace?.tool = .browse
        select((stamp, page))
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
        let width = min(CGFloat(cg.width), box.width * 0.5)
        place(Annotate.imageStamp(cg, center: center, width: max(width, 40)), on: target, name: String(localized: "Add Image"))
    }

    @objc func paste(_ sender: Any?) {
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
        switch event.keyCode {
        case 51, 117:                                                    // delete / forward delete
            if let l = lineSelection {
                file?.add(Annotate.cover(l.fit.cover, color: l.fit.background), to: l.page, name: String(localized: "Delete Text"))
                lineSelection = nil; refresh()
            } else if selected != nil { deleteSelection() } else { super.keyDown(with: event) }
        case 36, 76:                                                     // return: edit the picked text
            if let l = lineSelection { beginEditing(lineFit: l.fit, page: l.page) }
            else if let s = selected, s.annotation.type == "FreeText" { beginEditing(freeText: s.annotation, on: s.page) }
            else { super.keyDown(with: event) }
        case 53: lineSelection = nil; select(nil); workspace?.tool = .browse    // escape
        case let k where arrows[k] != nil:                               // arrows nudge (shift: 10 pt)
            let d = arrows[k]!
            if let l = lineSelection { placeLine(l.fit, on: l.page, offset: d, copy: false) }
            else if let s = selected { file?.move(s.annotation, from: s.annotation.bounds, to: s.annotation.bounds.offsetBy(dx: d.dx, dy: d.dy)); refresh() }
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
        // 2. a line of page text
        if let whole = page.selectionForLine(at: p), whole.bounds(for: page).insetBy(dx: -2, dy: -2).contains(p) {
            let sel = LineFitter.segment(whole, on: page, near: p)
            if sel.bounds(for: page).insetBy(dx: -3, dy: -3).contains(p), let fit = LineFitter.fit(sel, on: page) {
                ws.fontOverride = nil; ws.colorOverride = nil   // overrides belong to one line, not the next
                ws.detectedStyle = fit.style
                lineSelection = (fit, page)
                if event.clickCount >= 2 { beginEditing(lineFit: fit, page: page); return }
                drag = .line(fit, start: p, current: p, copy: dragCopies)
                refresh()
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
        let rect = CGRect(x: p.x, y: p.y - size.height, width: max(size.width, 60), height: size.height)
        startEditor(InlineEditor(text: "", font: style.font, color: style.color, background: nil, multiline: true),
                    rect: rect, page: page) { [weak self] text in
            guard let self, let text, !text.isEmpty, let file = self.file else { return }
            let box = Annotate.textBox(text, origin: CGPoint(x: rect.minX, y: p.y - Annotate.measure(text, font: style.font, width: nil).height),
                                       font: style.font, color: style.color)
            file.add(box, to: page, name: String(localized: "Add Text"))
        }
    }

    private func beginEditing(freeText a: PDFAnnotation, on page: PDFPage) {
        let style = TextStyle(font: (a as? TextLineAnnotation)?.drawFont ?? a.font ?? FontMatcher.fallback.font, color: a.fontColor ?? .black)
        workspace?.detectedStyle = style
        let old = a.contents ?? "", oldBounds = a.bounds
        a.shouldDisplay = false
        startEditor(InlineEditor(text: old, font: style.font, color: style.color, background: nil, multiline: true),
                    rect: a.bounds, page: page) { [weak self] text in
            a.shouldDisplay = true
            guard let self, let text, let file = self.file else { self?.refresh(); return }
            if text.isEmpty { file.remove(a, from: page); return }
            guard text != old else { self.refresh(); return }
            let size = Annotate.measure(text, font: style.font, width: nil)
            var new = CGRect(x: oldBounds.minX, y: oldBounds.maxY - size.height, width: max(size.width, oldBounds.width), height: size.height)
            if let t = a as? TextLineAnnotation { new = t.frame(for: text, baseline: t.baseline) }
            file.perform(String(localized: "Edit Text"), redo: { a.contents = text; a.bounds = new },
                         undo: { a.contents = old; a.bounds = oldBounds })
        }
    }

    private func beginEditing(lineFit fit: LineFit, page: PDFPage) {
        lineSelection = nil
        refresh()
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
        let rect = CGRect(x: a.bounds.maxX + 4, y: a.bounds.minY - 40, width: 180, height: 56)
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
            self?.editor?.removeFromSuperview(); self?.editor = nil
            commit(apply ? text : nil)
            self?.window?.makeFirstResponder(self)
        }
        addSubview(ed)
        editor = ed
        window?.makeFirstResponder(ed)
    }

    func commitEditor() { editor?.finish(apply: true) }

    // MARK: Drawing overlays

    override func draw(_ page: PDFPage, to context: CGContext) {
        super.draw(page, to: context)
        if let ws = workspace, ws.tool == .fill { ws.forms.draw(page, in: context, scale: scaleFactor) }
        let k = 1 / max(scaleFactor, 0.01)
        context.saveGState()
        if let s = selected, s.page === page {
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(1.5 * k)
            context.stroke(s.annotation.bounds.insetBy(dx: -1 * k, dy: -1 * k))
            if Annotate.isResizable(s.annotation) {
                for h in handles(for: s.annotation) {
                    let r = CGRect(x: h.x - 4 * k, y: h.y - 4 * k, width: 8 * k, height: 8 * k)
                    context.setFillColor(NSColor.white.cgColor); context.fill(r)
                    context.setStrokeColor(NSColor.controlAccentColor.cgColor); context.stroke(r)
                }
            }
        }
        if let l = lineSelection, l.page === page {
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(1.5 * k)
            context.stroke(l.fit.cover.insetBy(dx: -1 * k, dy: -1 * k))
        }
        if dragPage === page, let drag, case .line(let fit, let s, let c, let copy) = drag, hypot(c.x - s.x, c.y - s.y) > 0 {
            if !copy { context.setFillColor(fit.background.cgColor); context.fill(fit.cover) }
            if let run = GlyphRun(fit.text, font: fit.font(for: fit.text) as CTFont, color: fit.style.color, kern: fit.kern) {
                context.saveGState()
                context.translateBy(x: fit.origin.x + c.x - s.x, y: fit.origin.y + c.y - s.y)
                context.concatenate(LineFitter.rotation(fit.angle))
                run.draw(in: context, at: .zero)
                context.restoreGState()
            }
        }
        if dragPage === page, let drag, let ws = workspace {
            switch drag {
            case .ink(let pts) where pts.count > 1:
                context.setStrokeColor(ws.color.cgColor); context.setLineWidth(ws.lineWidth)
                context.setLineCap(.round); context.setLineJoin(.round)
                context.addPath(Annotate.smoothPath(pts).cgPath); context.strokePath()
            case .rect(let s, let c):
                let r = CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y))
                switch ws.tool {
                case .redact:
                    context.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor); context.fill(r)
                case .crop:
                    context.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
                    let box = page.bounds(for: .cropBox)
                    context.fill(box)
                    context.setBlendMode(.clear); context.fill(r); context.setBlendMode(.normal)
                    context.setStrokeColor(NSColor.white.cgColor); context.setLineWidth(1.5 * k); context.stroke(r)
                case .region:
                    context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor); context.fill(r)
                    context.setStrokeColor(NSColor.controlAccentColor.cgColor); context.setLineWidth(1.5 * k)
                    context.setLineDash(phase: 0, lengths: [5 * k, 3 * k]); context.stroke(r)
                default:
                    let a = Annotate.shape(ws.shape, from: s, to: c, color: ws.color, width: ws.lineWidth, fill: shapeFill(ws))
                    a.draw(with: .cropBox, in: context)
                }
            default: break
            }
        }
        context.restoreGState()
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
