import SwiftUI
import PDFKit

/// "3 / 120": small glass chip bottom-left of the canvas; click to jump to a page.
struct PageChip: View {
    let ws: Workspace

    var body: some View {
        Button { ws.showGoToPage = true } label: {
            Text("\(ws.currentPage + 1) / \(ws.pageCount)").font(.callout).monospacedDigit()
                .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: .capsule)
        .help("Go to Page…")
        .accessibilityLabel("Page \(ws.currentPage + 1) of \(ws.pageCount). Go to page")
    }
}

struct FormHint: View {
    var body: some View {
        Label("Fill in the form fields directly", systemImage: "list.bullet.rectangle")
            .font(.callout).padding(.horizontal, 12).padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
    }
}

struct GoToPageSheet: View {
    let ws: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    private var number: Int? { Int(text.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        VStack(spacing: 14) {
            Text("Go to Page").font(.headline)
            HStack {
                TextField("Page", text: $text).frame(width: 80).multilineTextAlignment(.trailing).onSubmit(go)
                Text("of \(ws.pageCount)").foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Go", action: go).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(number == nil)
            }
        }
        .padding(22)
        .onAppear { text = "\(ws.currentPage + 1)" }
    }

    private func go() {
        guard let n = number else { return }
        ws.goTo(pageNumber: n)
        dismiss()
    }
}

/// One entry of the document outline (table of contents).
struct OutlineNode: Identifiable {
    let id = UUID()
    let title: String
    let destination: PDFDestination?
    let children: [OutlineNode]?

    static func tree(of outline: PDFOutline?) -> [OutlineNode] {
        guard let outline else { return [] }
        return (0..<outline.numberOfChildren).compactMap { outline.child(at: $0) }.map { child in
            let kids = tree(of: child)
            return OutlineNode(title: child.label ?? "", destination: child.destination, children: kids.isEmpty ? nil : kids)
        }
    }
}

struct OutlineList: View {
    let ws: Workspace

    var body: some View {
        let nodes = OutlineNode.tree(of: ws.file.pdf.outlineRoot)
        List(nodes, children: \.children) { node in
            Button { if let d = node.destination { ws.canvas?.go(to: d) } } label: {
                Text(node.title.isEmpty ? "Untitled" : node.title).lineLimit(2)
            }
            .buttonStyle(.plain)
        }
        .listStyle(.sidebar)
    }
}

/// Small unobtrusive chip while scanned pages are recognized in the background.
struct OCRChip: View {
    let done: Int
    let total: Int

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Recognizing text… \(min(done + 1, total))/\(total)").font(.caption).monospacedDigit()
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
        .accessibilityLabel("Recognizing text, page \(min(done + 1, total)) of \(total)")
    }
}
