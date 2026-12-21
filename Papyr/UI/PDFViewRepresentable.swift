import SwiftUI
import PDFKit

struct PDFViewRepresentable: NSViewRepresentable {
    let workspace: Workspace

    func makeNSView(context: Context) -> CanvasView {
        let v = CanvasView()
        v.workspace = workspace
        workspace.canvas = v
        v.document = workspace.file.pdf
        v.configure()
        if workspace.tool == .write { v.toolChanged() }
        NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: v, queue: .main) { [weak workspace, weak v] _ in
            MainActor.assumeIsolated {
                guard let workspace, let v, let page = v.currentPage else { return }
                workspace.currentPage = workspace.file.pdf.index(for: page)
            }
        }
        return v
    }

    func updateNSView(_ nsView: CanvasView, context: Context) {}
}
