import SwiftUI

struct HistoryPlaceholderView: View {
    var body: some View {
        ContentUnavailableView {
            Label("No Recent Dictations", systemImage: "clock.arrow.circlepath")
        } description: {
            Text("Your recent local transcriptions (up to 100 entries, stored on-device without retaining audio) will appear here once dictation is implemented.")
        }
        .navigationTitle("Recent Dictations")
    }
}
