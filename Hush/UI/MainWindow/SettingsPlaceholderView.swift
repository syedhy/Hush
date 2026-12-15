import SwiftUI

struct SettingsPlaceholderView: View {
    var body: some View {
        Form {
            Section("Dictation") {
                LabeledContent("Trigger Mode") {
                    Text("Push-to-Talk (Planned)")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Default Shortcut") {
                    Text("Right Command (Configurable in upcoming phase)")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Speech & Cleanup") {
                LabeledContent("Local Speech Model") {
                    Text("Parakeet Ultra · On-Device (Planned)")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Filler-Word Cleanup") {
                    Text("Enabled by default (Planned)")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Privacy") {
                LabeledContent("Processing") {
                    Text("100% Offline · Zero Audio Retention")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .frame(minWidth: 420, minHeight: 280)
    }
}
