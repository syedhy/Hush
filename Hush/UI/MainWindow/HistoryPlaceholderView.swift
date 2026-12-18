import SwiftUI

struct HistoryPlaceholderView: View {
    var appState: AppState? = nil

    @State private var rawToggleKeys: Set<String> = []
    @State private var copiedRowKey: String?

    private var records: [LastDictationRecord] {
        appState?.recentDictations ?? []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard

                if records.isEmpty {
                    emptySessionCard
                } else {
                    VStack(spacing: 14) {
                        ForEach(Array(records.enumerated()), id: \.offset) { index, record in
                            recentDictationCard(record, rowKey: rowKey(for: record, index: index))
                        }
                    }
                }

                privacyNoteCard
            }
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 26)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Recent")
    }

    private var headerCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.surfaceBlue, padding: 18) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Recent Dictations")
                        .font(.system(size: 19, weight: .black, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Text(
                        records.isEmpty
                            ? "Your transcripts from this session appear here for quick copying."
                            : "\(records.count) \(records.count == 1 ? "transcript" : "transcripts") saved in this session."
                    )
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if !records.isEmpty {
                    DoodleCompactButton(
                        title: "Clear",
                        symbol: "trash",
                        accent: DoodleTheme.Colors.paperBright,
                        height: 32
                    ) {
                        rawToggleKeys.removeAll()
                        copiedRowKey = nil
                        appState?.clearRecentDictations()
                    }
                }
            }
        }
    }

    private func recentDictationCard(_ record: LastDictationRecord, rowKey: String) -> some View {
        let hasCleanedDiff = record.rawText != record.finalText
        let showingRaw = hasCleanedDiff && rawToggleKeys.contains(rowKey)
        let displayedText = showingRaw ? record.rawText : record.finalText
        let isCopied = copiedRowKey == rowKey

        return DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    OutcomeBadge(outcome: record.outcome)

                    Text(record.timestamp.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.62))
                        .lineLimit(1)

                    if hasCleanedDiff {
                        Button {
                            if rawToggleKeys.contains(rowKey) {
                                rawToggleKeys.remove(rowKey)
                            } else {
                                rawToggleKeys.insert(rowKey)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .bold))
                                Text(showingRaw ? "Original" : "Cleaned")
                                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(DoodleTheme.Colors.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                showingRaw ? DoodleTheme.Colors.paperWarm : DoodleTheme.Colors.surfaceButter,
                                in: Capsule()
                            )
                            .overlay(Capsule().stroke(DoodleTheme.Colors.ink.opacity(0.8), lineWidth: DoodleTheme.Stroke.thin))
                        }
                        .buttonStyle(DoodlePressStyle())
                        .help("Switch between cleaned and original wording")
                    }

                    Spacer(minLength: 8)

                    if let appState {
                        DoodleCompactButton(
                            title: isCopied ? "Copied!" : "Copy",
                            symbol: isCopied ? "checkmark" : "doc.on.doc",
                            accent: isCopied ? DoodleTheme.Colors.mint : DoodleTheme.Colors.surfaceBlue,
                            height: 30
                        ) {
                            if appState.copyTextToClipboard(displayedText) {
                                copiedRowKey = rowKey
                                Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(1.5))
                                    if copiedRowKey == rowKey {
                                        copiedRowKey = nil
                                    }
                                }
                            }
                        }
                    }
                }

                Text(displayedText)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(13)
                    .background(DoodleTheme.Colors.paperWarm, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink.opacity(0.75), lineWidth: DoodleTheme.Stroke.thin)
                    )
            }
        }
    }

    private var emptySessionCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 22) {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(DoodleTheme.Colors.surfaceButter)
                        .frame(width: 48, height: 48)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(DoodleTheme.Colors.ink.opacity(0.85), lineWidth: DoodleTheme.Stroke.thin)
                        )
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("No recent dictations yet")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Text("Press ⌥Space anywhere to dictate. Your transcripts from this session will show up here so you can review or copy them anytime.")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.70))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var privacyNoteCard: some View {
        DoodlePanel(background: DoodleTheme.Colors.surfaceSage, padding: 16) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DoodleTheme.Colors.ink)
                    .frame(width: 36, height: 36)
                    .background(DoodleTheme.Colors.paperBright, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(DoodleTheme.Colors.ink.opacity(0.82), lineWidth: DoodleTheme.Stroke.thin)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Private & Temporary")
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .lineLimit(1)

                    Text("Your voice stays in temporary memory while you speak and is discarded immediately after your text appears. Nothing is written to disk or sent online.")
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.74))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func rowKey(for record: LastDictationRecord, index: Int) -> String {
        "\(index)-\(record.timestamp.timeIntervalSinceReferenceDate)"
    }
}
