import OpenTuneCore
import SwiftUI
import UniformTypeIdentifiers

extension TransferExportFormat {
    var title: String {
        switch self {
        case .csv: return String(localized: "CSV (spreadsheet)")
        case .json: return String(localized: "JSON")
        case .text: return String(localized: "Plain text")
        case .m3u: return String(localized: "M3U8 playlist")
        case .xspf: return String(localized: "XSPF playlist")
        }
    }

    var contentType: UTType {
        UTType(filenameExtension: TransferExporter.fileExtension(for: self))
            ?? UTType(TransferExporter.utTypeIdentifier(for: self))
            ?? .data
    }
}

struct TransferExportView: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    var preselected: Set<String> = []
    var showsDoneButton = false

    @State private var exportAll = true
    @State private var selection: Set<String> = []
    @State private var format: TransferExportFormat = .csv
    @State private var searchText = ""
    @State private var document: TransferExportDocument?
    @State private var exportType: UTType = .data
    @State private var exportName = ""
    @State private var showExporter = false
    @State private var showBackupExporter = false
    @State private var backupDocument = LibraryBackupDocument(data: Data())
    @State private var shareURLs: [URL] = []
    @State private var message: String?
    @State private var didSeed = false

    private var chosen: [LocalPlaylist] {
        exportAll ? library.playlists : library.playlists.filter { selection.contains($0.id) }
    }

    private var visiblePlaylists: [LocalPlaylist] {
        searchText.isEmpty ? library.playlists : library.playlists.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    private var exportGroups: [[LocalPlaylist]] {
        guard !chosen.isEmpty else { return [] }
        return TransferExporter.supportsMultiplePlaylists(format) ? [chosen] : chosen.map { [$0] }
    }

    private var exportKey: String {
        "\(format)|\(exportAll)|\(selection.sorted().joined(separator: ","))|\(library.playlists.map { "\($0.id):\($0.songs.count)" }.joined())"
    }

    var body: some View {
        Form {
            Section("Format") {
                Picker("Format", selection: $format) {
                    ForEach(TransferExportFormat.allCases, id: \.self) { f in
                        Text(f.title).tag(f)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            Section {
                Toggle("All Playlists", isOn: $exportAll)
                if !exportAll {
                    HStack {
                        Button("Select All") { selection = Set(library.playlists.map(\.id)) }
                        Spacer()
                        Button("Select None") { selection.removeAll() }
                    }
                    .buttonStyle(.borderless)
                    ForEach(visiblePlaylists) { playlist in
                        Button {
                            if selection.contains(playlist.id) { selection.remove(playlist.id) } else { selection.insert(playlist.id) }
                        } label: {
                            HStack {
                                Image(systemName: selection.contains(playlist.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selection.contains(playlist.id) ? AppTheme.accent : AppTheme.subtle)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading) {
                                    Text(playlist.name).foregroundStyle(AppTheme.primaryText)
                                    Text("\(playlist.songs.count) songs")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                            }
                        }
                        .accessibilityAddTraits(selection.contains(playlist.id) ? .isSelected : [])
                    }
                }
            } header: {
                Text("Playlists")
            } footer: {
                Text("\(chosen.count) playlists, \(chosen.reduce(0) { $0 + $1.songs.count }) songs")
            }

            Section {
                Button {
                    let groups = exportGroups
                    if groups.count == 1 {
                        document = TransferExportDocument(data: TransferExporter.export(groups[0], format: format))
                        exportType = format.contentType
                        exportName = (TransferExporter.suggestedFilename(for: groups[0], format: format) as NSString).deletingPathExtension
                    } else {
                        document = TransferExportDocument(files: groups.map {
                            (TransferExporter.suggestedFilename(for: $0, format: format), TransferExporter.export($0, format: format))
                        })
                        exportType = .folder
                        exportName = "OpenTune Playlists"
                    }
                    showExporter = true
                } label: {
                    Label("Save to Files", systemImage: "folder")
                }
                .disabled(chosen.isEmpty)
                if !shareURLs.isEmpty, !chosen.isEmpty {
                    ShareLink(items: shareURLs) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            } footer: {
                if !TransferExporter.supportsMultiplePlaylists(format), chosen.count > 1 {
                    Text("\(format.displayName) holds one playlist per file, so \(chosen.count) files are saved in one folder.")
                }
            }

            Section {
                Button {
                    backupDocument = LibraryBackupDocument(data: library.exportBackup())
                    showBackupExporter = true
                } label: {
                    Label("Back Up Entire Library", systemImage: "externaldrive")
                }
            } footer: {
                Text("A complete OpenTune backup (likes, playlists, folders, history and settings data) you can restore from Library › Import Backup.")
            }

            if let message {
                Section { Text(message).foregroundStyle(AppTheme.subtle) }
            }
        }
        .navigationTitle("Export Playlists")
        .searchable(text: $searchText, prompt: "Search playlists")
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear {
            guard !didSeed else { return }
            didSeed = true
            if !preselected.isEmpty {
                exportAll = false
                selection = preselected
            }
        }
        .task(id: exportKey) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await prepareShareFile()
        }
        .fileExporter(
            isPresented: $showExporter,
            document: document,
            contentType: exportType,
            defaultFilename: exportName
        ) { result in
            switch result {
            case .success:
                Haptics.notification(.success)
                message = String(localized: "Exported \(chosen.count) playlists.")
            case let .failure(error):
                message = String(localized: "Couldn't save the playlist export. \(error.localizedDescription)")
            }
            document = nil
        }
        .fileExporter(
            isPresented: $showBackupExporter,
            document: backupDocument,
            contentType: .json,
            defaultFilename: "OpenTune-Library-Backup"
        ) { result in
            if case .success = result {
                Haptics.notification(.success)
                message = String(localized: "Library backup exported.")
            }
        }
    }

    private func prepareShareFile() async {
        let currentGroups = exportGroups
        let currentFormat = format
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OpenTuneExport", isDirectory: true)
        guard !currentGroups.isEmpty else {
            shareURLs = []
            try? FileManager.default.removeItem(at: folder)
            return
        }
        let outcome = await Task.detached(priority: .utility) { () -> Result<[URL], Error> in
            try? FileManager.default.removeItem(at: folder)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var urls: [URL] = []
                for (index, group) in currentGroups.enumerated() {
                    if Task.isCancelled { return .success([]) }
                    let sub = folder.appendingPathComponent("\(index)", isDirectory: true)
                    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
                    let url = sub.appendingPathComponent(TransferExporter.suggestedFilename(for: group, format: currentFormat))
                    try TransferExporter.export(group, format: currentFormat).write(to: url, options: .atomic)
                    urls.append(url)
                }
                return .success(urls)
            } catch {
                return .failure(error)
            }
        }.value
        guard !Task.isCancelled else { return }
        switch outcome {
        case let .success(urls):
            shareURLs = urls
        case let .failure(error):
            shareURLs = []
            message = String(localized: "Couldn't prepare the playlist export for sharing. \(error.localizedDescription)")
        }
    }
}

struct TransferExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    static var writableContentTypes: [UTType] {
        var types: [UTType] = [.commaSeparatedText, .json, .plainText, .xml, .folder, .data]
        if let m3u = UTType("public.m3u-playlist") { types.append(m3u) }
        for ext in ["m3u8", "xspf"] { if let t = UTType(filenameExtension: ext) { types.append(t) } }
        return types
    }

    var data: Data
    var files: [(name: String, data: Data)]?

    init(data: Data) {
        self.data = data
    }

    init(files: [(name: String, data: Data)]) {
        self.data = Data()
        self.files = files
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard let files else { return FileWrapper(regularFileWithContents: data) }
        var wrappers: [String: FileWrapper] = [:]
        for file in files {
            var name = file.name
            var n = 2
            while wrappers[name] != nil {
                let base = (file.name as NSString).deletingPathExtension
                let ext = (file.name as NSString).pathExtension
                name = "\(base) (\(n)).\(ext)"
                n += 1
            }
            let wrapper = FileWrapper(regularFileWithContents: file.data)
            wrapper.preferredFilename = name
            wrappers[name] = wrapper
        }
        return FileWrapper(directoryWithFileWrappers: wrappers)
    }
}
