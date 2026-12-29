import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Remembers which Welcome windows appeared by themselves at launch (those close when a document opens; ones the user asked for stay).
@MainActor
enum WelcomeState {
    static var userRequested: Date?
    private static let autoShown = NSHashTable<NSWindow>.weakObjects()

    static func register(_ window: NSWindow) {
        if Demo.active { return }   // the demo keeps it as launch pad
        if let t = userRequested, Date().timeIntervalSince(t) < 3 { return }
        autoShown.add(window)
    }

    static func closeAutoShown() {
        for w in autoShown.allObjects { w.close() }
        autoShown.removeAllObjects()
    }
}

/// Reports the hosting window once, so the Welcome window can be tracked without relying on SwiftUI's window naming.
private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// What the app shows at launch instead of a file dialog: start something, open something, or pick up where you left off.
struct WelcomeView: View {
    @Environment(\.openWindow) private var openWindow
    @State private var dropping = false
    @State private var isDefault = WelcomeView.isDefaultPDFApp()

    var body: some View {
        VStack(spacing: 26) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
                Text("Papyr").font(.system(size: 30, weight: .semibold, design: .rounded))
                Text("Open a file, start a new document, or drop a file here.").foregroundStyle(.secondary)
            }
            GlassEffectContainer(spacing: 16) {
                HStack(spacing: 16) {
                    tile("Open…", "folder", primary: true) { Self.openPanel(types: PDFFile.readableContentTypes) }
                    tile("New Document", "square.and.pencil") { NSDocumentController.shared.newDocument(nil) }
                }
            }
            recents
            HStack(spacing: 16) {
                Button("PDF Library", systemImage: "square.grid.2x2") { openWindow(id: "library") }.buttonStyle(.borderless)
                if !isDefault {
                    Button("Make Papyr the Default PDF App", systemImage: "checkmark.circle") {
                        Actions.makeDefaultPDFApp(); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { isDefault = Self.isDefaultPDFApp() }
                    }.buttonStyle(.borderless)
                }
            }
            .font(.callout)
            UpdateNotice()
        }
        .padding(34)
        .frame(width: 640)
        .frame(minHeight: 520)
        .background(WindowReader { WelcomeState.register($0) })
        .background(dropping ? Color.accentColor.opacity(0.12) : .clear)
        .overlay { if dropping { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8])).padding(10) } }
        .onReceive(NotificationCenter.default.publisher(for: .papyrDemoOpenWindow)) { note in
            if let id = note.object as? String { openWindow(id: id) }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { LibraryView.open(url) } }
                }
            }
            return true
        }
    }

    private func tile(_ title: LocalizedStringKey, _ symbol: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 28, weight: .light))
                Text(title).font(.callout.weight(.medium))
            }
            .frame(width: 190, height: 110)
            .foregroundStyle(primary ? Color.white : Color.primary)
            .background { if primary { RoundedRectangle(cornerRadius: 20).fill(Color.accentColor.gradient) } }
            .glassEffect(primary ? .clear : .regular, in: .rect(cornerRadius: 20))
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var recents: some View {
        let urls = Array((Demo.active ? Demo.recents : NSDocumentController.shared.recentDocumentURLs).prefix(5))
        if !urls.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Recent").font(.headline)
                ForEach(urls, id: \.self) { url in
                    Button { LibraryView.open(url) } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 22, height: 22)
                            Text(url.lastPathComponent).lineLimit(1)
                            Spacer()
                            Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onDrag { DragOut.providerForFile(url) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @MainActor static func openPanel(types: [UTType]) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { LibraryView.open($0) }
    }

    static func isDefaultPDFApp() -> Bool {
        NSWorkspace.shared.urlForApplication(toOpen: .pdf)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }
}
