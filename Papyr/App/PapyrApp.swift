import SwiftUI

@main
struct PapyrApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @FocusedValue(\.workspace) private var ws

    var body: some Scene {
        Window("Papyr", id: "welcome") { WelcomeView() }
            .windowResizability(.contentSize)
        DocumentGroup(newDocument: { PDFFile() }) { config in
            ContentView(file: config.document, url: config.fileURL).id(ObjectIdentifier(config.document))
        }
        .defaultSize(width: 1120, height: 800)
        .commands {
            CommandMenu("Tools") {
                ForEach(Tool.allCases) { tool in
                    Button(tool.title) { ws?.tool = tool }.keyboardShortcut(KeyEquivalent(tool.shortcut), modifiers: [])
                        .disabled(ws == nil)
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
            CommandGroup(after: .importExport) {
                Button("Insert Pages…") { if let ws { Actions.insertFile(ws, after: ws.currentPage) } }.disabled(ws == nil)
                Button("Recognize Text (OCR)") { ws?.recognizeText() }.disabled(ws == nil)
                Button("Save a Copy…") { if let ws { Actions.saveCopy(ws) } }.disabled(ws == nil)
            }
            CommandGroup(after: .newItem) {
                LibraryCommand()
                WelcomeCommand()
            }
            CommandGroup(after: .appInfo) {
                Button("Make Papyr the Default PDF App") { Actions.makeDefaultPDFApp(ws) }
            }
        }
        Window("Write", id: "composer") { ComposerView() }
            .defaultSize(width: 760, height: 860)
        Window("PDF Library", id: "library") { LibraryView() }
            .defaultSize(width: 900, height: 640)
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
    var body: some View { Button("Show Welcome Window") { openWindow(id: "welcome") }.keyboardShortcut("0", modifiers: .command) }
}

struct LibraryCommand: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Show PDF Library") { openWindow(id: "library") }.keyboardShortcut("l", modifiers: [.command, .shift])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirty = MainActor.assumeIsolated { Workspace.registry.allObjects.first { w in w.dirty } }
        guard let ws = dirty else { return .terminateNow }
        MainActor.assumeIsolated {
            ws.window?.makeKeyAndOrderFront(nil)
            ws.quitAfterSave = true
            ws.showSaveSheet = true
        }
        return .terminateCancel
    }

    /// No file dialog and no empty document at launch: the welcome window is the start screen.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["PAPYR_SELFTEST"] != nil { SelfTest.run() }
        // Once a document window shows up the start screen has done its job.
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            guard let win = note.object as? NSWindow, NSDocumentController.shared.document(for: win) != nil else { return }
            NSApp.windows.filter { $0.identifier?.rawValue == "welcome" }.forEach { $0.close() }
        }
    }
}
