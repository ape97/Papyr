import AppKit
import PDFKit

/// Mouse and key paths of the real CanvasView, driven by synthetic NSEvents in an offscreen window (never ordered
/// front, no focus change). Events go straight to the view's handlers; every scenario also checks undo and redo.
@MainActor
enum SelfTestMouse {
    private static let line = "Invoice number 2024-117 due"
    private static let onLine = CGPoint(x: 100, y: 706)          // inside the first text line (baseline 700, 20 pt)
    private static let lineRect = CGRect(x: 72, y: 696, width: 330, height: 24)

    /// A canvas in an offscreen window with its own workspace and history.
    @MainActor struct Rig {
        let window: NSWindow, canvas: CanvasView, ws: Workspace, file: PDFFile, first: PDFPage
        /// Page 1 (written pages are replaced now and then).
        var page: PDFPage { file.current(first) }
        var annotations: [PDFAnnotation] { page.annotations }
        var boxes: [PDFAnnotation] { annotations.filter { $0.type == "FreeText" } }
        var covers: [PDFAnnotation] { annotations.filter { $0.contents == Role.cover } }
        var editor: InlineEditor? { canvas.subviews.compactMap { $0 as? InlineEditor }.first }

        init(_ doc: PDFDocument) { self.init(PDFFile(document: doc)) }

        init(_ file: PDFFile) {
            self.file = file
            file.history.groupsByEvent = false
            ws = Workspace(file: file)
            canvas = CanvasView()
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 920), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            canvas.workspace = ws
            ws.canvas = canvas
            canvas.document = file.pdf
            canvas.configure()
            canvas.frame = NSRect(x: 0, y: 0, width: 720, height: 920)
            canvas.layoutDocumentView()
            window.layoutIfNeeded()
            canvas.layoutSubtreeIfNeeded()
            first = file.pdf.page(at: 0)!
            if ws.tool == .write { canvas.toolChanged() }
        }

        /// One user gesture = one undo group (the app gets that from the run loop).
        func gesture(_ body: () -> Void) {
            file.history.beginUndoGrouping(); body(); file.history.endUndoGrouping()
        }

        private func windowPoint(_ p: CGPoint) -> CGPoint { canvas.convert(canvas.convert(p, from: page), to: nil) }

