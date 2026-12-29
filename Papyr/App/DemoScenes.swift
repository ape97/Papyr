import AppKit
import PDFKit

/// Scripted demo scenes and stills. Every step calls the same code a click in the app would call.
@MainActor
enum DemoScenes {
    /// Fits the composed 1280 x 800 pt desktop (scripts/compose.swift) with room for menu bar and caption.
    static let size = CGSize(width: Double(Demo.env["PAPYR_DEMO_WIDTH"] ?? "") ?? 1160, height: 680)
    struct Timeout: Error { let what: String }

    static let all = ["open-scroll", "edit-text", "move-area", "auto-ocr", "pages", "sign", "redact-save", "library", "compose", "protect", "tools", "annotate", "forms", "crop"]

    static func run(_ name: String) async throws {
        _ = try await wait("welcome window") { welcome }
        welcome?.orderOut(nil)
        switch name {
        case "stills": try await stills()
        case "open-scroll": try await openScroll()
        case "edit-text": try await editText()
        case "move-area": try await moveArea()
        case "auto-ocr": try await autoOCR()
        case "pages": try await pagesScene()
        case "sign": try await sign()
        case "redact-save": try await redactSave()
        case "library": try await library()
        case "compose": try await compose()
        case "protect": try await protect()
        case "tools": try await toolsScene()
        case "annotate": try await annotate()
        case "forms": try await forms()
        case "crop": try await crop()
        default: throw Timeout(what: "unknown scene \(name)")
        }
        print("demo: done \(name)")
    }

    // MARK: Helpers

    static var welcome: NSWindow? { NSApp.windows.first { $0.title == "Welcome" } }

