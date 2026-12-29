import AppKit
import PDFKit

@objc private protocol DocumentMaker {
    @objc(makeDocumentWithContentsOfURL:ofType:error:) func make(_ url: URL, ofType: String) throws -> NSDocument
}

/// Writing in a new document: pagination, draft, and the Write tool on a real canvas (offscreen window).
@MainActor
enum SelfTestComposer {
    static func run(_ check: @escaping (Bool, String) -> Void) async {
        let long = NSAttributedString(string: String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 600),
                                      attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let doc = TextPaginator.document(from: long)
        check(doc.pageCount > 1, "paginator: long text spans several pages (\(doc.pageCount))")
        check(doc.string?.contains("quick brown fox") == true, "paginator: text is extractable")
        check(TextPaginator.document(from: NSAttributedString()).pageCount == 1, "paginator: empty text gives one blank page")

        let image = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }
        let attachment = NSTextAttachment()
        attachment.image = image
        let mixed = NSMutableAttributedString(string: "Before image\n")
        mixed.append(NSAttributedString(attachment: attachment))
        mixed.append(NSAttributedString(string: "\nAfter image"))
        check(TextPaginator.document(from: mixed).pageCount >= 1, "paginator: image attachment yields a page")

        let big = NSAttributedString(string: String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ", count: 10800),
                                     attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let start = Date()
        let bigDoc = TextPaginator.document(from: big)
        let seconds = Date().timeIntervalSince(start)
        check(bigDoc.pageCount >= 150 && seconds < 3, "paginator: \(bigDoc.pageCount) pages in \(String(format: "%.2f", seconds)) s")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-draft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let draft = ComposerDraft(folder: folder)
        check(draft.load() == nil, "draft: nothing stored initially")
        let rich = NSMutableAttributedString(string: "Draft text ", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        rich.append(NSAttributedString(string: "bold", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)]))
        draft.save(rich)
        let loaded = draft.load()
        check(loaded?.string == "Draft text bold", "draft: text round trip")
        check((loaded?.attribute(.font, at: 11, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true, "draft: formatting round trip")
        draft.clear()
        check(draft.load() == nil, "draft: cleared")

        await writing(check)
        await pictures(check)
        await guides(check)
        await dropping(check)
        await twoDocuments(check)
        await undoAcrossPages(check)
        await fixing(check)
        await redacting(check)
        await opening(check)
        await drafts(check)
        await speed(check)
    }

    // MARK: Write tool

    private typealias Rig = SelfTestMouse.Rig
    private static let sentence = "The quick brown fox jumps over the lazy dog while the anvil waits by the lake. "
    private static func plain(_ s: String) -> NSAttributedString { NSAttributedString(string: s, attributes: WriteTextView.plain) }
    private static func spin() { RunLoop.main.run(until: Date()) }
    private static func rest(_ ms: Int = 60) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private static func rig(_ text: String = "", draft: ComposerDraft? = nil) -> (Rig, TextBody) {
        let file = PDFFile()
        let body = TextBody(file, paper: .named("A4") ?? SizeMatch.defaultPaper, draft: draft)
        let r = Rig(file)
        if !text.isEmpty { r.gesture { body.setText(plain(text)) } }
        return (r, body)
    }

    private static func type(_ s: String, _ r: Rig, _ body: TextBody) {
        body.view.insertText(s, replacementRange: body.view.selectedRange())
    }

    /// How often `needle` stands in the document, also across line ends.
    private static func count(_ needle: String, in doc: PDFDocument) -> Int { (doc.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").components(separatedBy: needle).count - 1 }

    private static var picture: NSImage {
        NSImage(size: NSSize(width: 200, height: 120), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
    }

    private static func writing(_ check: (Bool, String) -> Void) async {
        let (r, body) = rig()
        check(r.ws.tool == .write && r.ws.hasBody && body.writing, "write: a new document starts in the Write tool")
        check(!r.file.isDirty && r.file.suggestedName == nil, "write: an empty new document has nothing to save")
        check(r.window.firstResponder === body.view, "write: insertion point on page 1")
        for i in 0..<60 { r.gesture { type("Paragraph \(i). " + String(repeating: sentence, count: 4) + "\n", r, body) } }
        await rest()
        let grown = r.file.pdf.pageCount
        check(grown > 3 && body.pages.count == grown, "write: typing adds pages (\(grown))")
        check(r.file.isDirty && r.file.suggestedName == "Paragraph 0. The quick brown", "write: text counts as a change, name from the first words (\(r.file.suggestedName ?? "-"))")
        check(r.file.pdf.string?.contains("quick") != true, "write: pages are drawn later, not per key")

        // the text view shows every character where the finished page has it
        let shown = body.pages.map { body.view(for: $0) }.compactMap { $0.flatMap(picture(of:)) }
        check(shown.count == grown, "write: one text view per page")
        r.ws.tool = .browse
        check(!body.writing && !(r.page is VeiledPage), "write: leaving shows the finished pages")
        func high(_ p: PDFPage) -> CGFloat { p.bounds(for: .mediaBox).height }
        var worst: CGFloat = 0, same = 0
        for (i, s) in shown.enumerated() {
            guard let a = s.page(at: 0), let b = r.file.pdf.page(at: i) else { continue }
            if a.string == b.string { same += 1 }
            for c in stride(from: 0, to: min(a.numberOfCharacters, b.numberOfCharacters), by: 37) {
                let p = a.characterBounds(at: c), q = b.characterBounds(at: c)
                worst = max(worst, abs(p.minY - q.minY), abs(p.minX - q.minX))
            }
        }
        check(same == grown && worst <= 0.5, "write: same text at the same place in both modes (\(same)/\(grown) pages, off by \(worst) pt)")
        let kept = r.file.pdf.page(at: 1)
        r.ws.tool = .write
        check(r.file.pdf.page(at: 1) === kept && r.file.pdf.page(at: 1) is VeiledPage, "write: coming back keeps the pages")
        body.view.setSelectedRange(NSRange(location: body.storage.length, length: 0))
        r.gesture { type("The end.", r, body) }
        r.ws.tool = .browse
        check(r.file.pdf.page(at: 1) === kept && count("The end.", in: r.file.pdf) == 1, "write: only the changed page is drawn again")

        // one page at a time: the shown page follows the insertion point
        r.ws.tool = .write
        r.canvas.displayMode = .singlePage
        body.view.setSelectedRange(NSRange(location: 0, length: 0)); body.focus()
        await rest()
        r.gesture { body.view.setSelectedRange(NSRange(location: body.storage.length, length: 0)); type(String(repeating: sentence, count: 90), r, body) }
        await rest()
        let last = body.pages.last
        check(r.canvas.currentPage === last && r.window.firstResponder === last.flatMap { body.view(for: $0) }, "write: single page view follows the text to another page (\(body.pages.count) pages, on \(r.canvas.currentPage.map { r.file.pdf.index(for: $0) } ?? -1), \(r.window.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "-") \(body.pages.firstIndex { body.view(for: $0) === r.window.firstResponder } ?? -1))")
        r.canvas.displayMode = .singlePageContinuous
        r.undo()

        // the workspace follows, and the line being written stays above the palette
        r.ws.tool = .write
        body.view.setSelectedRange(NSRange(location: body.storage.length, length: 0))
        body.toggle(.bold, on: true)
        check(r.ws.dirty && r.ws.canUndo && r.ws.writeStyle.has(.bold), "write: bar, undo and Save follow the text")
        r.window.setContentSize(NSSize(width: 720, height: 500))
        r.canvas.layoutSubtreeIfNeeded()
        for at in [body.storage.length, 0, body.storage.length / 2] {
            body.view.setSelectedRange(NSRange(location: at, length: 0))
            body.focus()
            (r.window.firstResponder as? NSTextView)?.scrollRangeToVisible(NSRange(location: at, length: 0))
            let c = body.caretPoint, y = r.canvas.convert(c.point, from: c.page).y
            check(y > 100 && y < 500, "write: line at \(at) is in view and above the palette (\(Int(y)) pt from below)")
        }
        r.window.setContentSize(NSSize(width: 720, height: 920))
        r.ws.tool = .browse

        // search and highlight on written text
        r.ws.searchText = "Paragraph 7."
        r.ws.runSearch()
        check(r.ws.matches.count == 1, "write: search finds written text (\(r.ws.matches.count))")
        if let hit = r.ws.matches.first, let page = hit.pages.first {
            r.gesture { r.file.add(Annotate.markup(.highlight, selection: hit, color: .yellow), name: "Highlight") }
            check(page.annotations.contains { $0.type == "Highlight" }, "write: written text can be highlighted")
        }
        r.ws.tool = .write
        body.view.setSelectedRange(NSRange(location: 0, length: 0))
        r.gesture { type("New start. ", r, body) }
        r.ws.runSearch()
        check(r.ws.matches.count == 1 && count("New start.", in: r.file.pdf) == 1, "write: search while writing sees the present text")
        check(r.file.pdf.page(at: 0)?.annotations.contains { $0.type == "Highlight" } == true, "write: a highlight stays through a page exchange")

        // zoom: the text view lies on its page
        for zoom in [0.6, 1.0, 2.3] {
            r.canvas.scaleFactor = zoom
            r.canvas.layoutDocumentView(); r.canvas.layoutSubtreeIfNeeded()
            let off = body.pages.map { page -> CGFloat in
                guard let v = body.view(for: page) else { return 99 }
                let q = CGPoint(x: 300, y: 200), at = r.canvas.convert(v.convert(CGPoint(x: q.x, y: high(page) - q.y), to: r.canvas), to: page)
                return max(abs(at.x - q.x), abs(at.y - q.y))
            }.max() ?? 99
            check(off < 0.5 / zoom, "write: text lies on the page at \(Int(zoom * 100)) % (off by \(off) pt)")
        }
        r.canvas.scaleFactor = 1

        // shrink again
        r.gesture { body.setText(plain("Short")) }
        await rest()
        r.ws.tool = .browse
        check(r.file.pdf.pageCount == 1 && r.file.pdf.string?.contains("Short") == true, "write: deleting text drops the pages (\(r.file.pdf.pageCount))")

        // Text tool and double-click lead into the text
        r.ws.tool = .text
        r.mouse(at: CGPoint(x: 62, y: 780))
        check(r.ws.tool == .write && r.editor == nil, "write: Text tool on written text opens Write (\(r.ws.tool))")
        r.ws.tool = .browse
        r.mouse(at: CGPoint(x: 62, y: 780), clicks: 2)
        check(r.ws.tool == .write, "write: double-click on written text opens Write")
        check(NSLocationInRange(body.view.selectedRange().location, NSRange(location: 0, length: 5)), "write: insertion point where clicked")
        r.window.close()
    }

    private static func pictures(_ check: (Bool, String) -> Void) async {
        let (r, body) = rig(String(repeating: sentence, count: 30))
        let before = body.view.layoutManager!.usedRect(for: body.view.textContainer!).height
        r.gesture { r.canvas.placeImage(picture, at: CGPoint(x: 300, y: 700), on: r.page) }
        guard let a = r.annotations.first else { return check(false, "picture: placed while writing") }
        check(r.ws.tool == .write && a.wrapsText && r.canvas.selected?.annotation === a, "picture: placed and selected, still writing")
        body.settle()
        let around = body.view.layoutManager!.usedRect(for: body.view.textContainer!).height
        check(around > before, "picture: text makes room (\(Int(before)) -> \(Int(around)) pt)")

        func top(_ p: CGPoint) -> NSView? { r.canvas.hitTest(r.canvas.convert(r.canvas.convert(p, from: r.page), to: r.canvas.superview)) }
        let mid = CGPoint(x: a.bounds.midX, y: a.bounds.midY)
        check(top(mid) === r.canvas, "picture: a click on it goes to the picture")
        check(top(CGPoint(x: 70, y: 780)) is WriteTextView, "picture: a click beside it goes to the text")

        let b0 = a.bounds
        r.gesture { r.mouse(at: mid, drag: CGVector(dx: -90, dy: -60)) }
        guard let moved = r.annotations.first else { return check(false, "picture: still there") }
        check(abs(moved.bounds.minX - b0.minX + 90) < 0.6 && abs(moved.bounds.minY - b0.minY + 60) < 0.6, "picture: dragged with the mouse \(b0) -> \(moved.bounds)")
        let corner = CGPoint(x: moved.bounds.maxX, y: moved.bounds.minY)
        r.gesture { r.mouse(at: corner, drag: CGVector(dx: 40, dy: -24)) }
        let sized = r.annotations.first?.bounds ?? .zero
        check(sized.width > b0.width + 20, "picture: resized by its corner (\(Int(b0.width)) -> \(Int(sized.width)))")

        // no line of text under the picture
        r.ws.tool = .browse
        func covered() -> Bool {
            let s = r.annotations.first?.bounds ?? .zero
            return (0..<r.page.numberOfCharacters).contains { let c = r.page.characterBounds(at: $0); return c.width > 0.5 && c.intersects(s.insetBy(dx: 2, dy: 2)) }
        }
        check(!covered(), "picture: finished text avoids it")

        // undo after the mode change: size, place, picture, then the text
        r.undo(); check(abs((r.annotations.first?.bounds.width ?? 0) - b0.width) < 0.6 && !covered(), "picture: undo of the resize outside Write")
        r.undo(); check(abs((r.annotations.first?.bounds.minX ?? 0) - b0.minX) < 0.6, "picture: undo of the move")
        r.undo(); check(r.annotations.isEmpty, "picture: undo of placing it")
        r.redo(); r.redo(); r.redo()
        check(r.annotations.count == 1 && abs((r.annotations.first?.bounds.width ?? 0) - sized.width) < 0.6 && !covered(), "picture: redo brings all back")
        for _ in 0..<4 { r.undo() }
        check(body.storage.length == 0 && r.page.string?.contains("quick") != true && !r.file.isDirty, "picture: undo of the text empties the page")
        for _ in 0..<4 { r.redo() }
        check(count("quick brown", in: r.file.pdf) == 30, "picture: redo of the text fills it (\(count("quick brown", in: r.file.pdf)))")

        // output in the middle of writing
        r.ws.tool = .write
        body.view.setSelectedRange(NSRange(location: 0, length: 0))
        r.gesture { type("Fresh words. ", r, body) }
        for (name, doc) in [("save", (try? r.file.saveData()).flatMap(PDFDocument.init)), ("copy", (try? r.file.detachedCopy())?.pdf)] {
            guard let doc else { check(false, "picture: \(name) while writing"); continue }
            check(count("Fresh words.", in: doc) == 1 && doc.page(at: 0)?.annotations.count == 1, "picture: \(name) while writing has text and picture once")
            check(teal(doc.page(at: 0)!) > 2000, "picture: \(name) shows the picture")
        }
        check(body.writing && r.page is VeiledPage, "picture: still writing afterwards")
        shoot(r, body)
        r.window.close()
    }

    /// Alignment guides while a picture is moved or resized, with the Write tool.
    private static func guides(_ check: (Bool, String) -> Void) async {
        let (r, body) = rig(String(repeating: sentence, count: 10))
        r.gesture { r.canvas.placeImage(picture, at: CGPoint(x: 300, y: 300), on: r.page) }
        guard let a = r.annotations.first else { return check(false, "guides: picture placed") }
        let page = r.page.bounds(for: .cropBox), b0 = a.bounds
        func grab() -> CGPoint { let p = CGPoint(x: a.bounds.midX + 7, y: a.bounds.midY + 5); r.press(at: p); return p }
        func carry(_ dx: CGFloat, _ dy: CGFloat, flags: NSEvent.ModifierFlags = []) -> Int {
            let p = grab(), end = CGPoint(x: p.x + dx, y: p.y + dy)
            r.dragTo(CGPoint(x: p.x + dx / 2, y: p.y + dy / 2), flags: flags); r.dragTo(end, flags: flags)
            let n = r.canvas.guidesShown
            r.release(at: end)
            return n
        }
        var shown = 0
        r.gesture { shown = carry(page.midX - b0.midX + 3, 41) }
        check(abs(a.bounds.midX - page.midX) < 0.01 && abs(a.bounds.minY - b0.minY - 41) < 0.6 && shown == 1, "guides: catches on the middle of the page (\(a.bounds.midX), \(shown) shown)")
        check(r.canvas.guidesShown == 0, "guides: gone after the drop")
        r.undo()
        check(a.bounds == b0, "guides: one undo step")
        r.gesture { shown = carry(TextBody.margin - b0.minX - 4, 41) }
        check(abs(a.bounds.minX - TextBody.margin) < 0.01 && shown == 1, "guides: catches on the text margin (\(a.bounds.minX))")
        r.undo()
        r.gesture { shown = carry(page.midX - b0.midX + 3, 41, flags: .command) }
        check(abs(a.bounds.midX - page.midX - 3) < 0.6 && shown == 0, "guides: Command moves freely (\(a.bounds.midX - page.midX))")
        r.undo()
        r.gesture { shown = carry(-60, 41) }
        check(abs(a.bounds.minX - b0.minX + 60) < 0.6 && shown == 0, "guides: nothing near, nothing caught")
        r.undo()

        // its corner, with the proportions kept
        let right = page.maxX - TextBody.margin
        r.canvas.select((a, r.page))
        r.gesture {
            let c = CGPoint(x: a.bounds.maxX, y: a.bounds.maxY), to = CGPoint(x: right - 3, y: c.y + 40)
            r.press(at: c); r.dragTo(to); shown = r.canvas.guidesShown; r.release(at: to)
        }
        check(abs(a.bounds.maxX - right) < 0.05 && abs(a.bounds.width / a.bounds.height - b0.width / b0.height) < 0.01 && shown == 1, "guides: a corner catches on the text margin (\(a.bounds))")
        r.undo()

        // another picture
        r.gesture { r.canvas.placeImage(picture, at: CGPoint(x: 200, y: 600), on: r.page) }
        guard let other = r.annotations.last, other !== a else { return check(false, "guides: second picture") }
        r.canvas.select(nil)
        r.gesture { shown = carry(other.bounds.minX - b0.minX + 2, 41) }
        check(abs(a.bounds.minX - other.bounds.minX) < 0.01 && shown == 1, "guides: catches on the edge of another picture")
        r.gesture { let p = grab(); r.dragTo(CGPoint(x: p.x + 1, y: p.y + 30)); r.key(53, "\u{1b}"); r.release(at: p) }
        check(r.canvas.guidesShown == 0 && !r.canvas.isDragging, "guides: Escape takes them away")
        r.gesture { r.canvas.deleteSelection() }
        check(r.annotations.count == 1 && r.window.firstResponder === body.view, "picture: Delete removes the selected one, typing goes on")
        r.undo()
        check(r.annotations.count == 2, "picture: undo of Delete")

        for i in 0..<500 { r.page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 10 + i, y: 20 + i, width: 9, height: 9), forType: .square, withProperties: nil)) }
        let t = Date()
        var many = AlignmentGuides(on: r.page, without: a, margin: TextBody.margin)
        let made = Date().timeIntervalSince(t) * 1000, t2 = Date()
        for i in 0..<100 { _ = many.snap(b0.offsetBy(dx: CGFloat(i), dy: 0), reach: 5) }
        let each = Date().timeIntervalSince(t2) * 10
        check(made < 20 && each < 1, "guides: 500 objects: \(String(format: "%.1f", made)) ms once, \(String(format: "%.3f", each)) ms per event")
        r.window.close()
    }

    /// A drag from another app.
    private final class Drop: NSObject, @MainActor NSDraggingInfo {
        let draggingPasteboard: NSPasteboard, draggingLocation: NSPoint
        weak var draggingDestinationWindow: NSWindow?
        @MainActor init(_ pb: NSPasteboard, at p: NSPoint, in window: NSWindow) { draggingPasteboard = pb; draggingLocation = p; draggingDestinationWindow = window; super.init() }
        var draggingSourceOperationMask: NSDragOperation { .copy }
        var draggedImageLocation: NSPoint { draggingLocation }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func resetSpringLoading() {}
    }

    /// Pictures and files dropped on the text or pasted into it (own pasteboard, the user's stays as it is).
    private static func dropping(_ check: (Bool, String) -> Void) async {
        let (r, body) = rig(String(repeating: sentence, count: 10))
        let pb = NSPasteboard(name: NSPasteboard.Name("papyr-selftest-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        guard let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return check(false, "drop: picture") }
        func fill(_ items: [(NSPasteboard.PasteboardType, Data)]) { pb.clearContents(); pb.declareTypes(items.map(\.0), owner: nil); for (t, d) in items { pb.setData(d, forType: t) } }
        let address = Data("https://example.com/a.png".utf8), words = Data("Plain words".utf8), length = body.storage.length

        fill([(.tiff, tiff)]); check(WriteTextView.picture(on: pb) != nil, "paste: a picture")
        fill([(.tiff, tiff), (.string, address)]); check(WriteTextView.picture(on: pb) != nil, "paste: a picture with its address")
        fill([(.tiff, tiff), (.string, words)]); check(WriteTextView.picture(on: pb) == nil, "paste: text that comes with a picture stays text")
        fill([(.string, address)]); check(WriteTextView.picture(on: pb) == nil, "paste: an address alone is text")
        fill([(.tiff, tiff), (.string, address)])
        r.gesture { check(body.view.placePicture(from: pb), "paste: placed") }
        check(r.annotations.count == 1 && r.annotations.first?.wrapsText == true && r.canvas.selected != nil && body.storage.length == length, "paste: a picture is placed on the page and selected")
        r.undo()

        let at = CGPoint(x: 250, y: 400), view = body.view
        func drop() -> Bool {
            let d = Drop(pb, at: r.canvas.convert(r.canvas.convert(at, from: r.page), to: nil), in: r.window)
            return view.draggingEntered(d) == .copy && view.draggingUpdated(d) == .copy && view.prepareForDragOperation(d) && view.performDragOperation(d)
        }
        r.gesture { check(drop(), "drop: a picture with its address is taken") }
        let b = r.annotations.first?.bounds ?? .zero
        check(r.annotations.count == 1 && abs(b.midX - at.x) < 1 && abs(b.midY - at.y) < 1 && body.storage.length == length, "drop: it lies where it was dropped (\(b.midX), \(b.midY))")
        r.undo()

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-drop-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try? png.write(to: file)
        fill([(.fileURL, Data(file.absoluteString.utf8)), (.string, Data(file.lastPathComponent.utf8))])
        r.file.history.beginUndoGrouping()
        let taken = drop()
        for _ in 0..<40 where r.annotations.isEmpty { await rest(50) }
        r.file.history.endUndoGrouping()
        check(taken && r.annotations.count == 1 && body.storage.length == length, "drop: a picture file is placed, its name is not typed")
        r.window.close()
    }

    private static func twoDocuments(_ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-two-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = ComposerDraft.claim(in: folder), two = ComposerDraft.claim(in: folder)
        let (a, first) = rig("First letter", draft: one), (b, second) = rig(draft: two)
        check(second.storage.length == 0 && !b.file.isDirty && !b.file.history.canUndo && b.ws.tool == .write, "two: the second starts empty")
        b.gesture { type("Second letter", b, second) }
        a.gesture { a.canvas.placeImage(picture, at: CGPoint(x: 300, y: 500), on: a.page) }
        first.saveDraft(); second.saveDraft()
        check(one.load()?.string == "First letter" && two.load()?.string == "Second letter" && two.loadObjects()?.page(at: 0)?.annotations.isEmpty != false, "two: each has its own draft")
        b.undo()
        check(second.storage.length == 0 && !b.file.isDirty && first.storage.string == "First letter" && a.annotations.count == 1 && a.file.isDirty, "two: undo stays in its document")
        one.release(); two.release()
        a.window.close(); b.window.close()
    }

    /// What a view draws, as a PDF page of its size (`dataWithPDF` rounds to pixels).
    private static func picture(of view: NSView) -> PDFDocument? {
        let out = NSMutableData()
        var box = view.bounds
        guard let to = CGDataConsumer(data: out as CFMutableData), let cg = CGContext(consumer: to, mediaBox: &box, nil) else { return nil }
        cg.beginPDFPage(nil)
        view.displayIgnoringOpacity(box, in: NSGraphicsContext(cgContext: cg, flipped: false))
        cg.endPDFPage(); cg.closePDF()
        return PDFDocument(data: out as Data)
    }

    /// Teal pixels of a rendered page.
    private static func teal(_ page: PDFPage) -> Int {
        guard let cg = page.thumbnail(of: CGSize(width: 595, height: 842), for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
        let rep = NSBitmapImageRep(cgImage: cg)
        var n = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) { for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.blueComponent > c.redComponent + 0.3 { n += 1 }
        } }
        return n
    }

    private static func undoAcrossPages(_ check: (Bool, String) -> Void) async {
        let (r, body) = rig(String(repeating: sentence, count: 150))
        let pages = r.file.pdf.pageCount
        r.ws.tool = .browse
        guard let second = r.file.pdf.page(at: 1) else { return check(false, "undo: two pages") }
        let note = PDFAnnotation(bounds: CGRect(x: 100, y: 400, width: 80, height: 40), forType: .square, withProperties: nil)
        r.gesture { r.file.add(note, to: second) }
        r.gesture { r.file.duplicate([r.file.pdf.page(at: 0)!]) }
        r.ws.tool = .write
        body.view.setSelectedRange(NSRange(location: 0, length: 0))
        r.gesture { type(String(repeating: "Inserted. ", count: 40), r, body) }
        r.ws.tool = .browse
        let longer = r.file.pdf.pageCount
        check(note.page !== second && note.page === body.pages[1], "undo: the object moved to the new page")
        r.undo()
        check(count("Inserted.", in: r.file.pdf) == 0, "undo: typing undone outside Write changes the pages")
        r.undo()
        check(r.file.pdf.pageCount == pages, "undo: page operation after an exchange")
        r.undo()
        check(note.page == nil && body.pages.allSatisfy { $0.annotations.isEmpty }, "undo: object removed from the present page")
        r.redo(); r.redo(); r.redo()
        check(note.page === body.pages[1] && r.file.pdf.pageCount == longer && count("Inserted.", in: r.file.pdf) == 40, "undo: redo of all three (\(r.file.pdf.pageCount)/\(longer) pages, \(count("Inserted.", in: r.file.pdf)) words, \(note.page === body.pages[1]))")
        r.window.close()
    }

    private static func fixing(_ check: (Bool, String) -> Void) async {
        let (r, body) = rig(String(repeating: sentence, count: 90))
        let pages = r.file.pdf.pageCount
        check(pages > 1, "fixed: more than one page")
        r.gesture { r.file.insert([TextPaginator.document(from: plain("Foreign page")).page(at: 0)!], at: 1) }
        check(r.file.body != nil && r.file.pdf.page(at: 1)?.string?.contains("Foreign") == true, "fixed: a foreign page may stand between")
        r.gesture { type("More. ", r, body) }
        r.gesture { r.file.delete([r.file.pdf.page(at: 0)!]) }
        check(r.file.body == nil && !r.ws.hasBody && r.ws.tool == .browse && !r.ws.tools.contains(.write), "fixed: deleting a written page fixes the text")
        check(r.ws.toast?.contains("now part of the pages") == true, "fixed: says so (\(r.ws.toast ?? "-"))")
        check(r.file.suggestedName != nil && r.file.pdf.string?.contains("quick") == true, "fixed: text and name stay")
        r.undo()
        check(r.file.body === body && r.ws.hasBody && r.file.pdf.pageCount == pages + 1, "fixed: undo brings the text back")
        r.ws.tool = .write
        check(body.writing, "fixed: and it can be written again")
        r.redo()
        check(r.file.body == nil && !body.writing, "fixed: redo")
        r.window.close()
    }

    /// Text under a redaction mark must not flow away, nor come out as file name, draft or copy.
    private static func redacting(_ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-redact-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let draft = ComposerDraft.claim(in: folder)
        let (r, body) = rig("Zebulon Quist owes nothing.\nSecond line stays.", draft: draft)
        check(r.file.suggestedName?.contains("Zebulon") == true, "redact: a written text names its file")
        let paper: PageTools.Paper = WriteStyle.paper == .letter ? .a4 : .letter
        r.gesture { body.setPaper(paper) }
        r.ws.tool = .write
        r.gesture { body.setText(NSAttributedString(string: "Zebulon Quist owes nothing.\nSecond line stays." + String(repeating: "\nmore", count: 120))) }
        let sizes = (0..<r.file.pdf.pageCount).compactMap { r.file.pdf.page(at: $0)?.bounds(for: .mediaBox).size }
        check(sizes.count > 1 && sizes.allSatisfy { abs($0.width - paper.size.width) < 1 && abs($0.height - paper.size.height) < 1 }, "paper: pages that come while writing have the new size")
        r.undo()
        try? await Task.sleep(for: .seconds(1.3))           // the draft is written, nothing is left waiting
        r.ws.tool = .redact
        r.gesture { r.ws.redactSearch("Zebulon Quist") }
        check(r.ws.redactionCount == 1 && r.file.body == nil && !r.ws.tools.contains(.write), "redact: a mark fixes the text")
        r.ws.tool = .write
        check(r.ws.tool == .browse && !body.writing, "redact: no writing while it is marked")
        check(r.file.suggestedName == nil, "redact: marked words are no file name")
        try? await Task.sleep(for: .seconds(1.3))
        check(draft.load()?.string.contains("Zebulon") == true && draft.loadObjects()?.page(at: 0)?.annotations.contains(where: Annotate.isRedactionMark) == true, "redact: the draft keeps the mark with the text")
        let copy = folder.appendingPathComponent("copy")
        try? FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        for f in [draft.file, draft.objects] { try? FileManager.default.copyItem(at: f, to: copy.appendingPathComponent(f.lastPathComponent)) }
        let again = PDFFile()
        TextBody.start(in: again, folder: copy)
        let size = again.pdf.page(at: 0)?.bounds(for: .mediaBox).size ?? .zero
        check(abs(size.width - paper.size.width) < 1 && abs(size.height - paper.size.height) < 1, "redact: a restored draft keeps its paper")
        check(again.body == nil && Redactor.pending(in: again.pdf).first?.marks.count == 1 && again.pdf.string?.contains("Zebulon") == true, "redact: a restored draft is fixed under its mark")
        r.gesture { _ = try? r.file.applyRedactionsNow() }
        try? await Task.sleep(for: .seconds(1.3))
        check(r.file.isDirty && r.ws.redactionCount == 0 && !FileManager.default.fileExists(atPath: draft.file.path), "redact: applied but not saved, no draft holds the words")
        r.undo()
        r.undo()
        check(r.file.body === body && r.ws.redactionCount == 0, "redact: undo takes mark and fixing back")
        r.ws.tool = .write
        check(body.writing, "redact: and writing goes on")
        r.redo()
        check(r.file.body == nil && r.ws.redactionCount == 1, "redact: redo")
        let out = folder.appendingPathComponent("out.pdf")
        r.gesture { _ = try? SaveService.save(r.file, choice: .copyElsewhere, askName: { out }) }
        let text = PDFDocument(url: out)?.string ?? ""
        let raw = (try? Data(contentsOf: out)) ?? Data()
        check(text.contains("Second") && !text.contains("Zebulon") && !text.contains("Quist") && raw.range(of: Data("Zebulon".utf8)) == nil, "redact: the saved file does not hold the words")
        check(r.file.suggestedName == nil, "redact: nor does the next file name")
        body.saveDraft()
        check(!FileManager.default.fileExists(atPath: draft.file.path), "redact: nor a draft")
        r.window.close()

        // the last way out of an empty document
        let other = ComposerDraft.claim(in: folder)
        let (e, blank) = rig("Gone again", draft: other)
        blank.saveDraft()
        e.undo()
        check(!e.file.isDirty && !FileManager.default.fileExists(atPath: other.file.path), "draft: gone at once when everything is deleted")
        other.release(); e.window.close()
    }

    /// AppKit opens files on its own queue, and SwiftUI asks for an empty document there first.
    private static func opening(_ check: (Bool, String) -> Void) async {
        guard !Headless.active else { return print("skip open: needs the app's document scenes (PAPYR_ONSCREEN=1)") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-open-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        SelfTest.makeSamplePDF().write(to: url)
        nonisolated(unsafe) let maker = unsafeBitCast(NSDocumentController.shared, to: DocumentMaker.self)
        let made = await Task.detached { (try? maker.make(url, ofType: "com.adobe.pdf")) != nil }.value
        check(made, "open: a file opens in the background")
        check(PDFFile().body == nil, "open: and claims no draft")
    }

    private static func drafts(_ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = ComposerDraft.claim(in: folder), two = ComposerDraft.claim(in: folder)
        check(one.file != two.file, "draft: two new documents have their own (\(one.name), \(two.name))")
        let (r, body) = rig("Draft of a letter", draft: one)
        r.gesture { r.canvas.placeImage(picture, at: CGPoint(x: 300, y: 600), on: r.page) }
        body.saveDraft()
        let mode = (try? FileManager.default.attributesOfItem(atPath: one.file.path)[.posixPermissions] as? Int) ?? 0
        check(mode == 0o600, "draft: readable by the owner only")
        let back = one.loadObjects()?.page(at: 0)?.annotations.first
        check(one.load()?.string == "Draft of a letter" && back?.wrapsText == true, "draft: text and picture round trip")
        one.release(); two.release()
        let again = PDFFile()
        TextBody.start(in: again, folder: folder)
        let text = again.body as? TextBody
        check(text?.storage.string == "Draft of a letter" && again.pdf.page(at: 0)?.annotations.count == 1 && again.isDirty, "draft: the next new document continues it")
        check(again.pdf.page(at: 0).map(teal) ?? 0 > 2000, "draft: with the picture")
        again.markSaved()
        check(!FileManager.default.fileExists(atPath: one.file.path) && !FileManager.default.fileExists(atPath: one.objects.path), "draft: gone once saved")
        r.window.close()
    }

    private static func speed(_ check: (Bool, String) -> Void) async {
        let (r, body) = rig(String(repeating: String(repeating: sentence, count: 5) + "\n", count: 1000))
        check(r.file.pdf.pageCount >= 100, "speed: \(r.file.pdf.pageCount) pages")
        await rest(500)
        func p95(_ t: [Double]) -> Double { t.sorted()[Int(Double(t.count) * 0.95)] }
        for (place, at) in [("start", 200), ("middle", body.storage.length / 2), ("end", body.storage.length)] {
            body.view.setSelectedRange(NSRange(location: at, length: 0))
            var keys: [Double] = []
            r.file.history.beginUndoGrouping()
            for i in 0..<120 {
                let t = Date()
                type(i % 7 == 6 ? " " : "a", r, body)
                r.canvas.displayIfNeeded()
                spin()                                              // what the key queued counts as well
                keys.append(Date().timeIntervalSince(t) * 1000)
            }
            r.file.history.endUndoGrouping()
            let ms = p95(keys)
            check(ms < 16, "speed: key at the \(place) p95 \(String(format: "%.1f", ms)) ms")
        }
        r.gesture { r.canvas.placeImage(picture, at: CGPoint(x: 300, y: 500), on: r.page) }
        let a = r.annotations[0], mid = CGPoint(x: a.bounds.midX, y: a.bounds.midY)
        var drags: [Double] = []
        r.gesture {
            r.press(at: mid)
            for i in 1...100 { let t = Date(); r.dragTo(CGPoint(x: mid.x + CGFloat(i % 40), y: mid.y - CGFloat(i))); drags.append(Date().timeIntervalSince(t) * 1000) }
            let t = Date()
            r.release(at: CGPoint(x: mid.x, y: mid.y - 100))
            print("info write: drop of the picture \(String(format: "%.1f", Date().timeIntervalSince(t) * 1000)) ms")
        }
        check(p95(drags) < 4, "speed: drag p95 \(String(format: "%.2f", p95(drags))) ms per event")
        for (name, tool) in [("leaving", Tool.browse), ("entering", .write)] {
            let t = Date(); r.ws.tool = tool
            print("info write: \(name) Write \(String(format: "%.0f", Date().timeIntervalSince(t) * 1000)) ms")
        }
        r.window.close()
    }

    /// Pictures of the canvas for looking at (only when a folder is given).
    private static func shoot(_ r: Rig, _ body: TextBody) {
        guard let dir = ProcessInfo.processInfo.environment["PAPYR_WRITE_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for (i, page) in body.pages.enumerated() {
            guard let img = body.thumbnail(of: page, height: 842), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("write-\(i).png"))
        }
    }
}
