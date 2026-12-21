import AppKit
import PDFKit
import SwiftUI

/// The option bars and the tool palette fit every window width; the palette folds away and clears the system Dock.
@MainActor
enum SelfTestBars {
    static func run(_ check: @escaping (Bool, String) -> Void) async {
        let file = PDFFile(document: SelfTest.makeSamplePDF()), ws = Workspace(file: file)
        func size(_ v: some View, _ width: CGFloat) -> CGSize { NSHostingController(rootView: v).sizeThatFits(in: CGSize(width: width, height: 900)) }
        for tool in Tool.allCases {
            ws.tool = tool
            for width in [CGFloat(480), 560, 700, 900] {
                let s = size(ContextBar(ws: ws), width)
                check(s.width <= width + 0.5 && s.height < 170, "bars \(tool.rawValue): options fit \(Int(width)) pt (\(Int(s.width)) x \(Int(s.height)))")
            }
        }
        let new = PDFFile(), body = TextBody(new, paper: SizeMatch.defaultPaper, draft: nil), writing = Workspace(file: new)
        writing.tool = .write
        check(writing.tool == .write && new.body === body, "bars Write: a new document is being written")
        for selected in [false, true] {
            writing.hasSelectedAnnotation = selected
            for width in [CGFloat(480), 560, 700, 900] {
                let s = size(ContextBar(ws: writing), width)
                check(s.width <= width + 0.5 && s.height > 30 && s.height < 170, "bars Write\(selected ? " with a picture" : ""): options fit \(Int(width)) pt (\(Int(s.width)) x \(Int(s.height)))")
            }
        }
        check(size(ToolDock(ws: writing), 520).width <= 520.5, "bars Write: the palette fits the narrowest window beside the widest sidebar")
        check(size(ToolDock(ws: ws), 480).width <= 480.5, "bars: the palette fits the narrowest window")
        check(DockClearance.space(gap: 0, dockHeight: nil) == DockClearance.normal && DockClearance.space(gap: 0, dockHeight: 71) >= 80
              && DockClearance.space(gap: 400, dockHeight: 71) == DockClearance.normal, "bars: extra room only where a hiding Dock can cover the palette")
        if let dir = ProcessInfo.processInfo.environment["PAPYR_SHOTS"] { await shots(dir) }
    }

    /// Pictures of the real window (kept far off the screen).
    private static func shots(_ dir: String) async {
        let old = UserDefaults.standard.bool(forKey: ToolDock.foldedKey)
        defer { UserDefaults.standard.set(old, forKey: ToolDock.foldedKey) }
        for (dark, width, written) in [(false, 1120.0, false), (true, 1120, false), (false, 760, false), (false, 1120, true), (true, 1120, true), (false, 760, true), (true, 760, true)] {
            let file = written ? PDFFile() : PDFFile(document: SelfTest.makeSamplePDF())
            file.isNew = false                                      // never the draft of this Mac's user
            if written { TextBody(file, paper: SizeMatch.defaultPaper, draft: nil).setText(NSAttributedString(string: String(repeating: "Written text under the bars. ", count: 120), attributes: WriteTextView.plain)) }
            let window = NSWindow(contentRect: NSRect(x: -7000, y: -6000, width: width, height: 640), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = NSHostingView(rootView: ContentView(file: file, url: nil))
            window.setFrame(NSRect(x: -7000, y: -6000, width: width, height: 640), display: true)
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(700))
            guard let ws = Workspace.registry.allObjects.first(where: { $0.file === file }) else { continue }
            func shot(_ name: String) async {
                try? await Task.sleep(for: .milliseconds(650))
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", "\(dir)/bars \(Int(width)) \(dark ? "dark" : "light") \(name).png"]
                try? p.run(); p.waitUntilExit()
            }
            UserDefaults.standard.set(false, forKey: ToolDock.foldedKey)
            if written {
                ws.tool = .write; await shot("write")
                ws.canvas?.placeImage(NSImage(size: NSSize(width: 200, height: 120), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true })
                await shot("write picture")
                if let c = ws.canvas, let s = c.selected {                                      // in the middle of a drag, on a guide
                    let at = CGPoint(x: s.annotation.bounds.midX, y: s.annotation.bounds.midY)
                    func event(_ type: NSEvent.EventType, _ dx: CGFloat, _ dy: CGFloat) -> NSEvent {
                        NSEvent.mouseEvent(with: type, location: c.convert(c.convert(CGPoint(x: at.x + dx, y: at.y + dy), from: s.page), to: nil), modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    }
                    c.mouseDown(with: event(.leftMouseDown, 0, 0))
                    c.mouseDragged(with: event(.leftMouseDragged, 2, 60)); c.mouseDragged(with: event(.leftMouseDragged, 2, 120))
                    await shot("write guide")
                    c.mouseUp(with: event(.leftMouseUp, 2, 120))
                }
                window.orderOut(nil)
                continue
            }
            for tool in Tool.allCases { ws.tool = tool; await shot(tool.rawValue) }
            ws.tool = .browse
            UserDefaults.standard.set(true, forKey: ToolDock.foldedKey)
            await shot("folded")
            window.orderOut(nil)
        }
    }
}
