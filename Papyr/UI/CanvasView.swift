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
    }
    private var drag: Drag?
    private var dragPage: PDFPage?
    private(set) var selected: (annotation: PDFAnnotation, page: PDFPage)?
    private var editor: InlineEditor?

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
        observeScrolling()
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

    @objc private func viewportChanged() { commitEditor() }

    func refresh() {
        documentView?.needsDisplay = true
        needsDisplay = true
    }

    func toolChanged() {
        commitEditor()
        workspace?.placingDate = false
        if workspace?.tool != .browse { select(nil) }
        window?.invalidateCursorRects(for: self)
    }

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        switch workspace?.tool ?? .browse {
        case .draw, .shape, .redact, .crop: addCursorRect(visibleRect, cursor: .crosshair)
        case .text: addCursorRect(visibleRect, cursor: .iBeam)
        default: break
        }
    }

    // MARK: Selection of annotations

    func select(_ item: (PDFAnnotation, PDFPage)?) {
        selected = item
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
        // Form fields work with every tool: PDFKit handles the click and keeps the keyboard focus in the field.
        if let page = page(for: viewPoint, nearest: false), page.annotation(at: convert(viewPoint, to: page))?.type == "Widget" {
            commitEditor()
            return super.mouseDown(with: event)
        }
        window?.makeFirstResponder(self)
        commitEditor()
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
        case .markup:
            super.mouseDown(with: event)       // PDFKit tracks the text selection; it returns on mouse up
            applyMarkup()
        case .text:
            textClick(at: p, on: page)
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
        }
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag, let page = dragPage, let ws = workspace, let file else { return super.mouseUp(with: event) }
        self.drag = nil
        switch drag {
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

    /// Region of a page as a bitmap on the pasteboard ("cut out" a part of the document).
    func copyRegion(_ rect: CGRect, from page: PDFPage) {
        let scale: CGFloat = 3
        guard let ctx = CGContext(data: nil, width: Int(rect.width * scale), height: Int(rect.height * scale), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: scale, y: scale)
        let box = page.bounds(for: .cropBox)
        ctx.translateBy(x: -(rect.minX - box.minX), y: -(rect.minY - box.minY))
        page.draw(with: .cropBox, to: ctx)
        guard let img = ctx.makeImage() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: img, size: rect.size)])
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117:                                                    // delete / forward delete
            if selected != nil { deleteSelection() } else { super.keyDown(with: event) }
        case 53: select(nil); workspace?.tool = .browse                  // escape
        default: super.keyDown(with: event)
        }
    }

    // MARK: Text tool

    private func textClick(at p: CGPoint, on page: PDFPage) {
        guard let ws = workspace else { return }
        // 1. an existing free-text box
        if let a = page.annotations.reversed().first(where: { $0.type == "FreeText" && $0.bounds.contains(p) }) {
            beginEditing(freeText: a, on: page); return
        }
        // 2. an existing line of page text
        if let sel = page.selectionForLine(at: p), let text = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let rect = sel.bounds(for: page)
            if rect.insetBy(dx: -2, dy: -2).contains(p) {
                var style = FontMatcher.style(of: sel) ?? FontMatcher.fallback
                if let f = ws.fontOverride { style.font = f }
                ws.detectedStyle = style
                let bg = PageSampler.backgroundColor(page: page, rect: rect)
                beginEditing(line: sel, text: text, rect: rect, style: style, background: bg, page: page)
                return
            }
        }
        // 3. new text, in the font of the nearest text
        var style = FontMatcher.style(near: p, on: page) ?? FontMatcher.fallback
        if let f = ws.fontOverride { style.font = f }
        ws.detectedStyle = style
        beginEditing(newAt: p, style: style, page: page)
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
        let style = TextStyle(font: a.font ?? FontMatcher.fallback.font, color: a.fontColor ?? .black)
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
            let new = CGRect(x: oldBounds.minX, y: oldBounds.maxY - size.height, width: max(size.width, oldBounds.width), height: size.height)
            file.perform(String(localized: "Edit Text"), redo: { a.contents = text; a.bounds = new },
                         undo: { a.contents = old; a.bounds = oldBounds })
        }
    }

    private func beginEditing(line: PDFSelection, text: String, rect: CGRect, style: TextStyle, background: NSColor, page: PDFPage) {
        startEditor(InlineEditor(text: text, font: style.font, color: style.color, background: background, multiline: false),
                    rect: rect, page: page) { [weak self] new in
            guard let self, let file = self.file, let new, new != text, !new.isEmpty else { return }
            let (cover, box) = Annotate.lineEdit(rect: rect, text: new, style: style, background: background)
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

    private func startEditor(_ ed: InlineEditor, rect pageRect: CGRect, page: PDFPage, commit: @escaping (String?) -> Void) {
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
