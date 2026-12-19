import SwiftUI

struct HistoryPlaceholderView: View {
    var appState: AppState? = nil

    @State private var copiedRowKey: String?
    @State private var rawVisibleRowKeys: Set<String> = []

    private var records: [LastDictationRecord] {
        appState?.recentDictations ?? []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerRow

                if records.isEmpty {
                    emptyHistoryCard
                } else {
                    VStack(spacing: 12) {
                        ForEach(Array(records.enumerated()), id: \.offset) { index, record in
                            recentDictationCard(
                                record,
                                rowKey: rowKey(for: record, index: index)
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 26)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Recent")
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Recent")
                    .font(.system(size: 22, weight: .black, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .lineLimit(1)

                Text("Saved privately on this Mac.")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.62))
            }

            Spacer(minLength: 8)

            if !records.isEmpty {
                DoodleCompactButton(
                    title: "Clear All",
                    symbol: "trash",
                    accent: DoodleTheme.Colors.paperWarm,
                    height: 30
                ) {
                    copiedRowKey = nil
                    rawVisibleRowKeys.removeAll()
                    appState?.clearRecentDictations()
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private func recentDictationCard(_ record: LastDictationRecord, rowKey: String) -> some View {
        let isCopied = copiedRowKey == rowKey
        let trimmedRaw = record.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFinal = record.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only show "Show original" when words were actually deleted using "scratch that".
        let usedScratchThat = VoiceCommandProcessor.containsScratchThat(trimmedRaw) && trimmedRaw != trimmedFinal
        let showingRaw = usedScratchThat && rawVisibleRowKeys.contains(rowKey)
        let displayedText = showingRaw ? record.rawText : record.finalText
        let isEmptyFinal = !showingRaw && trimmedFinal.isEmpty

        return DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 16) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(formattedTimestamp(record.timestamp))
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.52))
                            .lineLimit(1)

                        if usedScratchThat {
                            Button {
                                if showingRaw {
                                    rawVisibleRowKeys.remove(rowKey)
                                } else {
                                    rawVisibleRowKeys.insert(rowKey)
                                }
                            } label: {
                                HStack(spacing: 3.5) {
                                    Image(systemName: showingRaw ? "sparkles" : "quote.opening")
                                        .font(.system(size: 9.5, weight: .bold))
                                    Text(showingRaw ? "Show edited" : "Show original")
                                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                }
                                .foregroundStyle(showingRaw ? HushTheme.brandAccent : DoodleTheme.Colors.ink.opacity(0.62))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    (showingRaw ? DoodleTheme.Colors.surfaceSage : DoodleTheme.Colors.paperWarm),
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                            .help(showingRaw ? "Switch back to the final text" : "Show original spoken words including \"scratch that\"")
                        }
                    }

                    if isEmptyFinal {
                        Text("Cleared with \"scratch that\"")
                            .font(.system(size: 13.5, weight: .medium, design: .rounded))
                            .italic()
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.45))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ViewThatFits(in: .vertical) {
                            Text(displayedText)
                                .font(.system(size: 14.5, weight: .medium, design: .rounded))
                                .foregroundStyle(DoodleTheme.Colors.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)

                            ScrollView(.vertical) {
                                Text(displayedText)
                                    .font(.system(size: 14.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(DoodleTheme.Colors.ink)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.trailing, 8)
                            }
                            .scrollIndicators(.visible)
                        }
                        .frame(maxHeight: 260)
                    }
                }

                if let appState {
                    DoodleCompactButton(
                        title: isCopied ? "Copied!" : "Copy",
                        symbol: isCopied ? "checkmark" : "doc.on.doc",
                        accent: isCopied ? DoodleTheme.Colors.mint.opacity(0.45) : DoodleTheme.Colors.paperWarm,
                        height: 30
                    ) {
                        if !displayedText.isEmpty && appState.copyTextToClipboard(displayedText) {
                            copiedRowKey = rowKey
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.5))
                                if copiedRowKey == rowKey {
                                    copiedRowKey = nil
                                }
                            }
                        }
                    }
                    .disabled(displayedText.isEmpty)
                }
            }
        }
    }

    private var emptyHistoryCard: some View {
        let shortcut = appState?.primaryHotkeyBinding.displayString ?? "⌥ Space"

        return DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 28) {
            VStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                    .frame(width: 56, height: 56)
                    .background(DoodleTheme.Colors.surfaceButter, in: Circle())

                Text("No recent dictations yet")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)

                Text("Press \(shortcut) anywhere to dictate. Your recent transcripts will stay saved right here on your Mac.")
                    .font(.system(size: 13.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    private func rowKey(for record: LastDictationRecord, index: Int) -> String {
        "\(index)-\(record.timestamp.timeIntervalSince1970)-\(record.finalText.prefix(24))"
    }

    private func formattedTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = Calendar.current.isDateInToday(date) ? .none : .short
        formatter.timeStyle = .short
        let prefix = Calendar.current.isDateInToday(date) ? "Today, " : ""
        return prefix + formatter.string(from: date)
    }
}
