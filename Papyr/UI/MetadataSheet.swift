import SwiftUI

/// Document Info: edit title/author/subject/keywords/creator, see facts about the file, or remove all metadata.
struct MetadataSheet: View {
    @Bindable var ws: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var original = DocumentMetadata()
    @State private var title = ""
    @State private var author = ""
    @State private var subject = ""
    @State private var keywords = ""
    @State private var creator = ""
    @State private var confirmStrip = false

    private var edited: DocumentMetadata {
        var m = original
        m.title = title; m.author = author; m.subject = subject; m.creator = creator
        let typed = DocumentMetadata.parseKeywords(keywords)
        // Untouched text keeps the stored list (it may contain commas inside one keyword).
        if typed != DocumentMetadata.parseKeywords(original.keywords.joined(separator: ", ")) { m.keywords = typed }
        return m
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Document Info").font(.headline)
            Form {
                Section {
                    TextField("Title", text: $title)
                    TextField("Author", text: $author)
                    TextField("Subject", text: $subject)
                    TextField("Keywords", text: $keywords, prompt: Text("Comma separated"))
                    TextField("Creator", text: $creator)
                }
                Section {
                    fact("Pages", String(original.pageCount))
                    fact("Page size", original.pageSizeText)
                    fact("PDF version", original.version)
                    fact("Encrypted", original.isEncrypted ? String(localized: "Yes") : String(localized: "No"))
                    fact("File size", original.fileSize.map { Compression.describe($0) } ?? String(localized: "Not saved yet"))
                    fact("Created", original.created.map(Self.date) ?? "–")
                    fact("Modified", original.modified.map(Self.date) ?? "–")
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Remove All Metadata…", role: .destructive) { confirmStrip = true }
                Spacer()
                Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Button("Done") { done() }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 460, height: 560)
        .onAppear(perform: load)
        .confirmationDialog("Remove all metadata?", isPresented: $confirmStrip, titleVisibility: .visible) {
            Button("Remove All Metadata", role: .destructive) { strip() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Title, author, keywords, dates and annotation authors are removed when you save. You can undo this.")
        }
    }

    private func fact(_ label: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent(label) { Text(value).foregroundStyle(.secondary).textSelection(.enabled) }
    }

    private static func date(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .shortened) }

    private func load() {
        original = DocumentMetadata.read(from: ws.file)
        title = original.title; author = original.author; subject = original.subject
        keywords = original.keywords.joined(separator: ", "); creator = original.creator
    }

    private func done() {
        ws.file.setMetadata(edited)
        close()
    }

    private func strip() {
        ws.file.stripMetadata()
        close()
        ws.show(String(localized: "All metadata removed. Save to keep this."))
    }

    private func close() {
        ws.showMetadataSheet = false
        dismiss()
    }
}