    static func wait<T>(_ what: String, _ seconds: Double = 15, _ f: () -> T?) async throws -> T {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let v = f() { return v }
            await DemoRecorder.settle(0.05)
        }
        throw Timeout(what: what)
    }

    static func place(_ w: NSWindow) {
        let vis = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let r = NSRect(x: vis.minX + 40, y: vis.maxY - size.height - 40, width: size.width, height: size.height)
        w.setFrame(r.insetBy(dx: 20, dy: 0), display: true)   // a second resize makes the toolbar lay out for the final width
        w.setFrame(r, display: true)
        w.orderFrontRegardless()
    }

    static func openDoc(_ key: String) async throws -> (NSWindow, Workspace) {
        guard let url = Demo.docs[key] else { throw Timeout(what: "doc \(key)") }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        let ws = try await wait("workspace \(key)") {
            Workspace.registry.allObjects.first { $0.file.sourceURL?.standardizedFileURL == url.standardizedFileURL && $0.canvas?.window != nil }
        }
        let w = ws.canvas!.window!
        place(w)
        ws.canvas?.autoScales = false
        ws.canvas?.scaleFactor = 1.2
        ws.goTo(ws.file.pdf.page(at: 0)!)
        await DemoRecorder.settle(0.4)
        return (w, ws)
    }

    static func openWindow(_ id: String, title: String) async throws -> NSWindow {
        NotificationCenter.default.post(name: .papyrDemoOpenWindow, object: id)
        let w = try await wait(title) { NSApp.windows.first { $0.title == title && $0.isVisible } }
        place(w)
        await DemoRecorder.settle(0.5)
        return w
    }

    static func recorder(_ name: String, _ w: NSWindow) -> DemoRecorder {
        DemoRecorder(dir: Demo.out.appendingPathComponent(name, isDirectory: true), window: w)
    }

    /// Window point (top-left origin) of a page point.
    static func point(_ ws: Workspace, page: Int, _ p: CGPoint) -> CGPoint {
        let c = ws.canvas!, pg = ws.file.pdf.page(at: page)!
        let v = c.convert(c.convert(p, from: pg), to: nil)
        return CGPoint(x: v.x, y: c.window!.frame.height - v.y)
    }

    /// Bottom dock button of a tool (window coordinates, top-left origin).
    static func dockButton(_ ws: Workspace, _ tool: Tool) -> CGPoint {
        let c = ws.canvas!
        let r = c.convert(c.bounds, to: nil)
        let n = CGFloat(ws.tools.count), i = CGFloat(ws.tools.firstIndex(of: tool)!)
        // 38 pt buttons, 2 pt spacing, 5 pt padding
        return CGPoint(x: r.midX - (40 * n + 8) / 2 + 24 + 40 * i, y: c.window!.frame.height - r.minY - 38)
    }

    static func mouse(_ ws: Workspace, _ type: NSEvent.EventType, page: Int, _ p: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
        let c = ws.canvas!, pg = ws.file.pdf.page(at: page)!
        let loc = c.convert(c.convert(p, from: pg), to: nil)
        guard let e = NSEvent.mouseEvent(with: type, location: loc, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: c.window!.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) else { return }
        switch type {
        case .leftMouseDown: c.mouseDown(with: e)
        case .leftMouseDragged: c.mouseDragged(with: e)
        default: c.mouseUp(with: e)
        }
    }

    static func pick(_ ws: Workspace, _ rec: DemoRecorder?, _ tool: Tool) async {
        await rec?.glide(to: dockButton(ws, tool), 0.5)
        rec?.click()
        ws.tool = tool
        await rec?.record(0.4)
    }

    /// Drags on the page from a to b while recording.
    static func drag(_ ws: Workspace, _ rec: DemoRecorder?, page: Int, from a: CGPoint, to b: CGPoint, _ seconds: Double = 0.8, flags: NSEvent.ModifierFlags = []) async {
        await rec?.glide(to: point(ws, page: page, a), 0.5)
        mouse(ws, .leftMouseDown, page: page, a, flags: flags)
        rec?.click()
        await rec?.glide(to: point(ws, page: page, b), seconds) { t in
            mouse(ws, .leftMouseDragged, page: page, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        if rec == nil { mouse(ws, .leftMouseDragged, page: page, b) }
        mouse(ws, .leftMouseUp, page: page, b)
        await rec?.hold(0.5)
    }

    static func type(_ text: String, into tv: NSTextView?, _ rec: DemoRecorder?) async {
        for ch in text {
            tv?.insertText(String(ch), replacementRange: tv?.selectedRange() ?? NSRange(location: 0, length: 0))
            if let rec { await rec.frame(0.06) }
        }
    }

    static func typeSearch(_ ws: Workspace, _ text: String, _ rec: DemoRecorder?) async {
        if let rec {
            await rec.glide(to: CGPoint(x: size.width - 120, y: 26), 0.6)
            rec.click()
        }
        ws.searchText = ""
        for ch in text { ws.searchText.append(ch); if let rec { await rec.frame(0.08) } }
        ws.runSearch()
        await rec?.hold(1.4)
    }

    /// Scrolls with real wheel events, so the page chip and sidebar follow like with a trackpad.
    static func scroll(_ ws: Workspace, by dy: CGFloat, _ rec: DemoRecorder?, _ seconds: Double = 1.5) async {
        guard let c = ws.canvas else { return }
        let n = max(Int(seconds * DemoRecorder.fps), 2)
        var done: CGFloat = 0
        for i in 1...n {
            let t = Double(i) / Double(n), e = CGFloat(t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2)
            let step = (dy * e - done).rounded()
            done += step
            if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-step), wheel2: 0, wheel3: 0),
               let ev = NSEvent(cgEvent: cg) { c.scrollWheel(with: ev) }
            if let rec { await rec.frame() }
        }
    }

    static func closeAll() async {
        for ws in Workspace.registry.allObjects {
            ws.file.markSaved(); ws.dirty = false
            ws.showSaveSheet = false; ws.showPasswordSheet = false; ws.showMetadataSheet = false
        }
        await DemoRecorder.settle(0.6)
        for w in NSApp.windows where w.isVisible && w.title != "Welcome" {
            print("demo: closing \(w.title)")
            w.close()
        }
        await DemoRecorder.settle(0.4)
        print("demo: closed")
    }

    static func ensureSignature() -> SavedSignature? {
        if let s = SignatureStore.shared.items.first { return s }
        guard let img = SignatureStore.image(text: "Alex Sample", fontName: "Snell Roundhand") else { return nil }
        return SignatureStore.shared.add(img, label: "Signature")
    }

    // MARK: Scenes

    static func openScroll() async throws {
        let (w, ws) = try await openDoc("report")
        let rec = recorder("open-scroll", w)
        rec.say("Opens instantly – thumbnails, pages and outline at a glance")
        await rec.hold(1.6)
        rec.say("Smooth scrolling, even through thousands of pages")
        await scroll(ws, by: 1500, rec, 2.6)
        await rec.hold(0.6)
        ws.goTo(ws.file.pdf.page(at: 0)!)
        rec.say("Search highlights every match")
        await typeSearch(ws, "anvil", rec)
        ws.nextMatch(); await rec.hold(1.2)
        ws.nextMatch(); await rec.hold(1.4)
        try rec.finish()
    }

    static func editText() async throws {
        let (w, ws) = try await openDoc("report")
        let rec = recorder("edit-text", w)
        ws.canvas?.go(to: PDFDestination(page: ws.file.pdf.page(at: 0)!, at: CGPoint(x: 0, y: 700)))
        await DemoRecorder.settle(0.3)
        rec.say("Pick the Text tool")
        await rec.hold(0.8)
        await pick(ws, rec, .text)
        rec.say("Click a line – Papyr detects its font and size")
        let line = CGPoint(x: 100, y: 631)
        await rec.glide(to: point(ws, page: 0, line), 0.7)
        mouse(ws, .leftMouseDown, page: 0, line); mouse(ws, .leftMouseUp, page: 0, line)
        rec.click()
        await rec.record(0.3); await rec.hold(1.6)
        rec.say("Double-click and retype – same font, same place")
        mouse(ws, .leftMouseDown, page: 0, line, clicks: 2)
        await rec.record(0.3)
        let tv = w.firstResponder as? NSTextView
        tv?.selectAll(nil)
        await rec.glide(to: point(ws, page: 0, CGPoint(x: line.x + 40, y: line.y - 40)), 0.4)   // pointer off the line being typed
        await type("Dear Globex Team,", into: tv, rec)
        await rec.hold(0.6)
        ws.canvas?.commitEditor()
        await rec.hold(1.2)
        rec.say("Drag any line to move it")
        await drag(ws, rec, page: 0, from: CGPoint(x: 80, y: 343), to: CGPoint(x: 330, y: 343), 1.0)
        await rec.hold(1.6)
        try rec.finish()
    }

    static func moveArea() async throws {
        let (w, ws) = try await openDoc("report")
        let rec = recorder("move-area", w)
        ws.canvas?.scaleFactor = 1.0                                   // both paragraphs, the gap and the bar chart in view
        ws.canvas?.go(to: PDFDestination(page: ws.file.pdf.page(at: 1)!, at: CGPoint(x: 0, y: 728)))
        await DemoRecorder.settle(0.3)
        rec.say("Move Area: drag a box around text or a picture")
        await rec.hold(0.8)
        await pick(ws, rec, .region)
        await drag(ws, rec, page: 1, from: CGPoint(x: 62, y: 449), to: CGPoint(x: 504, y: 290), 0.9)
        rec.say("Drag it where it belongs")
        await drag(ws, rec, page: 1, from: CGPoint(x: 283, y: 370), to: CGPoint(x: 283, y: 510), 1.0)
        let spot = CGPoint(x: 565, y: 560)                            // a click on the empty margin clears the selection
        await rec.glide(to: point(ws, page: 1, spot), 0.5)
        mouse(ws, .leftMouseDown, page: 1, spot); mouse(ws, .leftMouseUp, page: 1, spot); rec.click()
        await rec.record(0.2); await rec.hold(1.0)
        try rec.finish()
    }

    static func autoOCR() async throws {
        let (w, ws) = try await openDoc("scan")
        let rec = recorder("auto-ocr", w)
        rec.say("A scan without text: Papyr recognises it in the background")
        await rec.record(3.0)
        _ = try? await wait("ocr", 60) { ws.ocrProgress == nil && ws.file.pdf.page(at: 0)?.string?.isEmpty == false ? true : nil }
        await rec.hold(0.8)
        rec.say("Now search and select work like in any text PDF")
        await typeSearch(ws, "Hammer", rec)
        await rec.hold(1.2)
        try rec.finish()
    }

    static func sidebarRow(_ w: NSWindow, _ i: Int) -> CGPoint? {
        func find(_ v: NSView) -> NSTableView? {
            if let t = v as? NSTableView, t.convert(t.bounds, to: nil).minX < 300 { return t }
            for s in v.subviews { if let t = find(s) { return t } }
            return nil
        }
        guard let root = w.contentView?.superview, let t = find(root), i < t.numberOfRows else { return nil }
        let r = t.convert(t.rect(ofRow: i), to: nil)
        return CGPoint(x: r.midX, y: w.frame.height - r.midY)
    }

    static func pagesScene() async throws {
        let (w, ws) = try await openDoc("report")
        let rec = recorder("pages", w)
        let f = ws.file
        rec.say("Drag thumbnails to reorder pages")
        await rec.hold(1.0)
        if let a = sidebarRow(w, 2), let b = sidebarRow(w, 0) {
            await rec.glide(to: a, 0.6); rec.click(); await rec.frame(0.2)
            await rec.glide(to: CGPoint(x: b.x, y: b.y - 40), 0.9)
        }
        f.move([f.pdf.page(at: 2)!], to: 0)
        await DemoRecorder.settle(0.8)            // PDFView redraws its tiles one by one, here and after every step below
        await rec.record(0.5); await rec.hold(1.0)
        rec.say("Rotate, delete or insert pages – every step can be undone")
        let p0 = f.pdf.page(at: 0)!
        ws.selectedPages = [ObjectIdentifier(p0)]
        if let a = sidebarRow(w, 0) { await rec.glide(to: a, 0.5); rec.click() }
        f.rotate([p0], by: 90)
        await DemoRecorder.settle(0.8)
        await rec.record(0.4); await rec.hold(1.0)
        f.rotate([p0], by: -90)
        await DemoRecorder.settle(0.8)
        await rec.record(0.3)
        if let a = sidebarRow(w, 1) { await rec.glide(to: a, 0.5); rec.click() }
        f.delete([f.pdf.page(at: 1)!])
        await DemoRecorder.settle(0.8)
        await rec.record(0.4); await rec.hold(1.0)
        f.insertBlank(after: 0)
        await DemoRecorder.settle(0.8)
        if let a = sidebarRow(w, 1) { await rec.glide(to: a, 0.5) }
        await rec.record(0.4); await rec.hold(1.4)
        try rec.finish()
    }

    static func sign() async throws {
        let sig = ensureSignature()
        let (w, ws) = try await openDoc("report")
        let rec = recorder("sign", w)
        ws.canvas?.go(to: PDFDestination(page: ws.file.pdf.page(at: 0)!, at: CGPoint(x: 0, y: 600)))
        rec.say("Signatures are drawn once and kept for every document")
        await rec.hold(1.0)
        await pick(ws, rec, .sign)
        ws.selectedSignature = sig
        await rec.hold(0.8)
        rec.say("Click to place it, then drag or resize")
        let spot = CGPoint(x: 140, y: 305)
        await rec.glide(to: point(ws, page: 0, spot), 0.8)
        mouse(ws, .leftMouseDown, page: 0, spot); rec.click()
        await rec.record(0.3); await rec.hold(1.0)
        rec.say("Date places today's date in the page's own font")
        ws.tool = .sign; ws.placingDate = true
        let d = CGPoint(x: 400, y: 285)
        await rec.glide(to: point(ws, page: 0, d), 0.8)
        mouse(ws, .leftMouseDown, page: 0, d); rec.click()
        await rec.record(0.3)
        await rec.glide(to: point(ws, page: 0, CGPoint(x: d.x + 30, y: d.y - 45)), 0.4)   // uncover the placed date
        await rec.hold(1.6)
        try rec.finish()
    }

    static func redactSave() async throws {
        let (w, ws) = try await openDoc("report")
        let rec = recorder("redact-save", w)
        ws.canvas?.go(to: PDFDestination(page: ws.file.pdf.page(at: 0)!, at: CGPoint(x: 0, y: 690)))
        rec.say("Redact: drag a box over what must disappear")
        await rec.hold(0.8)
        await pick(ws, rec, .redact)
        let target = CGRect(x: 455, y: 394, width: 78, height: 20)
        let off = CGVector(dx: -40, dy: 34)
        await drag(ws, rec, page: 0, from: CGPoint(x: target.minX + off.dx, y: target.maxY + off.dy),
                   to: CGPoint(x: target.maxX + off.dx, y: target.minY + off.dy), 0.8,
                   flags: .option)   // a box: over text PDFKit would track the drag itself and wait for real mouse events
        rec.say("Marks can still be moved before saving")
        await drag(ws, rec, page: 0, from: CGPoint(x: target.midX + off.dx, y: target.midY + off.dy), to: CGPoint(x: target.midX, y: target.midY), 0.8)
        await rec.hold(0.8)
        rec.say("Save asks once: overwrite the original or keep a copy")
        SaveService.remembered = .copyNext
        await rec.glide(to: CGPoint(x: size.width - 44, y: 26), 0.7); rec.click()
        ws.requestSave()
        await rec.record(0.8); await rec.hold(1.8)
        let sheet = w.attachedSheet
        if let s = sheet { await rec.glide(to: CGPoint(x: s.frame.maxX - w.frame.minX - 50, y: w.frame.maxY - s.frame.minY - 34), 0.6) }
        rec.click()
        _ = try SaveService.save(ws.file, choice: .copyNext)
        ws.showSaveSheet = false; ws.dirty = false; ws.contentChanged()
        ws.show("Saved a copy. The covered text is gone for good.")
        await rec.record(0.8)
        rec.say("The covered text no longer exists in the file")
        await typeSearch(ws, "3,575", rec)
        await rec.hold(1.0)
        try rec.finish()
    }

    static func library() async throws {
        let w = try await openWindow("library", title: "PDF Library")
        let rec = recorder("library", w)
        rec.say("PDF Library: every PDF on the Mac, straight from Spotlight")
        await rec.record(1.0); await rec.hold(1.2)
        await rec.glide(to: CGPoint(x: 600, y: 420), 0.8)
        rec.say("Recently opened on top, folders on the left, sortable list below")
        await rec.hold(1.4)
        await rec.glide(to: CGPoint(x: 90, y: 200), 0.8)
        await rec.hold(1.2)
        try rec.finish()
    }

    static func newDocument() async throws -> (NSWindow, Workspace) {
        NSDocumentController.shared.newDocument(nil)
        let ws = try await wait("new document") { Workspace.registry.allObjects.first { $0.body != nil && $0.canvas?.window != nil } }
        let w = ws.canvas!.window!
        place(w)
        await DemoRecorder.settle(0.6)
        return (w, ws)
    }

    /// Writes a short invitation into a new document.
    static func writeInvitation(_ ws: Workspace, _ rec: DemoRecorder?) async {
        guard let text = ws.body else { return }
        text.focus()
        text.setFont { _ in NSFont(name: "AvenirNext-Bold", size: 26) ?? .boldSystemFont(ofSize: 26) }
        await type("Acme Picnic\n", into: text.view, rec)
        text.setFont { _ in NSFont(name: "Georgia", size: 14) ?? .systemFont(ofSize: 14) }
        await type("Saturday at noon by the lake. Bring a blanket; we bring the anvil-shaped cake.\n", into: text.view, rec)
    }

    static func compose() async throws {
        let (w, ws) = try await newDocument()
        let rec = recorder("compose", w)
        rec.say("New Document: write right on the page")
        await rec.hold(0.8)
        await writeInvitation(ws, rec)
        await rec.hold(1.0)
        rec.say("Every other tool works on it, too")
        await rec.glide(to: dockButton(ws, .markup), 0.6)
        rec.click()
        ws.tool = .markup
        await rec.record(0.6); await rec.hold(1.8)
        try rec.finish()
    }

    static func protect() async throws {
        let (w, ws) = try await openDoc("report")
        let rec = recorder("protect", w)
        rec.say("Protect: AES-256 password, printing and copying permissions")
        await rec.hold(0.6)
        ws.showPasswordSheet = true
        await rec.record(0.6)
        if let sheet = w.attachedSheet {
            for field in secureFields(sheet.contentView) {
                sheet.makeFirstResponder(field)
                await type("correct-horse-42", into: sheet.firstResponder as? NSTextView, rec)
            }
        }
        await rec.hold(1.6)
        ws.showPasswordSheet = false
        await rec.record(0.5)
        rec.say("Document Info: edit metadata or remove all of it")
        ws.showMetadataSheet = true
        await rec.record(0.6); await rec.hold(2.2)
        ws.showMetadataSheet = false
        await rec.record(0.4)
        try rec.finish()
    }


    // MARK: Page tools

    /// Presses the default button of the front sheet (Return), like the keyboard does.
    static func pressReturn(_ w: NSWindow) {
        let sheet = w.attachedSheet ?? w
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: sheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                       isARepeat: false, keyCode: 36) else { return }
        _ = sheet.performKeyEquivalent(with: e)
    }

    static func toolsScene() async throws {
        let (w, ws) = try await openDoc("mixed")
        let rec = recorder("tools", w)
        ws.canvas?.scaleFactor = 0.8
        rec.say("A PDF with pages of different sizes")
        await rec.hold(1.4)
        rec.say("Tools: one button for everything you do to whole pages")
        await rec.glide(to: CGPoint(x: size.width - 414, y: 27), 0.8)   // toolbar button, popover tile and sheet button: fixed layout
        rec.click()
        ws.showToolGrid = true
        await rec.record(0.5); await rec.hold(1.6)
        rec.say("Page Size makes every page the same")
        await rec.glide(to: CGPoint(x: 468, y: 158), 0.7)
        rec.click()
        ws.showToolGrid = false
        await DemoRecorder.settle(0.3)
        ws.pageTool = .pageSize
        await rec.record(0.7); await rec.hold(2.2)
        rec.say("Preview first, then Apply – one undo step")
        await rec.glide(to: CGPoint(x: 868, y: 514), 0.8)
        rec.click(); await rec.frame(0.2)
        pressReturn(w)
        await rec.record(0.8)
        _ = try? await wait("tool applied", 10) { ws.pageTool == nil ? true : nil }
        await rec.record(0.6)
        rec.say("Every page is A4 now")
        await rec.record(0.5)
        if let row = sidebarRow(w, 1) { await rec.glide(to: row, 0.6); rec.click() }
        ws.goTo(ws.file.pdf.page(at: 1)!)
        await rec.record(0.5); await rec.hold(2.0)
        try rec.finish()
    }

    // MARK: Annotate, forms, crop

    /// Selects the first match of `text` while the pointer sweeps over it, then marks it up like the Highlight tool does.
    static func markUp(_ ws: Workspace, _ rec: DemoRecorder, _ text: String) async throws {
        guard let found = ws.file.pdf.findString(text, withOptions: []).first, let page = found.pages.first else { throw Timeout(what: "text \(text)") }
        let b = found.bounds(for: page), i = ws.file.pdf.index(for: page)
        await rec.glide(to: point(ws, page: i, CGPoint(x: b.minX, y: b.midY)), 0.6)
        rec.click()
        await rec.glide(to: point(ws, page: i, CGPoint(x: b.maxX, y: b.midY)), 0.8) { t in
            ws.canvas?.setCurrentSelection(page.selection(from: CGPoint(x: b.minX, y: b.midY), to: CGPoint(x: b.minX + b.width * t, y: b.midY)), animate: false)
        }
        ws.canvas?.setCurrentSelection(found, animate: false)
        ws.canvas?.applyMarkup()
        await rec.record(0.3); await rec.hold(0.8)
    }

    static func annotate() async throws {
        let (w, ws) = try await openDoc("report")
        let rec = recorder("annotate", w)
        ws.canvas?.go(to: PDFDestination(page: ws.file.pdf.page(at: 0)!, at: CGPoint(x: 0, y: 690)))
        await DemoRecorder.settle(0.3)
        rec.say("Highlight, underline or strike through text")
        await pick(ws, rec, .markup)
        try await markUp(ws, rec, "Payment is due within 30 days")
        ws.markup = .underline
        ws.color = .systemRed
        try await markUp(ws, rec, "Invoice No. 2026-0412")

        rec.say("Draw freehand")
        await pick(ws, rec, .draw)
        ws.lineWidth = 2
        let ring = (0...36).map { i -> CGPoint in
            let a = Double(i) / 36 * 2.15 * .pi + 2.2
            return CGPoint(x: 492 + cos(a) * (50 + Double(i) * 0.12), y: 405 + sin(a) * 15)
        }
        await rec.glide(to: point(ws, page: 0, ring[0]), 0.5)
        mouse(ws, .leftMouseDown, page: 0, ring[0]); rec.click()
        for p in ring.dropFirst() {
            mouse(ws, .leftMouseDragged, page: 0, p)
            rec.cursor = point(ws, page: 0, p)
            await rec.frame(0.035)
        }
        mouse(ws, .leftMouseUp, page: 0, ring.last!)
        await rec.record(0.3); await rec.hold(0.8)

        rec.say("Rectangles, ellipses, lines and arrows")
        ws.shape = .arrow
        await pick(ws, rec, .shape)
        await drag(ws, rec, page: 0, from: CGPoint(x: 300, y: 345), to: CGPoint(x: 438, y: 388), 0.8)

        rec.say("Notes stay attached to the page")
        await pick(ws, rec, .note)
        let spot = CGPoint(x: 215, y: 350)
        await rec.glide(to: point(ws, page: 0, spot), 0.7)
        mouse(ws, .leftMouseDown, page: 0, spot); rec.click()
        await rec.record(0.3)
        await type("Please check the total.", into: w.firstResponder as? NSTextView, rec)
        await rec.hold(1.2)
        ws.canvas?.commitEditor()
        ws.tool = .browse
        await rec.record(0.5); await rec.hold(1.8)
        try rec.finish()
    }

    static func forms() async throws {
        let (w, ws) = try await openDoc("form")
        let rec = recorder("forms", w)
        ws.forms.typed = ContactProfile(givenName: "Alex", familyName: "Sample", street: "Sample Road 12", postalCode: "12345",
                                        city: "Springfield", company: "Acme Corporation")
        let page = ws.file.pdf.page(at: 0)!
        rec.say("Fill Form finds the places to fill in")
        await rec.hold(0.6)
        await pick(ws, rec, .fill)
        await ws.forms.settle()
        await rec.record(0.6); await rec.hold(1.2)
        rec.say("Click a field: your own details are suggested")
        let name = CGPoint(x: 210, y: 725)
        await rec.glide(to: point(ws, page: 0, name), 0.8)
        rec.click()
        _ = ws.forms.click(name, on: page)
        await rec.record(0.5); await rec.hold(1.4)
        await type("Alex Sample", into: w.firstResponder as? NSTextView, rec)
        await rec.hold(0.6)
        ws.canvas?.commitEditor()
        await rec.record(0.3)
        rec.say("Or fill everything it recognises in one step")
        await rec.glide(to: CGPoint(x: 634, y: size.height - 96), 0.8)
        rec.click()
        await ws.forms.fillAll()
        await rec.record(0.6); await rec.hold(1.6)
        rec.say("Type the rest yourself")
        let quantity = CGPoint(x: 210, y: 549)
        await rec.glide(to: point(ws, page: 0, quantity), 0.8)
        rec.click()
        _ = ws.forms.click(quantity, on: page)
        await rec.record(0.5)
        await type("4", into: w.firstResponder as? NSTextView, rec)
        await rec.hold(0.5)
        ws.canvas?.commitEditor()
        await rec.record(0.5); await rec.hold(1.8)
        try rec.finish()
    }

    static func crop() async throws {
        let (w, ws) = try await openDoc("report")
        let rec = recorder("crop", w)
        ws.canvas?.scaleFactor = 0.68
        ws.canvas?.go(to: PDFDestination(page: ws.file.pdf.page(at: 1)!, at: CGPoint(x: 0, y: 842)))
        await DemoRecorder.settle(0.4)
        rec.say("Crop: drag a box around what to keep")
        await rec.hold(0.8)
        await pick(ws, rec, .crop)
        await drag(ws, rec, page: 1, from: CGPoint(x: 40, y: 735), to: CGPoint(x: 555, y: 280), 1.2)
        await rec.record(0.6)
        rec.say("The page shows only that part")
        await rec.hold(2.0)
        rec.say("Undo brings the rest back")
        await rec.hold(0.6)
        ws.file.undoManager?.undo()
        await DemoRecorder.settle(0.8)            // PDFView scrolls back and redraws its tiles one by one
        await rec.hold(1.8)
        try rec.finish()
    }

    static func secureFields(_ v: NSView?) -> [NSTextField] {
        guard let v else { return [] }
        var out: [NSTextField] = []
        if let f = v as? NSSecureTextField { out.append(f) }
        for s in v.subviews { out += secureFields(s) }
        return out
    }

    // MARK: Stills

    static func stills() async throws {
        let dir = Demo.out
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: DemoRecorder.menuTitles).write(to: dir.appendingPathComponent("menus.json"))
        func shot(_ w: NSWindow, _ name: String) async { print("demo: still \(name)"); await DemoRecorder(dir: dir.appendingPathComponent(".tmp"), window: w).still(dir.appendingPathComponent(name + ".png")) }

        if let wel = welcome { wel.orderFrontRegardless(); await DemoRecorder.settle(0.5); await shot(wel, "welcome"); wel.orderOut(nil) }

        let (w, ws) = try await openDoc("report")
        ws.searchText = "anvil"; ws.runSearch()
        await shot(w, "document")
        ws.searchText = ""; ws.runSearch()

        ws.canvas?.go(to: PDFDestination(page: ws.file.pdf.page(at: 0)!, at: CGPoint(x: 0, y: 700)))   // the edit bar then floats over blank page
        await DemoRecorder.settle(0.3)
        ws.tool = .text
        mouse(ws, .leftMouseDown, page: 0, CGPoint(x: 100, y: 631), clicks: 2)
        await DemoRecorder.settle(0.3)
        await shot(w, "edit-text")
        ws.canvas?.commitEditor()
        ws.tool = .browse
        ws.goTo(ws.file.pdf.page(at: 0)!)

        ws.showPasswordSheet = true
        await DemoRecorder.settle(0.8)
        if let sheet = w.attachedSheet {
            for field in secureFields(sheet.contentView) { sheet.makeFirstResponder(field); await type("correct-horse-42", into: sheet.firstResponder as? NSTextView, nil) }
        }
        await shot(w, "protect")
        ws.showPasswordSheet = false
        await DemoRecorder.settle(0.8)
        ws.showMetadataSheet = true
        await DemoRecorder.settle(0.8)
        await shot(w, "document-info")
        ws.showMetadataSheet = false
        await DemoRecorder.settle(0.8)

        ws.canvas?.go(to: PDFDestination(page: ws.file.pdf.page(at: 0)!, at: CGPoint(x: 0, y: 690)))
        ws.tool = .redact
        await drag(ws, nil, page: 0, from: CGPoint(x: 455, y: 414), to: CGPoint(x: 533, y: 394))
        await drag(ws, nil, page: 0, from: CGPoint(x: 60, y: 523), to: CGPoint(x: 176, y: 505))
        await shot(w, "redact")
        SaveService.remembered = .copyNext
        ws.requestSave()
        await DemoRecorder.settle(0.8)
        await shot(w, "save-sheet")
        await closeAll()

        let (mw, mws) = try await openDoc("mixed")
        mws.canvas?.scaleFactor = 0.8
        mws.canvas?.alphaValue = 0.0   // the captured popover has no backdrop blur of its own: a bright page behind it washes out the dark look
        mws.showToolGrid = true
        await DemoRecorder.settle(1.0)
        await shot(mw, "tools-grid")
        mws.showToolGrid = false
        mws.canvas?.alphaValue = 1.0
        await DemoRecorder.settle(0.5)
        mws.pageTool = .pageSize
        await DemoRecorder.settle(1.2)
        await shot(mw, "page-size")
        mws.pageTool = nil
        await DemoRecorder.settle(0.6)
        await closeAll()

        let lib = try await openWindow("library", title: "PDF Library")
        await DemoRecorder.settle(1.0)
        await shot(lib, "library")
        lib.close()

        let (comp, cws) = try await newDocument()
        await writeInvitation(cws, nil)
        await DemoRecorder.settle(0.6)
        await shot(comp, "composer")
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(".tmp"))
    }
}
