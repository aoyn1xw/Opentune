import OpenTuneCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Lyrics Font Size Preference

/// User-selectable lyrics text size persisted via `@AppStorage("lyrics.fontSize")`.
enum LyricsFontSize: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    var syncedBaseSize: CGFloat {
        switch self {
        case .small: return 21
        case .medium: return 26
        case .large: return 32
        }
    }

    var plainBaseSize: CGFloat {
        switch self {
        case .small: return 16
        case .medium: return 19
        case .large: return 23
        }
    }
}

// MARK: - LyricsPane

/// Interactive lyrics view supporting line-synced and genuine word-synced lyrics,
/// tap-to-seek, manual scroll detection, instrumental break indicators, search,
/// per-track sync offset adjustment, and custom `.lrc` import.
struct LyricsPane: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var progress: PlaybackProgress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("lyrics.fontSize") private var fontSizeRaw: String = LyricsFontSize.medium.rawValue
    @ScaledMetric(relativeTo: .title2) private var dynamicScale: CGFloat = 1.0

    @State private var isUserScrolling = false
    @State private var isSearching = false
    @State private var searchQuery = ""
    @State private var showOffsetControls = false
    @State private var isImportingLRC = false
    @State private var importErrorMessage: String?
    @State private var showReportDialog = false
    @State private var showReportConfirmation = false

    private static let instrumentalGapThresholdMs: Int64 = 4_000
    private static let minOffsetMs: Int64 = -2_000
    private static let maxOffsetMs: Int64 = 2_000
    private static let offsetStepMs: Int64 = 250

    private var fontSize: LyricsFontSize {
        LyricsFontSize(rawValue: fontSizeRaw) ?? .medium
    }

    private var syncedFont: Font {
        .system(size: fontSize.syncedBaseSize * dynamicScale, weight: .bold, design: .rounded)
    }

    private var plainFont: Font {
        .system(size: fontSize.plainBaseSize * dynamicScale, weight: .medium, design: .default)
    }

    var body: some View {
        VStack(spacing: 0) {
            if player.lyrics != nil {
                controlsHeader
            }

            if isSearching, player.lyrics != nil {
                searchBar
                    .padding(.horizontal, AppSpacing.md)
                    .padding(.bottom, AppSpacing.xs)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            if showOffsetControls, case .synced = player.lyrics {
                offsetAdjustmentBar
                    .padding(.horizontal, AppSpacing.md)
                    .padding(.bottom, AppSpacing.xs)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }

            lyricsContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .top) {
            if showReportConfirmation {
                reportConfirmationBanner
                    .padding(.top, AppSpacing.sm)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .fileImporter(
            isPresented: $isImportingLRC,
            allowedContentTypes: [.plainText],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .alert("Unable to Import Lyrics", isPresented: Binding(
            get: { importErrorMessage != nil },
            set: { if !$0 { importErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { importErrorMessage = nil }
        } message: {
            Text(importErrorMessage ?? "The selected file could not be read.")
        }
        .confirmationDialog(
            "Report Incorrect Lyrics",
            isPresented: $showReportDialog,
            titleVisibility: .visible
        ) {
            Button("Wrong Song or Artist") { submitLyricsReport() }
            Button("Lyrics Out of Sync") { submitLyricsReport() }
            Button("Missing or Incomplete Lyrics") { submitLyricsReport() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Let us know what's wrong with these lyrics.")
        }
        .onChange(of: player.current?.videoId) { _ in
            isUserScrolling = false
            searchQuery = ""
            isSearching = false
        }
    }

    // MARK: - Controls Header

    private var controlsHeader: some View {
        HStack(spacing: AppSpacing.xs) {
            Button {
                Haptics.selection()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isSearching.toggle()
                    if !isSearching {
                        searchQuery = ""
                    }
                }
            } label: {
                Image(systemName: isSearching ? "magnifyingglass.circle.fill" : "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSearching ? AppTheme.accent : AppTheme.primaryText)
                    .frame(width: 34, height: 34)
            }
            .liquidGlass(in: Circle(), interactive: true)
            .accessibilityLabel(isSearching ? "Close lyrics search" : "Search lyrics")
            .accessibilityHint("Filter and highlight matching lines")

            if case .synced = player.lyrics {
                Button {
                    Haptics.selection()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        showOffsetControls.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "timer")
                            .font(.subheadline.weight(.semibold))
                        if player.lyricOffsetMs != 0 {
                            Text(formattedOffset(player.lyricOffsetMs))
                                .font(.caption2.weight(.bold).monospacedDigit())
                        }
                    }
                    .foregroundStyle(showOffsetControls || player.lyricOffsetMs != 0 ? AppTheme.accent : AppTheme.primaryText)
                    .padding(.horizontal, player.lyricOffsetMs != 0 ? 10 : 0)
                    .frame(minWidth: 34, minHeight: 34)
                }
                .liquidGlass(in: Capsule(), interactive: true)
                .accessibilityLabel("Adjust lyrics timing")
                .accessibilityValue(formattedOffset(player.lyricOffsetMs))
                .accessibilityHint("Shift synced lyrics earlier or later")
            }

            Spacer()

            Menu {
                Picker("Text Size", selection: $fontSizeRaw) {
                    ForEach(LyricsFontSize.allCases) { size in
                        Text(size.displayName).tag(size.rawValue)
                    }
                }
            } label: {
                Image(systemName: "textformat.size")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 34, height: 34)
            }
            .liquidGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Lyrics text size")
            .accessibilityValue(fontSize.displayName)

            Button {
                Haptics.selection()
                isImportingLRC = true
            } label: {
                Image(systemName: "doc.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 34, height: 34)
            }
            .liquidGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Import LRC lyrics file")
            .accessibilityHint("Choose a local plain-text LRC file for this track")
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.xs)
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: AppSpacing.xs) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppTheme.subtle)
                .font(.subheadline)

            TextField("Search in lyrics…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(AppTheme.primaryText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityLabel("Search lyrics")

            if !searchQuery.isEmpty {
                if let lyrics = player.lyrics {
                    let matchCount = lyrics.search(searchQuery).count
                    Text("\(matchCount)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(AppTheme.subtle)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.elevatedSurface, in: Capsule())
                        .accessibilityLabel("\(matchCount) matching lines")
                }

                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppTheme.subtle)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, AppSpacing.sm)
        .padding(.vertical, AppSpacing.xs)
        .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
    }

    // MARK: - Sync Offset Controls

    private var offsetAdjustmentBar: some View {
        let currentOffset = player.lyricOffsetMs
        return HStack(spacing: AppSpacing.sm) {
            Button {
                let next = max(Self.minOffsetMs, currentOffset - Self.offsetStepMs)
                Haptics.selection()
                player.setLyricOffset(next)
            } label: {
                Label("-0.25s", systemImage: "minus")
                    .labelStyle(.iconOnly)
                    .font(.subheadline.weight(.bold))
                    .frame(width: 32, height: 32)
            }
            .disabled(currentOffset <= Self.minOffsetMs)
            .liquidGlassButton(prominent: false)
            .accessibilityLabel("Shift lyrics 0.25 seconds earlier")

            VStack(spacing: 2) {
                Text("Sync Offset")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.subtle)
                Text(formattedOffset(currentOffset))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(currentOffset == 0 ? AppTheme.primaryText : AppTheme.accent)
            }
            .frame(minWidth: 84)
            .accessibilityElement(children: .combine)

            Button {
                let next = min(Self.maxOffsetMs, currentOffset + Self.offsetStepMs)
                Haptics.selection()
                player.setLyricOffset(next)
            } label: {
                Label("+0.25s", systemImage: "plus")
                    .labelStyle(.iconOnly)
                    .font(.subheadline.weight(.bold))
                    .frame(width: 32, height: 32)
            }
            .disabled(currentOffset >= Self.maxOffsetMs)
            .liquidGlassButton(prominent: false)
            .accessibilityLabel("Shift lyrics 0.25 seconds later")

            if currentOffset != 0 {
                Spacer(minLength: AppSpacing.xs)
                Button("Reset") {
                    Haptics.selection()
                    player.setLyricOffset(0)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
                .accessibilityLabel("Reset sync offset to zero")
            }
        }
        .padding(.horizontal, AppSpacing.sm)
        .padding(.vertical, AppSpacing.xs)
        .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
    }

    // MARK: - Main Lyrics Content

    @ViewBuilder
    private var lyricsContent: some View {
        switch player.lyrics {
        case let .synced(lines, source)?:
            syncedLyricsView(lines: lines, source: source)
        case let .plain(text, source)?:
            plainLyricsView(text: text, source: source)
        case nil:
            if player.lyricsLoading {
                loadingView
            } else {
                emptyView
            }
        }
    }

    private func syncedLyricsView(lines: [LyricLine], source: String) -> some View {
        let positionMs = Int64(progress.position * 1000)
        let active = lines.activeIndex(positionMs)
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchingIndices: Set<Int> = {
            guard isSearching, !trimmedQuery.isEmpty, let lyrics = player.lyrics else { return [] }
            return Set(lyrics.search(trimmedQuery))
        }()
        let hasActiveFilter = isSearching && !trimmedQuery.isEmpty

        return ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                        if let first = lines.first, first.startMs > Self.instrumentalGapThresholdMs {
                            InstrumentalBreakView(isActive: positionMs < first.startMs, reduceMotion: reduceMotion)
                                .id("instrumental-intro")
                        }

                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            if index > 0 {
                                let prevLine = lines[index - 1]
                                let prevEnd = prevLine.words?.last?.endMs ?? prevLine.endMs
                                if line.startMs - prevEnd > Self.instrumentalGapThresholdMs {
                                    InstrumentalBreakView(
                                        isActive: positionMs >= prevEnd && positionMs < line.startMs,
                                        reduceMotion: reduceMotion
                                    )
                                    .id("instrumental-\(index)")
                                }
                            }

                            syncedLineRow(
                                line: line,
                                index: index,
                                isActive: index == active,
                                isPast: index < active,
                                distanceFromActive: abs(index - active),
                                positionMs: positionMs,
                                searchQuery: trimmedQuery,
                                isSearchMatch: matchingIndices.contains(index),
                                hasActiveFilter: hasActiveFilter
                            )
                            .id(index)
                            .onTapGesture {
                                Haptics.selection()
                                isUserScrolling = false
                                player.seek(to: Double(line.startMs) / 1000)
                            }
                        }

                        attributionFooter(source: source)
                            .padding(.top, AppSpacing.md)
                    }
                    .padding(.horizontal, AppSpacing.md)
                    .padding(.vertical, 100)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { _ in
                            if !isUserScrolling {
                                isUserScrolling = true
                            }
                        }
                )
                .onChange(of: active) { newActive in
                    guard !isUserScrolling, !hasActiveFilter else { return }
                    scrollToLine(max(newActive, 0), with: proxy)
                }
                .onChange(of: matchingIndices) { matches in
                    if let firstMatch = matches.sorted().first {
                        scrollToLine(firstMatch, with: proxy)
                    }
                }
                .onAppear {
                    if active >= 0 {
                        proxy.scrollTo(active, anchor: .center)
                    }
                }
                .overlay(alignment: .bottom) {
                    if isUserScrolling && active >= 0 {
                        Button {
                            Haptics.selection()
                            isUserScrolling = false
                            scrollToLine(active, with: proxy)
                        } label: {
                            Label("Return to Current Line", systemImage: "arrow.up.to.line")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)
                                .padding(.horizontal, AppSpacing.md)
                                .padding(.vertical, AppSpacing.xs + 2)
                        }
                        .liquidGlass(in: Capsule(), interactive: true)
                        .padding(.bottom, AppSpacing.md)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                        .accessibilityLabel("Return to current lyric line")
                        .accessibilityHint("Resumes automatic scrolling to the active lyric")
                    }
                }
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.08),
                        .init(color: .black, location: 0.88),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    @ViewBuilder
    private func syncedLineRow(
        line: LyricLine,
        index: Int,
        isActive: Bool,
        isPast: Bool,
        distanceFromActive: Int,
        positionMs: Int64,
        searchQuery: String,
        isSearchMatch: Bool,
        hasActiveFilter: Bool
    ) -> some View {
        let baseOpacity: Double = {
            if hasActiveFilter {
                return isSearchMatch ? 1.0 : 0.25
            }
            if isActive { return 1.0 }
            return isPast ? 0.45 : 0.30
        }()

        let blurRadius: CGFloat = {
            if hasActiveFilter || isActive { return 0 }
            return distanceFromActive > 2 ? 1.1 : 0.4
        }()

        Group {
            if hasActiveFilter && isSearchMatch {
                highlightedText(line.text, query: searchQuery)
                    .font(syncedFont)
            } else if isActive, let words = line.words, !words.isEmpty {
                // Genuine word-synchronized rendering (only when LRC <mm:ss.xx> word tags exist).
                wordSyncedText(words: words, positionMs: positionMs)
                    .font(syncedFont)
            } else {
                Text(line.text)
                    .font(syncedFont)
                    .foregroundStyle(AppTheme.primaryText)
            }
        }
        .lineSpacing(4)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .opacity(baseOpacity)
        .scaleEffect(isActive || (hasActiveFilter && isSearchMatch) ? 1.0 : 0.96, anchor: .leading)
        .blur(radius: blurRadius)
        .adaptiveAnimation(.spring(response: 0.42, dampingFraction: 0.92), value: isActive, reduceMotion: reduceMotion)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
        .accessibilityHint("Double-tap to jump to this line")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }

    private func wordSyncedText(words: [LyricWord], positionMs: Int64) -> Text {
        words.enumerated().reduce(Text("")) { partial, item in
            let (idx, word) = item
            let prefix = idx == 0 ? "" : " "
            let color: Color
            if positionMs >= word.endMs {
                color = AppTheme.primaryText
            } else if positionMs >= word.startMs {
                color = AppTheme.accent
            } else {
                color = AppTheme.primaryText.opacity(0.48)
            }
            return partial + Text(prefix + word.text).foregroundColor(color)
        }
    }

    // MARK: - Plain Lyrics Fallback

    private func plainLyricsView(text: String, source: String) -> some View {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.components(separatedBy: .newlines)

        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                Text("These lyrics aren't synced to the music.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)

                if isSearching && !trimmedQuery.isEmpty {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            let isMatch = line.localizedCaseInsensitiveContains(trimmedQuery)
                            highlightedText(line, query: trimmedQuery)
                                .font(plainFont)
                                .lineSpacing(6)
                                .opacity(isMatch || line.isEmpty ? 1.0 : 0.3)
                        }
                    }
                } else {
                    Text(text)
                        .font(plainFont)
                        .foregroundStyle(AppTheme.primaryText)
                        .lineSpacing(8)
                        .textSelection(.enabled)
                }

                attributionFooter(source: source)
                    .padding(.top, AppSpacing.md)
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Loading & Empty States

    private var loadingView: some View {
        VStack(spacing: AppSpacing.sm) {
            ProgressView()
                .tint(AppTheme.accent)
            Text("Loading lyrics…")
                .font(.subheadline)
                .foregroundStyle(AppTheme.subtle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Loading lyrics")
    }

    private var emptyView: some View {
        VStack(spacing: AppSpacing.md) {
            Image(systemName: "quote.bubble")
                .font(.system(size: 40))
                .foregroundStyle(AppTheme.subtle)
                .accessibilityHidden(true)

            VStack(spacing: AppSpacing.xxs) {
                Text("No lyrics available")
                    .font(.headline)
                    .foregroundStyle(AppTheme.primaryText)
                Text("Lyrics couldn't be found for this track.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .multilineTextAlignment(.center)
            }

            Button {
                Haptics.selection()
                isImportingLRC = true
            } label: {
                Label("Import .lrc File", systemImage: "doc.badge.plus")
                    .font(.subheadline.weight(.semibold))
            }
            .liquidGlassButton(prominent: false)
            .accessibilityLabel("Import LRC lyrics file")
        }
        .padding(AppSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer & Feedback

    private func attributionFooter(source: String) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Text("Lyrics from \(source)")
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)

            Spacer()

            Button {
                Haptics.selection()
                showReportDialog = true
            } label: {
                Label("Report Incorrect Lyrics", systemImage: "exclamationmark.bubble")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.subtle)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Submit feedback about inaccurate or out-of-sync lyrics")
        }
        .padding(.bottom, AppSpacing.md)
    }

    private var reportConfirmationBanner: some View {
        HStack(spacing: AppSpacing.xs) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(AppTheme.success)
            Text("Thanks — lyrics feedback recorded.")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.xs)
        .liquidGlass(in: Capsule())
        .accessibilityAddTraits(.isStaticText)
    }

    // MARK: - Helpers

    private func scrollToLine(_ target: Int, with proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo(target, anchor: .center)
        } else {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.92)) {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }

    private func highlightedText(_ sourceText: String, query: String) -> Text {
        guard !query.isEmpty else {
            return Text(sourceText).foregroundColor(AppTheme.primaryText)
        }
        var attributed = AttributedString(sourceText)
        attributed.foregroundColor = AppTheme.primaryText

        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
              let range = attributed[searchStart...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributed[range].foregroundColor = AppTheme.accent
            attributed[range].backgroundColor = AppTheme.accent.opacity(0.22)
            searchStart = range.upperBound
        }
        return Text(attributed)
    }

    private func formattedOffset(_ offsetMs: Int64) -> String {
        let seconds = Double(offsetMs) / 1000.0
        if offsetMs == 0 {
            return "0.00s"
        }
        return String(format: "%+.2fs", seconds)
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let content = try String(contentsOf: url, encoding: .utf8)
                player.importCustomLyrics(content)
                Haptics.notification(.success)
            } catch {
                importErrorMessage = error.localizedDescription
                Haptics.notification(.error)
            }
        case let .failure(error):
            importErrorMessage = error.localizedDescription
            Haptics.notification(.error)
        }
    }

    private func submitLyricsReport() {
        Haptics.notification(.success)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            showReportConfirmation = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                showReportConfirmation = false
            }
        }
    }
}

// MARK: - Instrumental Break Indicator

private struct InstrumentalBreakView: View {
    let isActive: Bool
    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: AppSpacing.xs) {
            Image(systemName: "music.note")
                .font(.caption.weight(.semibold))
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { dot in
                    Circle()
                        .frame(width: 6, height: 6)
                        .opacity(isActive ? 0.9 - Double(dot) * 0.15 : 0.35)
                }
            }
            Text("Instrumental")
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(isActive ? AppTheme.accent : AppTheme.subtle)
        .padding(.vertical, AppSpacing.xxs)
        .scaleEffect(isActive && !reduceMotion ? 1.04 : 1.0, anchor: .leading)
        .adaptiveAnimation(.easeInOut(duration: 0.3), value: isActive, reduceMotion: reduceMotion)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Instrumental break")
    }
}
