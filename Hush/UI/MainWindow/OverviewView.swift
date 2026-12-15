import SwiftUI

struct OverviewView: View {
    let appState: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerCard
                statusGrid
                phaseNoteCard
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .navigationTitle("Overview")
    }

    private var headerCard: some View {
        HStack(spacing: 16) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.tint)

            VStack(alignment: .leading, spacing: 4) {
                Text("Hush")
                    .font(.title2.weight(.semibold))
                Text("Local AI dictation for Apple Silicon")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            StatusBadge(status: appState.status)
        }
        .padding(16)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var statusGrid: some View {
        GroupBox("Application Shell") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("Lifecycle")
                        .foregroundStyle(.secondary)
                    Text(appState.status.detail)
                }
                GridRow {
                    Text("Close Window (⌘W)")
                        .foregroundStyle(.secondary)
                    Text("Closes this window while Hush stays active in the menu bar.")
                }
                GridRow {
                    Text("Quit App (⌘Q)")
                        .foregroundStyle(.secondary)
                    Text("Stops app resources and exits Hush completely.")
                }
                GridRow {
                    Text("Planned Runtime")
                        .foregroundStyle(.secondary)
                    Text("macOS 14.0+ · Apple Silicon · On-device speech (upcoming)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        }
    }

    private var phaseNoteCard: some View {
        GroupBox("Speech Diagnostics") {
            HStack(alignment: .center, spacing: 12) {
                Text("Test microphone permissions, local speech model downloads, and on-device transcription.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Open Speech Diagnostics") {
                    appState.selectedSection = .diagnostics
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }
}

private struct StatusBadge: View {
    let status: AppStatus

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(badgeColor)
                .frame(width: 8, height: 8)
            Text(status.label)
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.background, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(.separator, lineWidth: 0.5)
        )
    }

    private var badgeColor: Color {
        switch status {
        case .ready:
            return .green
        case .backgroundActive:
            return .blue
        case .terminating:
            return .orange
        }
    }
}
