import AVFoundation
import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Single-active inline audio player controller for Recent dictation clips.
@MainActor
@Observable
final class RecentAudioPlayerController: NSObject, AVAudioPlayerDelegate {
    private(set) var activeRecordID: UUID?
    private(set) var isPlaying: Bool = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    @ObservationIgnored
    private var player: AVAudioPlayer?
    @ObservationIgnored
    private var progressTask: Task<Void, Never>?

    func togglePlay(recordID: UUID, url: URL) {
        if activeRecordID == recordID, let player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
                stopProgressTimer()
            } else {
                player.play()
                isPlaying = true
                startProgressTimer()
            }
            return
        }

        stop()

        do {
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.delegate = self
            newPlayer.prepareToPlay()
            player = newPlayer
            activeRecordID = recordID
            duration = newPlayer.duration
            currentTime = 0
            if newPlayer.play() {
                isPlaying = true
                startProgressTimer()
            }
        } catch {
            stop()
        }
    }

    func seek(recordID: UUID, fraction: Double) {
        guard activeRecordID == recordID, let player, player.duration > 0 else { return }
        let clamped = max(0, min(1, fraction))
        player.currentTime = clamped * player.duration
        currentTime = player.currentTime
    }

    func stop() {
        stopProgressTimer()
        player?.stop()
        player = nil
        activeRecordID = nil
        isPlaying = false
        currentTime = 0
        duration = 0
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let activePlayer = self.player, ObjectIdentifier(activePlayer) == finishedID else { return }
            self.stopProgressTimer()
            self.isPlaying = false
            self.currentTime = 0
            activePlayer.currentTime = 0
        }
    }

    private func startProgressTimer() {
        stopProgressTimer()
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self, let player = self.player else { break }
                self.currentTime = player.currentTime
                self.duration = player.duration
                if !player.isPlaying {
                    self.isPlaying = false
                    break
                }
            }
        }
    }

    private func stopProgressTimer() {
        progressTask?.cancel()
        progressTask = nil
    }
}

struct HistoryPlaceholderView: View {
    var appState: AppState? = nil

    @State private var copiedRowID: UUID?
    @State private var rawVisibleRowIDs: Set<UUID> = []
    @State private var expandedRowIDs: Set<UUID> = []
    @State private var showFavoritesOnly: Bool = false
    @State private var isShowingClearAllConfirmation: Bool = false
    @State private var audioPlayer = RecentAudioPlayerController()

    private static let todayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    private var allRecords: [LastDictationRecord] {
        appState?.recentDictations ?? []
    }

    private var favoriteCount: Int {
        allRecords.filter(\.isFavorite).count
    }

