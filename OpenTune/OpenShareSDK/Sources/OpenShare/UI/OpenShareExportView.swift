#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI
import UniformTypeIdentifiers

public struct OpenShareExportView: View {
    @StateObject private var model: OSExportModel
    @State private var showsExporter = false
    @State private var searchText = ""

    public init(configuration: OpenShareConfiguration) {
        _model = StateObject(wrappedValue: OSExportModel(configuration: configuration, preselected: []))
    }

    public init(configuration: OpenShareConfiguration, preselectedPlaylistIDs: Set<String>) {
        _model = StateObject(wrappedValue: OSExportModel(configuration: configuration, preselected: preselectedPlaylistIDs))
    }

    private var accent: Color { model.configuration.accent ?? OSColor.brand }

    public var body: some View {
        content
            .navigationTitle("Open Share Export")
            .osInlineTitle()
            .tint(accent)
            .environment(\.osBrandAccent, accent)
            .task { await model.load() }
            .task(id: model.prepareKey) {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
                await model.prepare()
            }
            .onDisappear { model.cleanUp() }
            .fileExporter(
                isPresented: $showsExporter, documents: model.prepared.documents, contentType: exportType
            ) { result in
                model.exportFinished(result)
            }
            .osErrorAlert("Couldn't Export", message: $model.errorMessage)
    }

    private var exportType: UTType {
        model.prepared.documents.first?.contentType ?? .data
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Loading playlists")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .unavailable(message):
            OSUnavailableView(title: "Nothing to Export", systemImage: "square.and.arrow.up", message: message)
        case .ready:
            form
        }
    }

    private var visiblePlaylists: [OpenShareLibraryPlaylist] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.playlists }
        return model.playlists.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var form: some View {
        Form {
            Section {
                ForEach(visiblePlaylists) { playlist in
                    Button {
                        model.toggle(playlist.id)
                    } label: {
                        OSPlaylistRow(playlist: playlist, isSelected: model.selection.contains(playlist.id))
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                HStack {
                    Text("Playlists")
                    Spacer()
                    Button(allSelected ? "Deselect All" : "Select All") {
                        model.selection = allSelected ? [] : Set(model.playlists.map(\.id))
                    }
                    .font(.footnote)
                    .textCase(nil)
                }
            } footer: {
                Text(selectionSummary)
            }

            Section {
                Picker("Format", selection: $model.format) {
                    ForEach(OpenShareExportFormat.allCases) { format in
                        Text(format.title).tag(format)
                    }
                }
            } header: {
                Text("Format")
            } footer: {
                Text("\(model.format.summary) Files end in .\(model.format.fileExtension).")
            }

            if !model.selection.isEmpty { includedSection }

            Section {
                Button {
                    showsExporter = true
                } label: {
                    Label("Save to Files", systemImage: "folder")
                }
                .disabled(!model.canExport)
                if !model.prepared.shareURLs.isEmpty {
                    ShareLink(items: model.prepared.shareURLs) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .disabled(!model.canExport)
                }
            } footer: {
                Text(actionFooter)
            }

            if !model.prepared.failures.isEmpty {
                Section("Couldn't Be Exported") {
                    ForEach(model.prepared.failures) { failure in
                        OSTrackLine(title: failure.playlistName, subtitle: failure.message, symbol: "exclamationmark.triangle.fill", tint: .orange)
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Search playlists")
    }

    private var allSelected: Bool {
        !model.playlists.isEmpty && model.selection.count == model.playlists.count
    }

    private var selectionSummary: String {
        let count = model.selection.count
        if count == 0 { return "Choose the playlists to export." }
        let songs = model.selectedPlaylists.reduce(0) { $0 + $1.trackCount }
        return "\(count == 1 ? "1 playlist" : "\(count) playlists"), \(songs == 1 ? "1 song" : "\(songs) songs")"
    }

    private var actionFooter: String {
        var parts = ["Open Share exports playlist details only — never audio files."]
        if model.selection.count > 1 {
            parts.append("Each playlist is saved as its own file, because none of these formats holds several playlists.")
        }
        if let message = model.message { parts.append(message) }
        return parts.joined(separator: " ")
    }

    @ViewBuilder
    private var includedSection: some View {
        Section {
            if let report = model.prepared.report, !model.isPreparing {
                if report.keepsEverything {
                    Label("\(model.format.title) keeps everything in these playlists", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.primary)
                } else {
                    if !report.lostFieldNames.isEmpty {
                        VStack(alignment: .leading, spacing: OSMetrics.spacingXS) {
                            Label("Not included in \(model.format.title)", systemImage: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor)
                                .font(.subheadline.weight(.semibold))
                            Text(report.lostFieldNames.joined(separator: ", "))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if report.omittedTrackCount > 0 {
                        Text(report.omittedTrackCount == 1 ? "1 song can't be written in this format." : "\(report.omittedTrackCount) songs can't be written in this format.")
                            .font(.subheadline)
                    }
                    ForEach(report.notes, id: \.self) { note in
                        Text(note).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: OSMetrics.spacingS) {
                    ProgressView()
                    Text("Checking what this format keeps").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("What's Included")
        } footer: {
            Text("Song order and repeated songs are always preserved.")
        }
    }
}
#endif
