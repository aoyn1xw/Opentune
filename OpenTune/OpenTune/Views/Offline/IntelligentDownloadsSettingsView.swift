import OpenTuneCore
import SwiftUI

struct IntelligentDownloadsSettingsView: View {
    @EnvironmentObject private var library: Library
    @ObservedObject private var coordinator = IntelligentDownloadCoordinator.shared
    @ObservedObject private var observer = DownloadProgressObserver.shared

    @State private var showingPlaylists = false
    @State private var confirmRemoveAll = false

    private var preferences: IntelligentDownloadPreferences { coordinator.preferences }

    private func binding<Value>(_ keyPath: WritableKeyPath<IntelligentDownloadPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { coordinator.preferences[keyPath: keyPath] },
            set: { value in coordinator.update { $0[keyPath: keyPath] = value } }
        )
    }

    private func sourceBinding(_ source: IntelligentDownloadSource) -> Binding<Bool> {
        Binding(
            get: { coordinator.preferences.enabledSources.contains(source) },
            set: { enabled in
                coordinator.update {
                    if enabled { $0.enabledSources.insert(source) } else { $0.enabledSources.remove(source) }
                }
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle("Intelligent Downloads", isOn: binding(\.isEnabled))
            } footer: {
                Text("When this is on, OpenTune downloads music you are likely to play so it is ready offline, using only your own listening activity on this device. It is off until you turn it on.")
            }

            if preferences.isEnabled {
                statusSection
                sourcesSection
                storageSection
                conditionsSection
                cleanupSection
            }

            if !coordinator.entries.isEmpty {
                downloadedSection
            }
        }
        .navigationTitle("Intelligent Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(!coordinator.isLoaded)
        .task {
            await coordinator.loadIfNeeded()
            await observer.reload()
        }
        .sheet(isPresented: $showingPlaylists) {
            IntelligentDownloadPlaylistPicker()
        }
        .confirmationDialog(
            "Remove all intelligent downloads?",
            isPresented: $confirmRemoveAll,
            titleVisibility: .visible
        ) {
            Button("Remove \(songCount(coordinator.entries.count))", role: .destructive) {
                coordinator.removeAllAutomatic()
            }
        } message: {
            Text("Only songs that were downloaded automatically are removed. Music you downloaded yourself or chose to keep stays on this device.")
        }
    }

    private var statusText: String {
        let counts = observer.automaticCounts
        if let reason = coordinator.status.waitReason { return reason.title }
        if counts.active > 0 { return String(localized: "Downloading") }
        if counts.queued > 0 { return String(localized: "Queued") }
        if coordinator.status.isEvaluating { return String(localized: "Checking your library") }
        return String(localized: "Up to date")
    }

    private var statusSection: some View {
        let counts = observer.automaticCounts
        return Section {
            LabeledContent("Status") {
                Text(statusText)
                    .foregroundStyle(AppTheme.subtle)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("Queued") {
                Text("\(counts.queued + counts.paused)").foregroundStyle(AppTheme.subtle).monospacedDigit()
            }
            LabeledContent("Downloading") {
                Text("\(counts.active)").foregroundStyle(AppTheme.subtle).monospacedDigit()
            }
            LabeledContent("Failed") {
                Text("\(counts.failed)")
                    .foregroundStyle(counts.failed > 0 ? AppTheme.destructive : AppTheme.subtle)
                    .monospacedDigit()
            }
            LabeledContent("Last checked") {
                if let lastRun = coordinator.status.lastRunAt {
                    Text(lastRun, format: .relative(presentation: .named))
                        .foregroundStyle(AppTheme.subtle)
                } else {
                    Text("Not yet").foregroundStyle(AppTheme.subtle)
                }
            }

            Button {
                coordinator.setPaused(!preferences.isPaused)
            } label: {
                Label(preferences.isPaused ? "Resume" : "Pause", systemImage: preferences.isPaused ? "play.fill" : "pause.fill")
            }
            if counts.failed > 0 {
                Button {
                    coordinator.retryFailed()
                } label: {
                    Label("Retry Failed", systemImage: "arrow.clockwise")
                }
            }
            Button {
                coordinator.checkNow()
            } label: {
                Label("Check Now", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(preferences.isPaused || coordinator.status.isEvaluating)
        } header: {
            Text("Status")
        } footer: {
            Text("Songs the provider refuses to serve as a complete file stay undownloaded and are listed as failed. Every file is validated as playable audio before it counts as available offline.")
        }
    }

    private var sourcesSection: some View {
        Section {
            ForEach(preferences.sourceOrder) { source in
                Toggle(isOn: sourceBinding(source)) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.title)
                            Text(source.detail)
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                        }
                    } icon: {
                        Image(systemName: source.systemImage)
                    }
                }
                .accessibilityAction(named: "Move Up") { move(source, by: -1) }
                .accessibilityAction(named: "Move Down") { move(source, by: 1) }
            }
            .onMove { offsets, destination in
                coordinator.update { $0.sourceOrder.move(fromOffsets: offsets, toOffset: destination) }
            }

            if preferences.enabledSources.contains(.selectedPlaylists) {
                Button {
                    showingPlaylists = true
                } label: {
                    LabeledContent {
                        Text(selectedPlaylistSummary)
                            .foregroundStyle(AppTheme.subtle)
                    } label: {
                        Label("Choose Playlists", systemImage: "checklist")
                    }
                }
            }
        } header: {
            Text("What to Download")
        } footer: {
            Text("Sources higher in the list download first. Touch and hold a source, then drag to change its priority.")
        }
    }

    private var selectedPlaylistSummary: String {
        let existing = preferences.selectedPlaylistIds.filter { library.playlist($0) != nil }
        return existing.isEmpty ? String(localized: "None") : "\(existing.count)"
    }

    private func move(_ source: IntelligentDownloadSource, by delta: Int) {
        coordinator.update { preferences in
            guard let index = preferences.sourceOrder.firstIndex(of: source) else { return }
            let target = index + delta
            guard preferences.sourceOrder.indices.contains(target) else { return }
            preferences.sourceOrder.swapAt(index, target)
        }
    }

    private var storageSection: some View {
        let automatic = coordinator.status.automaticBytes
        let manual = max(0, library.downloadedBytes - automatic)
        let limit = max(1, preferences.storageLimitBytes)
        return Section {
            Picker("Maximum storage", selection: binding(\.storageLimitBytes)) {
                ForEach(storageOptions, id: \.self) { bytes in
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).tag(bytes)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: min(1, Double(automatic) / Double(limit)))
                    .tint(automatic > limit ? AppTheme.destructive : AppTheme.accent)
                    .accessibilityLabel("Intelligent Downloads storage used")
                Text("\(ByteCountFormatter.string(fromByteCount: automatic, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)) used")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            }

            LabeledContent("Intelligent downloads") {
                Text("\(songCount(coordinator.status.automaticCount)) • \(ByteCountFormatter.string(fromByteCount: automatic, countStyle: .file))")
                    .foregroundStyle(AppTheme.subtle)
            }
            LabeledContent("Your downloads") {
                Text(ByteCountFormatter.string(fromByteCount: manual, countStyle: .file))
                    .foregroundStyle(AppTheme.subtle)
            }
        } header: {
            Text("Storage")
        } footer: {
            Text("The allocation applies only to automatic downloads. Downloads always use the best audio stream the provider offers for a song; a lower-quality download can't be chosen.")
        }
    }

    private var storageOptions: [Int64] {
        var options = IntelligentDownloadPreferences.storageOptions
        if !options.contains(preferences.storageLimitBytes) {
            options.append(preferences.storageLimitBytes)
            options.sort()
        }
        return options
    }

    private var conditionsSection: some View {
        Section {
            Toggle("Wi-Fi only", isOn: binding(\.wifiOnly))
            Toggle("Only while charging", isOn: binding(\.chargingOnly))
        } header: {
            Text("When to Download")
        } footer: {
            Text("Automatic downloads also wait during Low Power Mode, when the device is hot, and when free space is low. In the background they continue only when iOS grants background time.")
        }
    }

    private var cleanupSection: some View {
        Section {
            Toggle("Remove unused downloads", isOn: binding(\.autoRemoveUnused))
            if preferences.autoRemoveUnused {
                Picker("Not played for", selection: binding(\.unusedDays)) {
                    ForEach(unusedDayOptions, id: \.self) { days in
                        Text("\(days) days").tag(days)
                    }
                }
            }
            Toggle("Remove when over the limit", isOn: binding(\.removeWhenOverLimit))
        } header: {
            Text("Automatic Removal")
        } footer: {
            Text("Only automatic downloads are ever removed, least valuable first. Music you download yourself, or keep from the list below, is never removed automatically.")
        }
    }

    private var unusedDayOptions: [Int] {
        var options = IntelligentDownloadPreferences.unusedDayOptions
        if !options.contains(preferences.unusedDays) {
            options.append(preferences.unusedDays)
            options.sort()
        }
        return options
    }

    private var downloadedSection: some View {
        Section {
            ForEach(coordinator.entries) { entry in
                automaticRow(entry)
            }
            Button(role: .destructive) {
                confirmRemoveAll = true
            } label: {
                Label("Remove All Intelligent Downloads", systemImage: "trash")
            }
        } header: {
            Text("Downloaded Automatically")
        } footer: {
            Text("Keep turns a song into one of your own downloads. A song you remove here is downloaded again only after you play it.")
        }
    }

    private func automaticRow(_ entry: IntelligentDownloadLedgerEntry) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Artwork(url: entry.song.thumbnailUrl)
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.song.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text("\(entry.song.artist) • \(entry.source.title) • \(ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Menu {
                Button {
                    coordinator.keep([entry.videoId])
                } label: {
                    Label("Keep", systemImage: "pin")
                }
                Button(role: .destructive) {
                    coordinator.remove([entry.videoId])
                } label: {
                    Label("Remove Download", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(AppTheme.subtle)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Options for \(entry.song.title)")
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                coordinator.remove([entry.videoId])
            } label: {
                Label("Remove", systemImage: "trash")
            }
            Button {
                coordinator.keep([entry.videoId])
            } label: {
                Label("Keep", systemImage: "pin")
            }
            .tint(AppTheme.accent)
        }
    }
}

struct IntelligentDownloadPlaylistPicker: View {
    @EnvironmentObject private var library: Library
    @ObservedObject private var coordinator = IntelligentDownloadCoordinator.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if library.playlists.isEmpty {
                    EmptyState(
                        systemImage: "music.note.list",
                        title: "No playlists yet",
                        message: "Create a playlist in your library to download it automatically."
                    )
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(library.playlists) { playlist in
                        let selected = coordinator.preferences.selectedPlaylistIds.contains(playlist.id)
                        Button {
                            toggle(playlist.id)
                        } label: {
                            HStack(spacing: AppSpacing.sm) {
                                PlaylistCover(playlist: playlist)
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name)
                                        .foregroundStyle(AppTheme.primaryText)
                                        .lineLimit(1)
                                    Text(songCount(playlist.songs.count))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selected ? AppTheme.textAccent : AppTheme.subtle)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                    }
                }
            }
            .navigationTitle("Playlists to Download")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func toggle(_ id: String) {
        coordinator.update { preferences in
            if let index = preferences.selectedPlaylistIds.firstIndex(of: id) {
                preferences.selectedPlaylistIds.remove(at: index)
            } else {
                preferences.selectedPlaylistIds.append(id)
            }
        }
    }
}