    private var displayedRecords: [LastDictationRecord] {
        showFavoritesOnly ? allRecords.filter(\.isFavorite) : allRecords
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerRow

                if !allRecords.isEmpty && (showFavoritesOnly || favoriteCount > 0) {
                    filterRow
                }

                if displayedRecords.isEmpty {
                    emptyHistoryCard
                } else {
                    VStack(spacing: 12) {
                        ForEach(displayedRecords) { record in
                            recentDictationCard(record)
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
        .onDisappear {
            audioPlayer.stop()
        }
        .confirmationDialog(
            "Clear all recent dictations?",
            isPresented: $isShowingClearAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All", role: .destructive) {
                audioPlayer.stop()
                copiedRowID = nil
                rawVisibleRowIDs.removeAll()
                expandedRowIDs.removeAll()
                showFavoritesOnly = false
                appState?.clearRecentDictations()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes all recent transcripts, including Favorites and any saved .wav audio recordings.")
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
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

            if let appState {
                DoodleCompactButton(
                    title: "Transcribe File",
                    symbol: "doc.badge.plus",
                    accent: DoodleTheme.Colors.surfaceSage,
                    height: 30
                ) {
                    presentFilePicker(appState: appState)
                }

                DoodleCompactButton(
                    title: "Recordings",
                    symbol: "folder",
                    accent: DoodleTheme.Colors.paperWarm,
                    height: 30
                ) {
                    appState.openRecordingsFolder()
                }
                .help("Open saved recordings folder in Finder")
            }

            if !allRecords.isEmpty {
                DoodleCompactButton(
                    title: "Clear All",
                    symbol: "trash",
                    accent: DoodleTheme.Colors.paperWarm,
                    height: 30
                ) {
                    isShowingClearAllConfirmation = true
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            filterPill(title: "All (\(allRecords.count))", isSelected: !showFavoritesOnly) {
                showFavoritesOnly = false
            }
            filterPill(title: "Favorites (\(favoriteCount))", symbol: "star.fill", isSelected: showFavoritesOnly) {
                showFavoritesOnly = true
            }
            Spacer()
        }
        .padding(.horizontal, 2)
    }

    private func filterPill(
        title: String,
        symbol: String? = nil,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isSelected ? DoodleTheme.Colors.orange : DoodleTheme.Colors.ink.opacity(0.55))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(isSelected ? 0.92 : 0.62))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                isSelected ? DoodleTheme.Colors.surfaceButter : DoodleTheme.Colors.paperWarm.opacity(0.75),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(
                        isSelected ? DoodleTheme.Colors.ink.opacity(0.5) : DoodleTheme.Colors.ink.opacity(0.14),
                        lineWidth: isSelected ? 1.25 : 0.9
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func recentDictationCard(_ record: LastDictationRecord) -> some View {
        let isCopied = copiedRowID == record.id
        let trimmedRaw = record.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFinal = record.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let usedScratchThat = VoiceCommandProcessor.containsScratchThat(trimmedRaw) && trimmedRaw != trimmedFinal
        let showingRaw = usedScratchThat && rawVisibleRowIDs.contains(record.id)
        let displayedText = showingRaw ? record.rawText : record.finalText
        let isEmptyFinal = !showingRaw && trimmedFinal.isEmpty
        let isLongText = displayedText.count > 260 || displayedText.components(separatedBy: "\n").count > 4
        let isExpanded = expandedRowIDs.contains(record.id)
        let clipURL = appState?.recordingURL(for: record)

        return DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                // Header row: timestamp + badges + action icons
                HStack(alignment: .center, spacing: 8) {
                    Text(formattedTimestamp(record.timestamp))
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.52))
                        .lineLimit(1)

                    if let duration = record.audioDuration, duration > 0 {
                        Text(formatDuration(duration))
                            .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.5))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DoodleTheme.Colors.paperWarm, in: Capsule())
                    }

                    if usedScratchThat {
                        Button {
                            if showingRaw {
                                rawVisibleRowIDs.remove(record.id)
                            } else {
                                rawVisibleRowIDs.insert(record.id)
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

                    Spacer(minLength: 6)

                    if let appState {
                        HStack(spacing: 6) {
                            // Copy button
                            DoodleCompactButton(
                                title: isCopied ? "Copied!" : "Copy",
                                symbol: isCopied ? "checkmark" : "doc.on.doc",
                                accent: isCopied ? DoodleTheme.Colors.mint.opacity(0.45) : DoodleTheme.Colors.paperWarm,
                                height: 28
                            ) {
                                if !displayedText.isEmpty && appState.copyTextToClipboard(displayedText) {
                                    copiedRowID = record.id
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .seconds(1.5))
                                        if copiedRowID == record.id {
                                            copiedRowID = nil
                                        }
                                    }
                                }
                            }
                            .disabled(displayedText.isEmpty)

                            // Favorite / star toggle
                            rowIconButton(
                                symbol: record.isFavorite ? "star.fill" : "star",
                                tint: record.isFavorite ? DoodleTheme.Colors.orange : DoodleTheme.Colors.ink.opacity(0.56),
                                help: record.isFavorite ? "Remove from Favorites" : "Favorite (keeps audio saved)"
                            ) {
                                appState.toggleFavorite(id: record.id)
                            }

                            // Re-transcribe if audio clip is available
                            if clipURL != nil {
                                rowIconButton(
                                    symbol: "arrow.counterclockwise",
                                    tint: DoodleTheme.Colors.ink.opacity(0.56),
                                    help: "Re-transcribe recording with current model"
                                ) {
                                    appState.retranscribeRecentDictation(id: record.id)
                                }
                            }

                            // Delete single entry
                            rowIconButton(
                                symbol: "trash",
                                tint: DoodleTheme.Colors.ink.opacity(0.5),
                                help: "Delete entry"
                            ) {
                                if audioPlayer.activeRecordID == record.id {
                                    audioPlayer.stop()
                                }
                                appState.deleteRecentDictation(id: record.id)
                            }
                        }
                    }
                }

                // Transcript text with 4-line folding
                if isEmptyFinal {
                    Text("Cleared with \"scratch that\"")
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .italic()
                        .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.45))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(displayedText)
                        .font(.system(size: 14.5, weight: .medium, design: .rounded))
                        .foregroundStyle(DoodleTheme.Colors.ink)
                        .textSelection(.enabled)
                        .lineLimit(isLongText && !isExpanded ? 4 : nil)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if isLongText {
                        Button {
                            if isExpanded {
                                expandedRowIDs.remove(record.id)
                            } else {
                                expandedRowIDs.insert(record.id)
                            }
                        } label: {
                            Text(isExpanded ? "Show less" : "Show more")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .foregroundStyle(HushTheme.brandAccent)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Inline audio player when a recorded clip exists
                if let clipURL {
                    audioPlayerBar(recordID: record.id, url: clipURL, fallbackDuration: record.audioDuration ?? 0)
                }
            }
        }
    }

