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
        case .small: return String(localized: "Small")
        case .medium: return String(localized: "Medium")
        case .large: return String(localized: "Large")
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
    @Environment(\.openURL) private var openURL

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
    @State private var reportMessage = ""
    @State private var showSingSheet = false

    // Translation, owned by LyricsTranslationManager (OpenTuneCore): on-device
    // Apple Translation with a persistent cache in Application Support. This
    // view only displays what the manager returns — it never translates here.
    @State private var translated: TranslatedLyrics?
    @State private var translationStatus: TranslationStatus = .idle
    @State private var translationTask: Task<Void, Never>?

    private var manager: LyricsTranslationManager { LyricsTranslationManager.shared }

    /** The manager's display mode (.original / .originalAndTranslated / .translatedOnly). */
    private var translationDisplayMode: LyricsTranslationMode { manager.translationMode }

    /** True when a translation should be shown for the current lyrics. */
    private var translationActive: Bool {
        translationDisplayMode != .original && player.lyrics != nil
    }

    /** The translation for one lyric line, or nil when there is none (or the
     line already reads the same in the target language). */
    private func translationText(at index: Int) -> String? {
        guard let translated, translated.lines.indices.contains(index) else { return nil }
        let line = translated.lines[index]
        let text = line.translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              text.caseInsensitiveCompare(line.original.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame else {
            return nil
        }
        return line.translated
    }

    /** BCP-47 codes offered for lyric translation; "" is the system language. */
    private static let translationLanguageCodes = [
        "", "en", "es", "fr", "de", "it", "pt", "nl", "ja", "ko",
        "zh", "ru", "ar", "hi", "sv", "pl", "tr", "uk"
    ]

    private func translationLanguageName(for code: String) -> String {
        if code.isEmpty { return String(localized: "System Language") }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    private func translationModeName(_ mode: LyricsTranslationMode) -> String {
        switch mode {
        case .original: return String(localized: "Original Only")
        case .originalAndTranslated: return String(localized: "Original + Translation")
        case .translatedOnly: return String(localized: "Translation Only")
        }
    }

    /** (Re)loads the translation for the current song through the manager:
     cache first, translate now when uncached. A stale result for a song that
     has since changed is discarded. */
    private func loadTranslation() async {
        guard let song = player.current, let lyrics = player.lyrics else {
            translated = nil
            translationStatus = .idle
            return
        }
        guard translationDisplayMode != .original else {
            translated = nil
            translationStatus = .idle
            return
        }
        let target = manager.effectiveTargetLanguage()
        translationStatus = .translating
        if let cached = await manager.cachedTranslation(for: song, target: target) {
            guard !Task.isCancelled, player.current?.videoId == song.videoId else { return }
            translated = cached
            translationStatus = .done
            return
        }
        if let result = await manager.translatedLyrics(for: song, target: target) {
            guard !Task.isCancelled, player.current?.videoId == song.videoId else { return }
            translated = result
            translationStatus = .done
            return
        }
        guard !Task.isCancelled, player.current?.videoId == song.videoId else { return }
        translated = nil
        // Nil means "no translation", not "failed" — distinguish "already in
        // this language" from "cannot translate" so the footer says something true.
        let sample = lyrics.lineTexts.prefix(8).joined(separator: "\n")
        switch await manager.availability(for: nil, target: target, sample: sample) {
        case .unsupported:
            translationStatus = .failed(String(localized: "Translation isn't available for this language."))
        case .unavailable:
            translationStatus = .failed(String(localized: "Translation isn't available on this device."))
        case .supported:
            translationStatus = .failed(String(localized: "These lyrics are already in your language."))
        }
    }

    /** Cancels any in-flight load and starts a fresh one for the current song. */
    private func refreshTranslation() {
        translationTask?.cancel()
        translationTask = Task { await loadTranslation() }
    }

    // Alternate versions from LRCLIB.
    @State private var showVersionPicker = false
    @State private var candidates: [LyricsCandidate] = []
    @State private var loadingCandidates = false
    @State private var candidateError: String?
    @State private var appliedCandidate: LyricsCandidate?

    enum TranslationStatus: Equatable {
        case idle
        case translating
        case done
        case failed(String)
    }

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

            if showSingRow {
                singRow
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
            Button("Wrong Song or Artist") { openVersionPicker() }
            if case .synced = player.lyrics {
                Button("Lyrics Out of Sync") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        showOffsetControls = true
                    }
                    showBanner(String(localized: "Use the timing controls to shift the lyrics. The offset is saved for this song."))
                }
            }
            Button("Missing or Incomplete Lyrics") {
                if let url = URL(string: "https://lrclib.net") { openURL(url) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Lyrics come from LRCLIB, a free community database. Pick another version, fix the timing here, or correct the lyrics on LRCLIB.")
        }
        .onChange(of: player.current?.videoId) { _ in
            isUserScrolling = false
            searchQuery = ""
            isSearching = false
            translated = nil
            translationStatus = .idle
            candidates = []
            candidateError = nil
            appliedCandidate = nil
            refreshTranslation()
        }
        .onChange(of: player.lyrics) { _ in
            translated = nil
            translationStatus = .idle
            refreshTranslation()
        }
        .onReceive(NotificationCenter.default.publisher(for: LyricsTranslationManager.didUpdateTranslationNotification)) { note in
            guard let recordingId = note.userInfo?[LyricsTranslationManager.notificationRecordingIdKey] as? String,
                  recordingId == player.current?.videoId else { return }
            refreshTranslation()
        }
        .task {
            refreshTranslation()
        }
        .sheet(isPresented: $showVersionPicker) {
            versionPicker
        }
        .sheet(isPresented: $showSingSheet) {
            SingView()
        }
    }

    // MARK: - Controls Header

    /** One ellipsis menu holds every lyric tool — search, sync offset,
     translation, version picker, refresh, import, report — so the content
     area shows lyrics, not utility buttons. An active sync offset still
     shows as a small chip on the left, since it changes what you hear. */
    private var controlsHeader: some View {
        HStack(spacing: AppSpacing.xs) {
            if case .synced = player.lyrics, player.lyricOffsetMs != 0 {
                Button {
                    Haptics.selection()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        showOffsetControls.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "timer")
                            .font(.subheadline.weight(.semibold))
                        Text(formattedOffset(player.lyricOffsetMs))
                            .font(.caption2.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 34)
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

                Button {
                    Haptics.selection()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        isSearching.toggle()
                        if !isSearching {
                            searchQuery = ""
                        }
                    }
                } label: {
                    Label(isSearching ? "Close Search" : "Search Lyrics", systemImage: "magnifyingglass")
                }

                if case .synced = player.lyrics {
                    Button {
                        Haptics.selection()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            showOffsetControls.toggle()
                        }
                    } label: {
                        Label("Adjust Synchronization", systemImage: "timer")
                    }
                }

                Picker("Translation", selection: Binding(
                    get: { manager.translationMode },
                    set: { mode in
                        manager.translationMode = mode
                        refreshTranslation()
                    }
                )) {
                    ForEach(LyricsTranslationMode.allCases, id: \.self) { mode in
                        Text(translationModeName(mode)).tag(mode)
                    }
                }

                Picker("Translation Language", selection: Binding(
                    get: { manager.preferredTargetLanguage?.identifier ?? "" },
                    set: { code in
                        manager.preferredTargetLanguage = code.isEmpty ? nil : Locale.Language(identifier: code)
                        refreshTranslation()
                    }
                )) {
                    ForEach(Self.translationLanguageCodes, id: \.self) { code in
                        Text(translationLanguageName(for: code)).tag(code)
                    }
                }

                if translationStatus == .translating && translationActive {
                    Button {} label: {
                        Label("Translating…", systemImage: "hourglass")
                    }
                    .disabled(true)
                }

                Divider()

                Button {
                    openVersionPicker()
                } label: {
                    Label("Choose Different Version", systemImage: "rectangle.stack")
                }
                Button {
                    appliedCandidate = nil
                    player.refreshLyrics()
                } label: {
                    Label("Refresh Lyrics", systemImage: "arrow.clockwise")
                }
                Button {
                    isImportingLRC = true
                } label: {
                    Label("Import .lrc File", systemImage: "doc.badge.plus")
                }

                Divider()

                Button {
                    showSingSheet = true
                } label: {
                    Label("Sing — Separate Vocals", systemImage: "music.mic")
                }

                Divider()

                Button {
                    showReportDialog = true
                } label: {
                    Label("Report a Problem", systemImage: "exclamationmark.bubble")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 34, height: 34)
            }
            .liquidGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Lyrics options")
            .accessibilityValue(Text("Text size \(fontSize.displayName)"))
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.xs)
    }

    // MARK: - Sing

    /**
     * True when the Sing row belongs in the pane: stems active, a
     * separation running or failed, stems ready but bypassed, or this song
     * can be separated. A stream-only song shows nothing here — the Sing
     * screen (from the ellipsis menu) explains why it is ineligible,
     * instead of a permanent banner on every streamed song.
     */
    private var showSingRow: Bool {
        switch player.singState {
        case .notSeparated:
            return player.singEligibility == .eligible
        default:
            return true
        }
    }

    /** The vocal-level control plus a button to the full Sing screen. */
    private var singRow: some View {
        HStack(spacing: AppSpacing.sm) {
            SingVocalLevelControl(onOpenSingSettings: { showSingSheet = true })
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                showSingSheet = true
            } label: {
                Image(systemName: "music.mic")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 34, height: 34)
            }
            .liquidGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Sing settings")
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.bottom, AppSpacing.xs)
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
                    .padding(.vertical, 64)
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
                        .init(color: .black, location: 0.05),
                        .init(color: .black, location: 0.93),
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

        // In translation-only mode the translation is the line; word timing
        // belongs to the original, so word-synced colouring is skipped there.
        let mainText = translationDisplayMode == .translatedOnly ? (translationText(at: index) ?? line.text) : line.text
        let showWordSync = isActive && mainText == line.text

        Group {
            if hasActiveFilter && isSearchMatch {
                highlightedText(mainText, query: searchQuery)
                    .font(syncedFont)
            } else if showWordSync, let words = line.words, !words.isEmpty {
                // Genuine word-synchronized rendering (only when LRC <mm:ss.xx> word tags exist).
                wordSyncedText(words: words, positionMs: positionMs)
                    .font(syncedFont)
            } else {
                Text(mainText)
                    .font(syncedFont)
                    .foregroundStyle(AppTheme.primaryText)
            }
        }
        .lineSpacing(4)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(TranslatedLineModifier(
            translation: translationDisplayMode == .originalAndTranslated && translationActive ? translationText(at: index) : nil,
            font: plainFont
        ))
        .contentShape(Rectangle())
        .opacity(baseOpacity)
        .scaleEffect(isActive || (hasActiveFilter && isSearchMatch) ? 1.0 : 0.96, anchor: .leading)
        .blur(radius: blurRadius)
        .adaptiveAnimation(.spring(response: 0.42, dampingFraction: 0.92), value: isActive, reduceMotion: reduceMotion)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [mainText, translationDisplayMode == .originalAndTranslated ? translationText(at: index) : nil].compactMap { $0 }.joined(separator: ". ")))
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
                } else if translationDisplayMode == .translatedOnly && translationActive && translated != nil {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            Text(translationText(at: index) ?? line)
                                .font(plainFont)
                                .foregroundStyle(AppTheme.primaryText)
                        }
                    }
                    .textSelection(.enabled)
                } else if translationActive && translated != nil {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(plainFont)
                                .foregroundStyle(AppTheme.primaryText)
                                .modifier(TranslatedLineModifier(translation: translationText(at: index), font: plainFont))
                        }
                    }
                    .textSelection(.enabled)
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

            if player.current != nil {
                Button {
                    openVersionPicker()
                } label: {
                    Label("Browse LRCLIB Versions", systemImage: "rectangle.stack")
                        .font(.subheadline.weight(.semibold))
                }
                .liquidGlassButton(prominent: false)
            }
        }
        .padding(AppSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer & Feedback

    private func attributionFooter(source: String) -> some View {
        HStack(spacing: AppSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Lyrics from \(source)")
                if let appliedCandidate, source == "LRCLIB" {
                    Text("Version: \(appliedCandidate.trackName) — \(appliedCandidate.artistName)")
                }
                if translationActive, translationStatus == .done, translated != nil {
                    Text("Translated on device")
                }
                if case let .failed(reason) = translationStatus, translationActive {
                    Text(reason).foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(AppTheme.subtle)

            Spacer()

            Button {
                Haptics.selection()
                showReportDialog = true
            } label: {
                Label("Report a Problem", systemImage: "exclamationmark.bubble")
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
            Text(reportMessage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.xs)
        .liquidGlass(in: Capsule())
        .accessibilityAddTraits(.isStaticText)
    }

    // MARK: - Helpers

    private func openVersionPicker() {
        showVersionPicker = true
        guard let song = player.current, candidates.isEmpty, !loadingCandidates else { return }
        loadingCandidates = true
        candidateError = nil
        Task {
            do {
                let found = try await Lrclib.candidates(title: song.title, artist: song.artist, durationMs: song.durationMs)
                guard player.current?.videoId == song.videoId else { return }
                candidates = found
            } catch is CancellationError {
            } catch {
                candidateError = error.localizedDescription
            }
            loadingCandidates = false
        }
    }

    private func apply(_ candidate: LyricsCandidate) {
        guard let text = candidate.lrcText, !text.isEmpty else { return }
        player.applyLyrics(text, source: "LRCLIB")
        appliedCandidate = candidate
        Haptics.notification(.success)
        showVersionPicker = false
    }

    private var versionPicker: some View {
        NavigationStack {
            List {
                if loadingCandidates {
                    LoadingState(message: String(localized: "Searching LRCLIB…"))
                        .listRowBackground(Color.clear)
                } else if let candidateError {
                    ErrorState(message: candidateError) {
                        candidates = []
                        openVersionPicker()
                    }
                    .listRowBackground(Color.clear)
                } else if candidates.isEmpty {
                    EmptyState(systemImage: "quote.bubble", title: "No other versions", message: "LRCLIB has no other lyrics for this track.")
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(candidates) { candidate in
                            Button {
                                apply(candidate)
                            } label: {
                                candidateRow(candidate)
                            }
                            .disabled(candidate.lrcText?.isEmpty ?? true)
                        }
                    } footer: {
                        Text("Your choice applies until the song is played again or you choose Search Again.")
                    }
                }
            }
            .navigationTitle("Lyrics Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showVersionPicker = false }
                }
                if appliedCandidate != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Automatic") {
                            appliedCandidate = nil
                            player.refreshLyrics()
                            showVersionPicker = false
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func candidateRow(_ c: LyricsCandidate) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.trackName.isEmpty ? String(localized: "Untitled") : c.trackName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText)
                Text([c.artistName, c.albumName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • "))
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                HStack(spacing: AppSpacing.xs) {
                    if c.isInstrumental {
                        Text("Instrumental")
                    } else if c.hasSyncedLyrics {
                        Text("Synced")
                    } else {
                        Text("Plain text")
                    }
                    if let d = c.durationS {
                        Text(verbatim: formatTime(d))
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
            }
            Spacer()
            if appliedCandidate?.id == c.id {
                Image(systemName: "checkmark").foregroundStyle(AppTheme.accent)
            }
        }
        .accessibilityElement(children: .combine)
    }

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
        typealias Foreground = AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute
        typealias Background = AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute
        var attributed = AttributedString(sourceText)
        attributed[Foreground.self] = AppTheme.primaryText

        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
              let range = attributed[searchStart...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributed[range][Foreground.self] = AppTheme.accent
            attributed[range][Background.self] = AppTheme.accent.opacity(0.22)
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

    private func showBanner(_ message: String) {
        reportMessage = message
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

// MARK: - Translation

/** Shows a translated line under the original, in a lighter, smaller style. */
private struct TranslatedLineModifier: ViewModifier {
    let translation: String?
    let font: Font

    func body(content: Content) -> some View {
        if let translation, !translation.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                content
                Text(translation)
                    .font(font)
                    .foregroundStyle(AppTheme.subtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            content
        }
    }
}
