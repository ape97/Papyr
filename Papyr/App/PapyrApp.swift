import SwiftUI
import PDFKit

struct PapyrApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @FocusedValue(\.workspace) private var ws

    init() { UpdateCheck.handleCommandLine() }

    var body: some Scene {
        Window("Welcome", id: "welcome") { WelcomeView() }
            .windowResizability(.contentSize)
        DocumentGroup(newDocument: { PDFFile() }) { config in
            ContentView(file: config.document, url: config.fileURL).id(ObjectIdentifier(config.document))
        }
        .defaultSize(width: 1120, height: 800)
        .commands {
            CommandMenu("Tools") {
                ForEach(ws?.tools ?? Tool.allCases.filter { $0 != .write }) { tool in
                    Button(tool.title) { ws?.tool = tool }.keyboardShortcut(KeyEquivalent(tool.shortcut), modifiers: [])
                        .disabled(ws == nil)
                }
                Divider()
                Button("Page Tools…") { ws?.showToolGrid = true }.keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(ws == nil || ws?.file.pdf.isLocked == true)
                ForEach(PageToolInfo.all) { info in
                    Button(info.title + "…") { ws?.pageTool = info.tool }.disabled(ws.map { PageToolInfo.blocker($0.file) != nil } ?? true)
                }
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { PapyrApp.undo(ws, redo: false) }.keyboardShortcut("z", modifiers: .command)
                Button("Redo") { PapyrApp.undo(ws, redo: true) }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button("Close") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w", modifiers: .command)
                Button("Save…") { ws?.requestSave() }.keyboardShortcut("s", modifiers: .command).disabled(ws == nil)
            }
            CommandGroup(replacing: .printItem) {
                Button("Print…") { if let ws { Actions.print(ws) } }.keyboardShortcut("p", modifiers: .command).disabled(ws == nil)
            }
            CommandGroup(after: .importExport) {
                Button("Share…") { if let ws { ShareActions.share(ws) } }.disabled(ws == nil)
                Button("Insert Pages…") { if let ws { Actions.insertFile(ws, after: ws.currentPage) } }.disabled(ws == nil)
                Button("Recognize Text") { ws?.recognizeText() }.disabled(ws == nil)
                Button("Save a Copy…") { if let ws { Actions.saveCopy(ws) } }.disabled(ws == nil)
                Button("Document Info…") { ws?.showMetadataSheet = true }.keyboardShortcut("i", modifiers: .command).disabled(ws == nil)
            }
            CommandGroup(before: .toolbar) {
                Button("Zoom In") { ws?.canvas?.zoomIn(nil) }.keyboardShortcut("+", modifiers: .command).disabled(ws == nil)
                Button("Zoom Out") { ws?.canvas?.zoomOut(nil) }.keyboardShortcut("-", modifiers: .command).disabled(ws == nil)
                Button("Actual Size") { ws?.canvas?.actualSize() }.keyboardShortcut("0", modifiers: .command).disabled(ws == nil)
                Button("Zoom to Fit") { ws?.canvas?.zoomToFit() }.keyboardShortcut("9", modifiers: .command).disabled(ws == nil)
                Divider()
                Picker("Page Display", selection: Binding(get: { ws?.displayMode ?? .singlePageContinuous }, set: { ws?.displayMode = $0 })) {
                    Text("Single Page").tag(PDFDisplayMode.singlePage)
                    Text("Continuous").tag(PDFDisplayMode.singlePageContinuous)
                    Text("Two Pages").tag(PDFDisplayMode.twoUp)
                }.disabled(ws == nil)
                Divider()
                Button("Next Page") { ws?.canvas?.goToNextPage(nil) }.keyboardShortcut(.downArrow, modifiers: .command).disabled(ws == nil)
                Button("Previous Page") { ws?.canvas?.goToPreviousPage(nil) }.keyboardShortcut(.upArrow, modifiers: .command).disabled(ws == nil)
                Button("Go to Page…") { ws?.showGoToPage = true }.keyboardShortcut("g", modifiers: [.command, .option]).disabled(ws == nil)
                Divider()
            }
            CommandGroup(after: .newItem) {
                LibraryCommand()
                WelcomeCommand()
            }
            CommandGroup(after: .appInfo) {
                UpdateCommand()
                Button("Make Papyr the Default PDF App") { Actions.makeDefaultPDFApp(ws) }
            }
        }
        Window("PDF Library", id: "library") { LibraryView() }
            .defaultSize(width: 900, height: 640)
        Settings { SettingsView() }
    }
}

extension PapyrApp {
    /// Text being typed gets its own undo; everything else uses the document history.
    @MainActor static func undo(_ ws: Workspace?, redo: Bool) {
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.isEditable, let um = tv.undoManager, redo ? um.canRedo : um.canUndo {
            redo ? um.redo() : um.undo(); return
        }
        guard let h = ws?.file.history else { return }
        redo ? h.redo() : h.undo()
    }
}

struct WelcomeCommand: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Show Welcome Window") { WelcomeState.userRequested = Date(); openWindow(id: "welcome") }
            .keyboardShortcut("0", modifiers: [.command, .shift])
    }
}

struct LibraryCommand: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Show PDF Library") { openWindow(id: "library") }.keyboardShortcut("l", modifiers: [.command, .shift])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirty = MainActor.assumeIsolated {
            for ws in Workspace.registry.allObjects {   // text still being typed becomes an edit first
                ws.canvas?.commitEditor()
                ws.window?.makeFirstResponder(nil)
            }
            return Workspace.registry.allObjects.first { w in w.dirty && w.discardedAt != w.file.changeCount }
        }
        guard let ws = dirty else {
            // "Don't Save" before an update takes effect now: drafts of thrown away documents are not offered again.
            MainActor.assumeIsolated {
                for ws in Workspace.registry.allObjects where ws.file.isDirty && ws.discardedAt == ws.file.changeCount { ws.file.markSaved() }
            }
            return .terminateNow
        }
        MainActor.assumeIsolated {
            ws.window?.makeKeyAndOrderFront(nil)
            ws.quitAfterSave = true
            ws.showSaveSheet = true
        }
        return .terminateCancel
    }

    /// No file dialog and no empty document at launch: the welcome window is the start screen.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { Demo.prepare() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { DragOut.cleanup() }
        if ProcessInfo.processInfo.environment["PAPYR_SELFTEST"] != nil { SelfTest.run() }
        MainActor.assumeIsolated { Demo.start() }
        MainActor.assumeIsolated { UpdateCheck.shared.start() }
        // Once a document window shows up the start screen has done its job.
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            guard let win = note.object as? NSWindow, NSDocumentController.shared.document(for: win) != nil else { return }
            MainActor.assumeIsolated { WelcomeState.closeAutoShown() }
        }
    }
}