        private func mouse(_ type: NSEvent.EventType, _ p: CGPoint, _ flags: NSEvent.ModifierFlags, clicks: Int) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: windowPoint(p), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }

        /// Press at `p`, optionally drag by `d` (page points, in two steps), release.
        func mouse(at p: CGPoint, drag d: CGVector = .zero, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) {
            canvas.mouseDown(with: mouse(.leftMouseDown, p, flags, clicks: clicks))
            if d != .zero {
                canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: p.x + d.dx / 2, y: p.y + d.dy / 2), flags, clicks: clicks))
                canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: p.x + d.dx, y: p.y + d.dy), flags, clicks: clicks))
            }
            canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: p.x + d.dx, y: p.y + d.dy), flags, clicks: clicks))
        }

        func press(at p: CGPoint, flags: NSEvent.ModifierFlags = []) { canvas.mouseDown(with: mouse(.leftMouseDown, p, flags, clicks: 1)) }
        func dragTo(_ p: CGPoint, flags: NSEvent.ModifierFlags = []) { canvas.mouseDragged(with: mouse(.leftMouseDragged, p, flags, clicks: 1)) }
        func release(at p: CGPoint) { canvas.mouseUp(with: mouse(.leftMouseUp, p, [], clicks: 1)) }

        // Keys go straight to the view/editor: the menu and performKeyEquivalent routes are not covered here.
        func key(_ code: UInt16, _ chars: String = "", flags: NSEvent.ModifierFlags = [], to view: NSResponder? = nil) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                     isARepeat: false, keyCode: code)!
            (view ?? canvas).keyDown(with: e)
        }

        func undo() { file.history.undo() }
        func redo() { file.history.redo() }

        /// Dark pixels (luminance < 128) of the page inside `rect`, rendered with annotations.
        func ink(in rect: CGRect) -> Int {
            guard let (data, w, h) = render() else { return 0 }
            var n = 0
            for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) {
                let i = ((h - 1 - y) * w + x) * 4
                if Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2]) < 384 { n += 1 }
            } }
            return n
        }

        func pixel(_ p: CGPoint) -> (r: Int, g: Int, b: Int) {
            guard let (data, w, h) = render() else { return (0, 0, 0) }
            let i = ((h - 1 - Int(p.y)) * w + Int(p.x)) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }

        private func render() -> ([UInt8], Int, Int)? {
            let box = page.bounds(for: .cropBox), w = Int(box.width), h = Int(box.height)
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ok: Bool = data.withUnsafeMutableBytes { buf in
                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                page.draw(with: .cropBox, to: ctx)
                return true
            }
            return ok ? (data, w, h) : nil
        }
    }

    private static func doc() -> PDFDocument {
        SelfTestText.fixture(.init(name: "mouse", text: line, font: "Helvetica", size: 20, at: CGPoint(x: 72, y: 700)))
    }

    /// Where the picked line's text box sits before any move (same pipeline as the canvas).
    private static func refBox(_ r: Rig) -> CGRect? {
        guard let whole = r.page.selectionForLine(at: onLine) else { return nil }
        let sel = LineFitter.segment(whole, on: r.page, near: onLine)
        return LineFitter.fit(sel, on: r.page).map { Annotate.lineEdit($0, text: $0.text).box.bounds }
    }

    private static func near(_ a: CGRect, _ b: CGRect, dx: CGFloat = 0, dy: CGFloat = 0) -> Bool {
        abs(a.minX - b.minX - dx) < 0.6 && abs(a.minY - b.minY - dy) < 0.6 && abs(a.width - b.width) < 0.6
    }

    static func run(_ check: (Bool, String) -> Void) {
        let t0 = Date()
        editTool(check)
        redact(check)
        shapes(check)
        // Form widgets (scenario 8) are not testable headless: PDFView.mouseDown enters AppKit's modal tracking loop
        // and waits for a real mouse-up from the event queue, so a synthetic down hangs the self-test.
        print("info mouse scenarios took \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    }

    // MARK: Text tool

    private static func editTool(_ check: (Bool, String) -> Void) {
        // 1. click selects the line, drag moves it
        var r = Rig(doc())
        check(r.page.string?.contains("Invoice") == true && r.canvas.page(for: r.canvas.convert(onLine, from: r.page), nearest: false) === r.page,
              "mouse1: offscreen canvas lays out the page under synthetic points")
        r.ws.tool = .text
        guard let ref = refBox(r) else { check(false, "mouse1: reference line fit"); return }
        let inkBefore = r.ink(in: lineRect)
        r.mouse(at: onLine)
        r.key(36)                                                              // return edits the picked line: proves the selection
        check(r.editor?.string == line, "mouse1: click on a text line selects it (Return opens the editor with its text)")
        r.key(53, "\u{1b}", to: r.editor)
        check(r.editor == nil && r.annotations.isEmpty, "mouse1: Escape closes the editor without change")
        r.gesture { r.mouse(at: onLine, drag: CGVector(dx: 40, dy: -30)) }
        check(r.boxes.count == 1 && r.covers.count == 1 && near(r.boxes[0].bounds, ref, dx: 40, dy: -30), "mouse1: drag moves the line by (+40,-30) as a text box")
        check(r.canvas.selected?.annotation === r.boxes.first, "mouse1: the moved box is selected")
        check(r.ink(in: lineRect) < inkBefore / 3 && r.ink(in: lineRect.offsetBy(dx: 40, dy: -30)) > inkBefore / 2, "mouse1: original covered, text drawn at the new place")
        let moved = r.boxes.first
        r.undo()
        check(r.annotations.isEmpty && r.ink(in: lineRect) == inkBefore, "mouse1: undo restores the page")
        r.redo()
        check(r.boxes.count == 1 && r.covers.count == 1 && near(r.boxes[0].bounds, ref, dx: 40, dy: -30), "mouse1: redo reapplies the move")

        // 1b. Escape or another tool in the middle of a drag: nothing has happened, letting go does nothing
        for (name, stop) in [("Escape", { (r: Rig) in r.key(53, "\u{1B}") }), ("another tool", { (r: Rig) in r.ws.tool = .markup; r.canvas.toolChanged() })] {
            let c = Rig(doc()); c.ws.tool = .browse
            let box = Annotate.textBox("Free text ✓ 漢字", topLeft: CGPoint(x: 100, y: 400), on: c.page, font: NSFont(name: "Helvetica", size: 20)!, color: .black)
            c.gesture { c.file.add(box, to: c.page, name: "Add") }
            let at = box.bounds, mid = CGPoint(x: at.midX, y: at.midY)
            c.press(at: mid); c.dragTo(CGPoint(x: mid.x + 30, y: mid.y)); c.dragTo(CGPoint(x: mid.x + 60, y: mid.y))
            check(c.canvas.isDragging, "mouse1b: the box is in the air")
            stop(c)
            c.gesture { c.dragTo(CGPoint(x: mid.x + 90, y: mid.y)); c.release(at: CGPoint(x: mid.x + 90, y: mid.y)) }
            check(box.bounds == at && box.shouldDisplay && !c.canvas.isDragging, "mouse1b: \(name) in the middle of a drag puts the box back")
        }
        // 1f. Select: double-click on a text box opens it, a single click or a drag still picks and moves it
        do {
            let c = Rig(doc()); c.ws.tool = .browse
            let box = Annotate.textBox("Free text", topLeft: CGPoint(x: 100, y: 400), on: c.page, font: NSFont(name: "Helvetica", size: 20)!, color: .black)
            c.gesture { c.file.add(box, to: c.page, name: "Add") }
            let at = box.bounds, mid = CGPoint(x: at.midX, y: at.midY)
            c.gesture { c.mouse(at: mid) }
            check(c.editor == nil && c.canvas.selected?.annotation === box && box.bounds == at, "mouse1f: a click with Select picks the box")
            c.mouse(at: mid, clicks: 2)
            check(c.editor?.string == "Free text" && c.ws.tool == .browse && !c.canvas.isDragging, "mouse1f: a double-click opens its editor")
            c.gesture { c.editor?.string = "Changed"; c.canvas.commitEditor() }
            check(box.contents == "Changed" && c.editor == nil && box.shouldDisplay, "mouse1f: and changes the text")
            c.undo()
            check(box.contents == "Free text" && c.annotations.count == 1, "mouse1f: undo")
            c.gesture { c.mouse(at: mid, drag: CGVector(dx: 60, dy: 90)) }
            check(near(box.bounds, at, dx: 60, dy: 90), "mouse1f: dragging still moves it (\(at) -> \(box.bounds))")
            // guides work on any page
            let x = c.page.bounds(for: .cropBox).midX, from = CGPoint(x: box.bounds.midX, y: box.bounds.midY)
            c.gesture { c.mouse(at: from, drag: CGVector(dx: x - box.bounds.midX - 3, dy: 47)) }
            check(abs(box.bounds.midX - x) < 0.01, "mouse1f: a box catches on the middle of the page")
        }
        // 1c. characters the font lacks still show, next to those it has
        do {
            let c = Rig(doc()), font = NSFont(name: "Helvetica", size: 20)!
            func ink(_ s: String) -> Int {
                let b = Annotate.textBox(s, topLeft: CGPoint(x: 100, y: 400), on: c.page, font: font, color: .black)
                c.page.addAnnotation(b); defer { c.page.removeAnnotation(b) }
                return c.ink(in: b.bounds.insetBy(dx: -2, dy: -2))
            }
            let known = ink("done"), both = ink("done 漢字")
            check(known > 20 && both > known + 40, "mouse1c: text with characters outside the font is drawn whole (\(known), \(both))")
        }

        // 1d. a box from a saved and reopened file: new text stays on one line, no coloured ground, wrapped text keeps its width
        for wide in [false, true] {
            let first = doc(), page0 = first.page(at: 0)!, font = NSFont(name: "Helvetica", size: 14)!
            let old = "Hallo Welt"
            page0.addAnnotation(Annotate.textBox(old, topLeft: CGPoint(x: 100, y: 400), on: page0, font: font, color: .black))
            if wide {                                                     // as other apps write it: long text in a narrow box
                page0.annotations.forEach(page0.removeAnnotation)
                let a = PDFAnnotation(bounds: CGRect(x: 100, y: 340, width: 120, height: 60), forType: .freeText, withProperties: nil)
                Annotate.style(a, text: "A long sentence that this box has wrapped", font: font, color: .black); page0.addAnnotation(a)
            }
            guard let data = first.dataRepresentation(), let again = PDFDocument(data: data) else { check(false, "mouse1d: reopened"); continue }
            let c = Rig(again); c.ws.tool = .text
            guard let a = c.page.annotations.first(where: { $0.type == "FreeText" }) else { check(false, "mouse1d: box after reopening"); continue }
            let was = a.bounds, at = CGPoint(x: was.midX, y: was.midY)
            c.gesture { c.mouse(at: at, clicks: 1) }; c.gesture { c.mouse(at: at, clicks: 2) }
            guard let e = c.editor else { check(false, "mouse1d: double-click opens the reopened box"); continue }
            e.insertText((a.contents ?? "") + "!", replacementRange: NSRange(location: 0, length: (e.string as NSString).length))
            c.gesture { c.canvas.commitEditor() }
            guard let new = c.page.annotations.first(where: { $0.type == "FreeText" }) else { check(false, "mouse1d: box after the edit"); continue }
            let rows = (new.contents ?? "").components(separatedBy: "\n").count
            if wide { check(rows > 1 && new.bounds.width < 130, "mouse1d: wrapped text keeps its width (\(rows) lines, \(new.bounds.width))") }
            else { check(new.contents == old + "!", "mouse1d: short text stays on one line (\(new.contents ?? "-"))") }
            check(new !== a && new.color.alphaComponent == 0, "mouse1d: no coloured ground appears (\(new.color.alphaComponent))")
        }

        // 4. arrows nudge the selected box (the redone box is not canvas-selected: select by click)
        r.mouse(at: CGPoint(x: ref.midX + 40, y: ref.midY - 30))
        check(r.canvas.selected?.annotation === moved, "mouse4: click on the box selects it")
        let b0 = moved!.bounds
        r.gesture { r.key(124, "\u{F703}") }
        check(abs(moved!.bounds.minX - b0.minX - 1) < 0.01 && moved!.bounds.minY == b0.minY, "mouse4: Right nudges 1 pt")
        r.gesture { r.key(125, "\u{F701}", flags: .shift) }
        check(abs(moved!.bounds.minY - (b0.minY - 10)) < 0.01, "mouse4: Shift-Down nudges 10 pt")
        r.undo(); r.undo()
        check(moved!.bounds == b0, "mouse4: undo restores both nudges")
        r.redo()
        check(abs(moved!.bounds.minX - b0.minX - 1) < 0.01, "mouse4: redo reapplies the nudge")
        // arrows on a picked line (no annotation yet) place the moved box
        r = Rig(doc()); r.ws.tool = .text
        r.mouse(at: onLine)
        r.gesture { r.key(126, "\u{F700}", flags: .shift) }
        check(r.boxes.count == 1 && near(r.boxes[0].bounds, ref, dy: 10), "mouse4: Shift-Up on a picked line moves it 10 pt")

        // 2b. repeated double-click (clicks 1 then 2) + Return on the same spot opens the editor every time
        r = Rig(doc()); r.ws.tool = .text
        var opened = 0
        for _ in 0..<4 {
            r.mouse(at: onLine); r.mouse(at: onLine, clicks: 2)
            if r.editor?.string == line { opened += 1 }
            r.key(36, "\r", to: r.editor)
        }
        check(opened == 4 && r.editor == nil && r.annotations.isEmpty, "mouse2b: 4 of 4 double-click/Return cycles open the editor, no change left (\(opened))")

        // 2. double-click edits inline, typing replaces, Return commits
        r = Rig(doc()); r.ws.tool = .text
        r.gesture { r.mouse(at: onLine, clicks: 2) }
        check(r.editor != nil && r.editor?.string == line, "mouse2: double-click opens the inline editor on the line")
        r.editor?.insertText("Replaced words", replacementRange: NSRange(location: NSNotFound, length: 0))
        r.gesture { r.key(36, "\r", to: r.editor) }
        check(r.editor == nil && r.boxes.count == 1 && r.boxes[0].contents == "Replaced words" && r.covers.count == 1, "mouse2: typing replaces the text and Return commits")
        check(r.ink(in: lineRect) != inkBefore, "mouse2: page shows the new text (ink differs from the original line)")
        r.undo()
        check(r.annotations.isEmpty && r.ink(in: lineRect) == inkBefore, "mouse2: undo restores the original line")
        r.redo()
        check(r.boxes.first?.contents == "Replaced words", "mouse2: redo reapplies the edit")

        // 3. Option-drag duplicates: the original stays, a copy appears; again on the box gives a second copy
        r = Rig(doc()); r.ws.tool = .text
        r.gesture { r.mouse(at: onLine, drag: CGVector(dx: 0, dy: -60), flags: .option) }
        check(r.boxes.count == 1 && r.covers.isEmpty && near(r.boxes[0].bounds, ref, dy: -60) && r.ink(in: lineRect) == inkBefore,
              "mouse3: Option-drag on a line leaves the original and adds a copy")
        r.undo()
        check(r.annotations.isEmpty, "mouse3: undo removes the copy")
        r.redo()
        let copyAt = r.boxes[0].bounds
        r.gesture { r.mouse(at: CGPoint(x: copyAt.midX, y: copyAt.midY), drag: CGVector(dx: 0, dy: -40), flags: .option) }
        check(r.boxes.count == 2 && near(r.boxes[0].bounds, copyAt) && near(r.boxes[1].bounds, copyAt, dy: -40), "mouse3: Option-drag on a text box duplicates it")
        r.undo()
        check(r.boxes.count == 1, "mouse3: undo removes the second copy")

        // 5. Delete hides the picked line (cover only)
        r = Rig(doc()); r.ws.tool = .text
        r.mouse(at: onLine)
        r.gesture { r.key(51, "\u{7f}") }
        check(r.covers.count == 1 && r.boxes.isEmpty && r.ink(in: lineRect) == 0, "mouse5: Delete covers the line (no text box)")
        r.undo()
        check(r.annotations.isEmpty && r.ink(in: lineRect) == inkBefore, "mouse5: undo brings the line back")
        r.redo()
        check(r.covers.count == 1 && r.ink(in: lineRect) == 0, "mouse5: redo hides it again")
    }

    // MARK: Redaction

    private static func redact(_ check: (Bool, String) -> Void) {
        let r = Rig(doc())
        r.ws.tool = .redact
        let empty = CGRect(x: 100, y: 300, width: 100, height: 40)
        r.gesture { r.mouse(at: empty.origin, drag: CGVector(dx: empty.width, dy: empty.height)) }
        var marks = Redactor.marks(on: r.page)
        check(marks.count == 1 && near(marks[0].bounds, empty), "mouse6: dragging with the Redact tool creates a mark")
        r.undo()
        check(Redactor.marks(on: r.page).isEmpty, "mouse6: undo removes the mark")
        r.redo()
        marks = Redactor.marks(on: r.page)
        let mark = marks[0]
        // drag the mark onto the text line: down inside the mark moves it
        let d = CGVector(dx: lineRect.minX - 4 - empty.minX, dy: lineRect.minY - 6 - empty.minY)
        r.gesture { r.mouse(at: CGPoint(x: empty.midX, y: empty.midY), drag: d) }
        check(Redactor.marks(on: r.page).count == 1 && near(mark.bounds, empty, dx: d.dx, dy: d.dy), "mouse6: dragging the mark moves it (no second mark)")
        check(Redactor.covers(lineRect.insetBy(dx: 40, dy: 4), on: r.page), "mouse6: the moved mark covers the text")
        let t = Date()
        r.gesture { _ = try? r.file.applyRedactionsNow(dpi: 150) }
        let after = r.file.pdf.page(at: 0)
        check(Redactor.pending(in: r.file.pdf).isEmpty && after != nil && after !== r.page, "mouse6: Apply burns the mark in (page rebuilt)")
        check(!(after?.string ?? "").contains("Invoice") && (after?.string ?? "").contains("Neighbour"), "mouse6: redacted text is gone, neighbour line stays")
        print(String(format: "info mouse6 apply %.1f s", Date().timeIntervalSince(t)))
        r.undo()
        check(r.file.pdf.page(at: 0)?.string?.contains("Invoice") == true && !Redactor.marks(on: r.file.pdf.page(at: 0)!).isEmpty, "mouse6: undo of Apply brings text and mark back")
    }

    // MARK: Shapes

    private static func shapes(_ check: (Bool, String) -> Void) {
        let centre = CGPoint(x: 350, y: 330)
        for fill in [true, false] {
            let r = Rig(doc())
            r.ws.tool = .shape
            r.ws.shape = .rectangle
            r.ws.shapeFill = fill
            r.ws.fillOpacity = 1
            r.ws.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            r.ws.lineWidth = 3
            r.gesture { r.mouse(at: CGPoint(x: 300, y: 300), drag: CGVector(dx: 100, dy: 60)) }
            let squares = r.annotations.filter { $0.type == "Square" }
            let c = r.pixel(centre), edge = r.pixel(CGPoint(x: 300, y: 330))
            let name = fill ? "mouse7" : "mouse7 (no fill)"
            check(squares.count == 1 && near(squares[0].bounds, CGRect(x: 300, y: 300, width: 100, height: 60)), "\(name): drag creates a rectangle")
            check(edge.r > 200 && edge.g < 80 && edge.b < 80, "\(name): outline is drawn in the colour")
            if fill {
                check(c.r > 200 && c.g < 60 && c.b < 60, "mouse7: centre pixel has the fill colour")
                r.undo()
                check(r.annotations.isEmpty && r.pixel(centre).g > 240, "mouse7: undo removes the shape")
                r.redo()
                check(r.pixel(centre).r > 200 && r.pixel(centre).g < 60, "mouse7: redo restores the fill")
            } else {
                check(c.r > 240 && c.g > 240 && c.b > 240, "mouse7 (no fill): centre stays empty")
            }
        }
    }
}
