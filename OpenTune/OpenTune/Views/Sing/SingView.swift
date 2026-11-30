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

    var body: some View {
        List {
            Section("This Song") {
                if let song = player.current {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(song.title)
                            .font(.headline)
                        Text(song.artist)
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.subtle)
                    }
                    SingVocalLevelControl()
                } else {
                    Text("Nothing is playing.")
                        .foregroundStyle(AppTheme.subtle)
                }
            }

            Section("Models") {
                ForEach(SingModelCatalog.all, id: \.id) { descriptor in
                    modelRow(descriptor)
                }
            }

            Section("Storage") {
                LabeledContent("Separated stems", value: viewModel.stemsSizeText)
                LabeledContent("Songs with stems", value: "\(viewModel.stemsCount)")
                LabeledContent("Downloaded models", value: viewModel.modelsSizeText)
                if viewModel.stemsCount > 0 {
                    Button("Delete All Stems", role: .destructive) {
                        viewModel.deleteAllStems()
                    }
                }
            }

            Section("About") {
                Text(SingModelCatalog.attributionText)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
                Text("Separation runs entirely on this device, on downloaded songs only. Stems are cached per song until the source file or the model changes.")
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
    }

    @ViewBuilder
    private func modelRow(_ descriptor: SingModelDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(descriptor.displayName)
                        .font(.headline)
                    Text(descriptor.shortDescription)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
                Spacer()
                Text(descriptor.license)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AppTheme.card, in: Capsule())
            }
            HStack {
                if let size = descriptor.totalDownloadSizeBytes {
                    Text(viewModel.byteCount(size))
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
                Spacer()
                modelAction(descriptor)
            }
            switch viewModel.modelStates[descriptor.id] {
            case .downloading(let progress):
                HStack(spacing: 8) {
                    ProgressView(value: progress)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                .accessibilityLabel("Downloading \(descriptor.displayName)")
                .accessibilityValue("\(Int((progress * 100).rounded())) percent")
            case .failed(let error):
                Text(error.localizedDescription)
                    .font(.caption)
                    .foregroundStyle(.red)
            case .notDownloaded where !descriptor.downloadable:
                Text(descriptor.conversionStatus ?? "This model cannot be downloaded yet.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func modelAction(_ descriptor: SingModelDescriptor) -> some View {
        switch viewModel.modelStates[descriptor.id] {
        case .ready:
            Button("Delete", role: .destructive) {
                viewModel.deleteModel(descriptor)
            }
            .buttonStyle(.bordered)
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
            .disabled(!descriptor.downloadable)
            .accessibilityIdentifier("sing-retry-download-\(descriptor.id.rawValue)")
        case .notDownloaded, nil:
            Button("Download") {
                viewModel.download(descriptor)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!descriptor.downloadable)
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