    private func rowIconButton(
        symbol: String,
        tint: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(DoodleTheme.Colors.paperWarm.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(DoodleTheme.Colors.ink.opacity(0.14), lineWidth: 0.9)
                )
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func audioPlayerBar(recordID: UUID, url: URL, fallbackDuration: TimeInterval) -> some View {
        let isActive = audioPlayer.activeRecordID == recordID
        let playing = isActive && audioPlayer.isPlaying
        let total = (isActive && audioPlayer.duration > 0) ? audioPlayer.duration : fallbackDuration
        let elapsed = isActive ? audioPlayer.currentTime : 0
        let progress = total > 0 ? min(1, max(0, elapsed / total)) : 0

        return HStack(spacing: 10) {
            Button {
                audioPlayer.togglePlay(recordID: recordID, url: url)
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(DoodleTheme.Colors.paperBright)
                    .frame(width: 26, height: 26)
                    .background(HushTheme.brandAccent, in: Circle())
            }
            .buttonStyle(.plain)
            .help(playing ? "Pause recording" : "Play recording")
            .accessibilityLabel(playing ? "Pause recording" : "Play recording")

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(DoodleTheme.Colors.ink.opacity(0.12))
                        .frame(height: 5)
                    Capsule()
                        .fill(HushTheme.brandAccent)
                        .frame(width: max(0, geo.size.width * progress), height: 5)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard geo.size.width > 0 else { return }
                    audioPlayer.seek(recordID: recordID, fraction: location.x / geo.size.width)
                }
            }
            .frame(height: 16)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(formatDuration(elapsed)) of \(formatDuration(total))")

            Text("\(formatDuration(elapsed)) / \(formatDuration(total))")
                .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.55))
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(DoodleTheme.Colors.paperWarm.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(DoodleTheme.Colors.ink.opacity(0.1), lineWidth: 0.9)
        )
    }

    private var emptyHistoryCard: some View {
        let shortcut = appState?.primaryHotkeyBinding.displayString ?? HotkeyBinding.defaultPrimary.displayString

        return DoodlePanel(background: DoodleTheme.Colors.paperBright, padding: 28) {
            VStack(spacing: 12) {
                Image(systemName: showFavoritesOnly ? "star" : "clock.arrow.circlepath")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.65))
                    .frame(width: 56, height: 56)
                    .background(DoodleTheme.Colors.surfaceButter, in: Circle())

                Text(showFavoritesOnly ? "No favorites yet" : "No recent dictations yet")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink)

                Text(showFavoritesOnly
                     ? "Star any transcription to pin it here and keep its audio clip saved."
                     : "Press \(shortcut) anywhere to dictate. Your recent transcripts and audio clips will stay saved right here on your Mac.")
                    .font(.system(size: 13.5, weight: .medium, design: .rounded))
                    .foregroundStyle(DoodleTheme.Colors.ink.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    private func presentFilePicker(appState: AppState) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = AudioFileTranscriber.supportedContentTypes
        panel.message = "Choose an audio file to transcribe locally on this Mac."
        if panel.runModal() == .OK, let url = panel.url {
            appState.transcribeAudioFile(at: url)
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private func formattedTimestamp(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return "Today, " + Self.todayTimeFormatter.string(from: date)
        }
        return Self.dateTimeFormatter.string(from: date)
    }
}
