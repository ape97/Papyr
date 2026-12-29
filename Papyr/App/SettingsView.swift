import SwiftUI

/// Minimal preferences: background text recognition and the remembered save answer.
struct SettingsView: View {
    @AppStorage(AutoOCR.defaultsKey) private var autoOCR = true
    @State private var resetDone = false

    var body: some View {
        Form {
            Toggle("Recognize text automatically", isOn: $autoOCR)
            Text("Scanned pages get a searchable text layer in the background. Your file only changes when you save.")
                .font(.caption).foregroundStyle(.secondary)
            Button(resetDone ? "Save choice reset" : "Reset default save choice") {
                UserDefaults.standard.removeObject(forKey: "saveChoice"); resetDone = true
            }.disabled(resetDone)
            UpdateSettings()
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}
