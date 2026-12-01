import OpenTuneCore
import SwiftUI

struct SingView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SingContentView()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

struct SingContentView: View {
    @EnvironmentObject private var player: Player
    @StateObject private var viewModel = SingViewModel()
    @State private var confirmDeleteStems = false
    @State private var modelPendingDeletion: SingModelDescriptor?

    private var availableModels: [SingModelDescriptor] { SingModelCatalog.all.filter(\.downloadable) }
    private var upcomingModels: [SingModelDescriptor] { SingModelCatalog.all.filter { !$0.downloadable } }

    var body: some View {
        List {
            Section {
                if let song = player.current {
                    HStack(spacing: AppSpacing.sm) {
                        Artwork(url: song.thumbnailUrl)
                            .frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(1)
                            Text(song.artist)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.subtle)
                                .lineLimit(1)
                        }
                    }
                    SingVocalLevelControl()
                } else {
                    Label("Play a downloaded song to separate its vocals.", systemImage: "music.mic")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            } header: {
                Text("Now Playing")
            } footer: {
                Text("Sing lowers or removes the vocals so you can sing along. It works on downloaded songs and runs entirely on this device.")
            }

            Section {
                ForEach(availableModels, id: \.id) { descriptor in
                    modelRow(descriptor)
                }
                if availableModels.isEmpty {
                    Text("No separation model is available yet.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            } header: {
                Text("Separation Model")
            } footer: {
                Text("The model is downloaded once and stays on this device until you delete it.")
            }

            Section {
                LabeledContent("Songs with separated vocals", value: "\(viewModel.stemsCount)")
                LabeledContent("Separated audio", value: viewModel.stemsSizeText)
                LabeledContent("Downloaded models", value: viewModel.modelsSizeText)
                if viewModel.stemsCount > 0 {
                    Button("Delete Separated Audio", role: .destructive) {
                        confirmDeleteStems = true
                    }
                }
            } header: {
                Text("Storage")
            } footer: {
                Text("Separated audio is kept per song, so a song only needs to be processed once.")
            }

            if !upcomingModels.isEmpty {
                Section("Not Available Yet") {
                    ForEach(upcomingModels, id: \.id) { descriptor in
                        LabeledContent(descriptor.displayName) {
                            Text("Coming later")
                                .foregroundStyle(AppTheme.subtle)
                        }
                    }
                }
            }

            Section("Credits") {
                Text(SingModelCatalog.attributionText)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }
        }
        .navigationTitle("Sing")
        .navigationBarTitleDisplayMode(.inline)
        .task { await viewModel.refresh() }
        .onChange(of: player.current?.videoId) {
            Task { await viewModel.refresh() }
        }
        .confirmationDialog("Delete all separated audio?", isPresented: $confirmDeleteStems, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { viewModel.deleteAllStems() }
        } message: {
            Text("Songs will need to be separated again before you can use Sing with them.")
        }
        .confirmationDialog(
            "Delete this model?",
            isPresented: Binding(get: { modelPendingDeletion != nil }, set: { if !$0 { modelPendingDeletion = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let descriptor = modelPendingDeletion { viewModel.deleteModel(descriptor) }
                modelPendingDeletion = nil
            }
        } message: {
            Text("You can download it again at any time.")
        }
    }

    private func modelRow(_ descriptor: SingModelDescriptor) -> some View {
        let state = viewModel.modelStates[descriptor.id] ?? .notDownloaded
        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(spacing: AppSpacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(descriptor.displayName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    Text(modelSubtitle(descriptor, state: state))
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
                Spacer(minLength: 0)
                modelAction(descriptor, state: state)
            }
            switch state {
            case .downloading(let progress):
                ProgressView(value: progress)
                    .accessibilityLabel("Downloading \(descriptor.displayName)")
                    .accessibilityValue("\(Int((progress * 100).rounded())) percent")
            case .failed(let error):
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            case .ready, .notDownloaded:
                EmptyView()
            }
        }
        .padding(.vertical, 2)
    }

    private func modelSubtitle(_ descriptor: SingModelDescriptor, state: SingModelManager.ModelState) -> String {
        let size = descriptor.totalDownloadSizeBytes.map(viewModel.byteCount)
        switch state {
        case .ready:
            return [String(localized: "Downloaded"), size].compactMap { $0 }.joined(separator: " · ")
        case .downloading(let progress):
            return String(localized: "Downloading… \(Int((progress * 100).rounded()))%")
        case .failed:
            return String(localized: "Download failed")
        case .notDownloaded:
            return size ?? String(localized: "Not downloaded")
        }
    }

    @ViewBuilder
    private func modelAction(_ descriptor: SingModelDescriptor, state: SingModelManager.ModelState) -> some View {
        switch state {
        case .ready:
            Button(role: .destructive) {
                modelPendingDeletion = descriptor
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Delete \(descriptor.displayName)")
            .accessibilityIdentifier("sing-delete-\(descriptor.id.rawValue)")
        case .downloading:
            Button("Cancel") {
                viewModel.cancelDownload(descriptor)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("sing-cancel-download-\(descriptor.id.rawValue)")
        case .failed:
            Button("Retry") {
                viewModel.download(descriptor)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("sing-retry-download-\(descriptor.id.rawValue)")
        case .notDownloaded:
            Button("Download") {
                viewModel.download(descriptor)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("sing-download-\(descriptor.id.rawValue)")
        }
    }
}

@MainActor
final class SingViewModel: ObservableObject {
    @Published private(set) var modelStates: [SingModelID: SingModelManager.ModelState] = [:]
    @Published private(set) var stemsSizeBytes: Int64 = 0
    @Published private(set) var stemsCount: Int = 0
    @Published private(set) var modelsSizeBytes: Int64 = 0

    private let manager = SingModelManager.shared
    private let cache = SingStemCache.shared
    private var downloadTasks: [SingModelID: Task<Void, Never>] = [:]

    var stemsSizeText: String { byteCount(stemsSizeBytes) }
    var modelsSizeText: String { byteCount(modelsSizeBytes) }

    func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func refresh() async {
        for descriptor in SingModelCatalog.all {
            modelStates[descriptor.id] = manager.state(of: descriptor)
        }
        stemsSizeBytes = await cache.totalSizeBytes()
        stemsCount = await cache.entryCount()
        modelsSizeBytes = manager.totalSizeBytes()
    }

    func download(_ descriptor: SingModelDescriptor) {
        guard downloadTasks[descriptor.id] == nil else { return }
        modelStates[descriptor.id] = .downloading(progress: 0)
        let box = WeakSingViewModelBox(self)
        let progress: @Sendable (Double) -> Void = { p in
            Task { @MainActor in box.viewModel?.setDownloadProgress(p, for: descriptor.id) }
        }
        downloadTasks[descriptor.id] = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.manager.download(descriptor, onProgress: progress)
            } catch let error as SingError {
                if error == .cancelled {
                    self.modelStates[descriptor.id] = self.manager.state(of: descriptor)
                } else {
                    self.modelStates[descriptor.id] = .failed(error)
                }
            } catch is CancellationError {
                self.modelStates[descriptor.id] = self.manager.state(of: descriptor)
            } catch {
                self.modelStates[descriptor.id] = .failed(.downloadFailed(error.localizedDescription))
            }
            self.downloadTasks[descriptor.id] = nil
            await self.refresh()
        }
    }

    func setDownloadProgress(_ progress: Double, for id: SingModelID) {
        modelStates[id] = .downloading(progress: progress)
    }

    func cancelDownload(_ descriptor: SingModelDescriptor) {
        downloadTasks[descriptor.id]?.cancel()
        downloadTasks[descriptor.id] = nil
        Task { await refresh() }
    }

    func deleteModel(_ descriptor: SingModelDescriptor) {
        downloadTasks[descriptor.id]?.cancel()
        downloadTasks[descriptor.id] = nil
        manager.delete(descriptor)
        Task { await refresh() }
    }

    func deleteAllStems() {
        Task {
            await cache.removeAll()
            await refresh()
        }
    }
}

private final class WeakSingViewModelBox: @unchecked Sendable {
    weak var viewModel: SingViewModel?
    init(_ viewModel: SingViewModel) { self.viewModel = viewModel }
}
