import SwiftUI
import AppKit

struct SignatureSheet: View {
    @Bindable var ws: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0
    @State private var strokes: [[CGPoint]] = []
    @State private var typed = ""
    @State private var fontName = SignatureStore.scriptFonts.first ?? "Snell Roundhand"
    @State private var photo: CGImage?

    var body: some View {
        VStack(spacing: 16) {
            Picker("", selection: $mode) { Text("Draw").tag(0); Text("Type").tag(1); Text("Image").tag(2) }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
            Group {
                switch mode {
                case 0:
                    SignaturePad(strokes: $strokes)
                        .frame(width: 440, height: 170)
                        .background(RoundedRectangle(cornerRadius: 14).fill(.white))
                        .overlay(alignment: .bottom) { Rectangle().fill(.gray.opacity(0.3)).frame(height: 1).padding(.horizontal, 24).padding(.bottom, 40) }
                        .overlay { if strokes.isEmpty { Text("Sign here with your trackpad or mouse").foregroundStyle(.gray.opacity(0.6)) } }
                case 1:
                    VStack(spacing: 10) {
                        TextField("Your name", text: $typed).textFieldStyle(.roundedBorder).frame(width: 300)
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(SignatureStore.scriptFonts, id: \.self) { f in
                                    Text(typed.isEmpty ? "Your Name" : typed).font(.custom(f, size: 34)).foregroundStyle(Color(nsColor: SignatureStore.ink))
                                        .frame(maxWidth: .infinity, minHeight: 50)
                                        .background(RoundedRectangle(cornerRadius: 10).fill(fontName == f ? Color.accentColor.opacity(0.2) : Color.clear))
                                        .onTapGesture { fontName = f }
                                }
                            }
                        }.frame(width: 440, height: 130)
                    }.frame(height: 170)
                default:
                    VStack(spacing: 10) {
                        if let photo { Image(decorative: photo, scale: 1).resizable().scaledToFit().frame(height: 90) }
                        Button("Choose Photo or Scan…", systemImage: "photo") { choosePhoto() }
                        Text("White paper becomes transparent.").font(.callout).foregroundStyle(.secondary)
                    }.frame(width: 440, height: 170)
                }
            }
            HStack {
                if mode == 0 { Button("Clear") { strokes = [] } }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save and Use") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(24)
        .frame(width: 490)
    }

    private var canSave: Bool { mode == 0 ? strokes.flatMap { $0 }.count > 3 : mode == 1 ? !typed.isEmpty : photo != nil }

    private func choosePhoto() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) { photo = SignatureStore.image(photo: img) }
    }

    private func save() {
        let image: CGImage? = switch mode {
        case 0: SignatureStore.image(strokes: strokes)
        case 1: SignatureStore.image(text: typed, fontName: fontName)
        default: photo
        }
        if let image, let item = SignatureStore.shared.add(image, label: mode == 1 ? typed : "Signature") {
            ws.selectedSignature = item
            ws.tool = .sign
        }
        dismiss()
    }
}

struct SignaturePad: NSViewRepresentable {
    @Binding var strokes: [[CGPoint]]

    func makeNSView(context: Context) -> PadView {
        let v = PadView()
        v.onChange = { strokes = $0 }
        return v
    }

    func updateNSView(_ v: PadView, context: Context) {
        if strokes.isEmpty && !v.strokes.isEmpty { v.strokes = []; v.needsDisplay = true }
    }

    final class PadView: NSView {
        var strokes: [[CGPoint]] = []
        var onChange: (([[CGPoint]]) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with e: NSEvent) { strokes.append([convert(e.locationInWindow, from: nil)]); needsDisplay = true }
        override func mouseDragged(with e: NSEvent) {
            strokes[strokes.count - 1].append(convert(e.locationInWindow, from: nil)); needsDisplay = true
        }
        override func mouseUp(with e: NSEvent) { onChange?(strokes) }
        override func draw(_ dirtyRect: NSRect) {
            SignatureStore.ink.setStroke()
            for s in strokes where s.count > 1 {
                let p = Annotate.smoothPath(s); p.lineWidth = 3; p.stroke()
            }
        }
    }
}
