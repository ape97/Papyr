import SwiftUI

@main
struct PapyrApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @FocusedValue(\.workspace) private var ws

    var body: some Scene {
        DocumentGroup(newDocument: { PDFFile() }) { config in
            ContentView(file: config.document)
        }
        .defaultSize(width: 1120, height: 800)
        .commands {
            CommandMenu("Tools") {
                ForEach(Tool.allCases) { tool in
                    Button(tool.title) { ws?.tool = tool }.keyboardShortcut(KeyEquivalent(tool.shortcut), modifiers: [])
                        .disabled(ws == nil)
                }
            }
            CommandGroup(after: .importExport) {
                Button("Insert Pages…") { if let ws { Actions.insertFile(ws, after: ws.currentPage) } }.disabled(ws == nil)
                Button("Recognize Text (OCR)") { ws?.recognizeText() }.disabled(ws == nil)
                Button("Save a Copy…") { if let ws { Actions.saveCopy(ws) } }.disabled(ws == nil)
            }
            CommandGroup(after: .appInfo) {
                Button("Make Papyr the Default PDF App") { Actions.makeDefaultPDFApp(ws) }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["PAPYR_SELFTEST"] != nil { SelfTest.run() }
    }
}
