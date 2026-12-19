import AppKit
import SwiftUI
import PDFKit

/// In-process evidence for the page-tools UI paths: a hosted sheet frame in an offscreen window (never ordered front,
/// no real input events), Insert File through `Actions.insert`, and Split / Extract Images writing into a temp folder.
@MainActor
enum SelfTestToolsLive {
    typealias Check = (Bool, String) -> Void
    private static let a4 = SelfTestToolsUI.a4, letter = SelfTestToolsUI.letter

    static func run(_ check: Check) async {
        await dismissWhileWorking(check)
        await insertFile(check)
        await saveToFolder(check)
    }

    private static func pump(_ ms: Int = 5) { RunLoop.current.run(until: Date().addingTimeInterval(Double(ms) / 1000)) }

    private static func escape(_ window: NSWindow, _ host: NSView) -> Bool {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                 isARepeat: false, keyCode: 53)!
        return window.performKeyEquivalent(with: e) || host.performKeyEquivalent(with: e)
    }

    // MARK: (a) Escape while working

    /// The real ToolSheetFrame (cancel button + dismiss lock) hosted offscreen; Escape is posted as a key equivalent.
    /// Limit: the SwiftUI sheet window and `.interactiveDismissDisabled`'s value are not reachable headless, so the lock is
    /// proven through its cause (`working` + disabled Cancel/Escape button) and the model, not through a presented sheet.
    private static func dismissWhileWorking(_ check: Check) async {
        let ws = Workspace(file: PDFFile(document: SelfTestToolsUI.doc(Array(repeating: letter, count: 400))))
        let st = ToolSheetState()
        var closed = 0
        let opts = PageSizeForm().options(pages: nil)
        var slowFails = true
        func apply() {
            st.apply(ws, name: "Resize Pages", message: { "\($0)" }, plan: { doc, _ in
                Thread.sleep(forTimeInterval: 0.2)   // deliberately slow step
                if slowFails { throw PageTools.Failure.nothingToDo }
                return try PageTools.resizePlan(doc, opts)
            }, close: { closed += 1; ws.pageTool = nil })
        }
        let frame = ToolSheetFrame(tool: .pageSize, help: "h", ws: ws, st: st, scopes: false, showsPreview: false, apply: apply) { EmptyView() }
        let host = NSHostingView(rootView: frame)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 300)
        window.layoutIfNeeded(); pump(30)

        ws.pageTool = .pageSize
        let handled = escape(window, host)
        pump(30)
        check(handled && ws.pageTool == nil, "sheet live: Escape closes the idle sheet (control: the key path reaches Cancel)")

        ws.pageTool = .pageSize
        apply()
        pump(5)
        check(st.working && ws.toolRunning, "sheet live: apply sets working (400 pages, slow plan)")
        _ = escape(window, host); pump(5)
        check(st.working && ws.pageTool == .pageSize && closed == 0, "sheet live: Escape while working does not close the sheet")
        for _ in 0..<500 where st.working { try? await Task.sleep(for: .milliseconds(10)) }
        check(!st.working && !ws.toolRunning && st.error != nil && ws.pageTool == .pageSize, "sheet live: finished with a message, sheet still open")
        pump(30)
        _ = escape(window, host); pump(30)
        check(ws.pageTool == nil, "sheet live: after completion Escape closes the sheet")

        slowFails = false; ws.pageTool = .pageSize; st.error = nil
        apply(); pump(5)
        _ = escape(window, host)
        for _ in 0..<1000 where st.working { try? await Task.sleep(for: .milliseconds(10)) }
        let all = SelfTestToolsUI.sizes(ws.file.pdf).allSatisfy { PageTools.same($0, a4) }
        check(!st.working && closed == 1 && ws.pageTool == nil && all && ws.file.pdf.pageCount == 400, "sheet live: slow run completes, closes itself once, 400 pages resized")
    }

    // MARK: (b) Insert File

    private static func insertFile(_ check: Check) async {
        let dir = temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("letter.pdf")
        try? SelfTestToolsUI.doc([letter]).dataRepresentation()?.write(to: src)

        func fresh() -> (Workspace, PDFFile) {
            let file = PDFFile(document: SelfTestToolsUI.doc([a4, a4, a4]))
            file.history.groupsByEvent = false
            return (Workspace(file: file), file)
        }
        func insert(_ ws: Workspace) async {
            ws.file.history.beginUndoGrouping()
            Actions.insert(ws, urls: [src], after: 0)
            for _ in 0..<300 where ws.file.pdf.pageCount == 3 { try? await Task.sleep(for: .milliseconds(10)) }
            ws.file.history.endUndoGrouping()
            for _ in 0..<50 where ws.sizeHint == nil { try? await Task.sleep(for: .milliseconds(10)) }
        }
        let (ws, file) = fresh()
        await insert(ws)
        check(file.pdf.pageCount == 4 && PageTools.same(SelfTestToolsUI.sizes(file.pdf)[1], letter), "insert file: Letter PDF lands after page 1 of the A4 document")
        check(ws.sizeHint?.label == "A4" && ws.sizeHint?.pages.count == 1 && ws.sizeHint?.images == false, "insert file: size-mismatch chip offers Match to A4")
        file.history.beginUndoGrouping()
        ws.matchSizes()
        for _ in 0..<300 where ws.toolRunning || ws.sizeHint != nil { try? await Task.sleep(for: .milliseconds(10)) }
        file.history.endUndoGrouping()
        check(ws.sizeHint == nil && file.pdf.pageCount == 4 && SelfTestToolsUI.sizes(file.pdf).allSatisfy { PageTools.same($0, a4) }, "insert file: Match makes all 4 pages A4")
        file.history.undo()
        check(file.pdf.pageCount == 4 && PageTools.same(SelfTestToolsUI.sizes(file.pdf)[1], letter) && file.history.canUndo, "insert file: one undo restores the Letter page (match = one step)")
        file.history.undo()
        check(file.pdf.pageCount == 3 && !file.history.canUndo, "insert file: next undo removes the inserted page")

        let (ws2, file2) = fresh()
        await insert(ws2)
        let before = SelfTestToolsUI.sizes(file2.pdf)
        ws2.sizeHint = nil   // what the chip's dismiss button does
        pump(20)
        check(SelfTestToolsUI.same(SelfTestToolsUI.sizes(file2.pdf), before) && file2.pdf.pageCount == 4, "insert file: dismissing the chip leaves the document untouched")
        file2.history.undo()
        check(file2.pdf.pageCount == 3 && !file2.history.canUndo, "insert file: after dismiss the only undo step is the insert")
    }

    // MARK: (c) Split / Extract Images into a folder

    private static func saveToFolder(_ check: Check) async {
        let root = temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).sorted() }
        func pages(_ n: String) -> Int { PDFDocument(url: out.appendingPathComponent(n))?.pageCount ?? -1 }

        let five = SelfTestToolsUI.doc(Array(repeating: a4, count: 5))
        let ws = Workspace(file: PDFFile(document: five))
        let st = ToolSheetState()
        await st.saveSplit(ws, .every(2), base: "Doc", into: out)
        let first = names()
        check(first == ["Doc (part 1).pdf", "Doc (part 2).pdf", "Doc (part 3).pdf"] && st.doneFolder == out && st.error == nil && !st.working,
              "save split: 3 files with part names \(first)")
        check(first.map(pages) == [2, 2, 1], "save split: parts hold 2, 2 and 1 pages")
        let bytes = first.map { try? Data(contentsOf: out.appendingPathComponent($0)) }
        let st2 = ToolSheetState()
        await st2.saveSplit(ws, .every(2), base: "Doc", into: out)
        let second = names()
        check(second.count == 6 && second.contains("Doc (part 1) 2.pdf") && second.contains("Doc (part 3) 2.pdf") && st2.error == nil,
              "save split: second run adds new names, none overwritten (\(second.count) files)")
        check(first.map { try? Data(contentsOf: out.appendingPathComponent($0)) } == bytes, "save split: first run's files unchanged")
        check(ws.file.pdf.pageCount == 5 && !ws.file.history.canUndo && !ws.file.isDirty, "save split: document untouched, no undo step")

        let jpeg = PageGeometry.jpegBacked({
            let c = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.setFillColor(SelfTestTools.red); c.fill(CGRect(x: 0, y: 0, width: 120, height: 80)); return c.makeImage()!
        }())
        let raw = CGContext(data: nil, width: 50, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        raw.setFillColor(gray: 0.3, alpha: 1); raw.fill(CGRect(x: 0, y: 0, width: 25, height: 30))
        let imgDoc = SelfTestTools.make([
            (a4, { (ctx: CGContext, _: CGSize) in ctx.draw(jpeg, in: CGRect(x: 50, y: 500, width: 240, height: 160)); ctx.draw(raw.makeImage()!, in: CGRect(x: 50, y: 100, width: 100, height: 60)) }),
            (a4, { (_: CGContext, _: CGSize) in }),
        ])
        let wi = Workspace(file: PDFFile(document: imgDoc))
        let img = root.appendingPathComponent("img")
        try? FileManager.default.createDirectory(at: img, withIntermediateDirectories: true)
        func imgNames() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: img.path)) ?? []).sorted() }
        let s3 = ToolSheetState()
        await s3.saveImages(wi, pages: nil, into: img)
        let a = imgNames()
        let sizes = a.compactMap { NSBitmapImageRep(data: (try? Data(contentsOf: img.appendingPathComponent($0))) ?? Data())?.pixelsWide }.sorted()
        check(a.count == 2 && a.contains { $0.hasSuffix(".jpg") } && a.contains { $0.hasSuffix(".png") } && a.allSatisfy { $0.hasPrefix("page-1-") } && sizes == [50, 120] && s3.doneFolder == img,
              "save images: JPEG and PNG written, named by page \(a)")
        let s4 = ToolSheetState()
        await s4.saveImages(wi, pages: nil, into: img)
        let b = imgNames()
        check(b.count == 4 && Set(a).isSubset(of: Set(b)) && b.contains { $0.contains(" 2.") }, "save images: second run adds new names (\(b.count) files)")
        let s5 = ToolSheetState()
        await s5.saveImages(wi, pages: [1], into: img)
        check(s5.error != nil && imgNames() == b && s5.doneFolder == nil, "save images: picture-free page gives a message and writes nothing")
        check(wi.file.pdf.pageCount == 2 && !wi.file.history.canUndo, "save images: document untouched")
        check((try? FileManager.default.contentsOfDirectory(atPath: root.path))?.sorted() == ["img", "out"], "save tools: nothing written outside the chosen folders")
    }

    private static func temp() -> URL {
        let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("papyr-live-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}
