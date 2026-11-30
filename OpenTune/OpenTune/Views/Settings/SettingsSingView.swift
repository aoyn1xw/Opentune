import OpenTuneCore
import SwiftUI

/**
 * Settings › Sing. Drives the real `SingModelManager` (wave-3 Sing slice)
 * and `SingStemCache` — model state, downloads, storage, and cached stems.
 *
 * The manager is a plain `@unchecked Sendable` class, not an
 * `ObservableObject`, so this view polls its state (`state(of:)`) while a
 * download is in flight and refreshes after every action. Downloads are
 * never silent: the user sees the size first, the files are SHA-256
 * verified before they are kept, and a model with no verified artifact
 * (SCNet before conversion, UMX-HQ before validation) shows its
 * `conversionStatus` instead of a Download button.
 */
struct SingSettingsView: View {
    private let manager = SingModelManager.shared

    @State private var states: [SingModelID: SingModelManager.ModelState] = [:]
    @State private var totalBytes: Int64 = 0
    @State private var stemBytes: Int64 = 0
    @State private var stemCount = 0
    @State private var downloadingID: SingModelID?
    @State private var downloadError: String?
    @State private var confirmDeleteID: SingModelID?
    @State private var confirmClearStems = false

    var body: some View {
        Form {
            ForEach(SingModelCatalog.all, id: \.id) { descriptor in
                Section {
                    Text(descriptor.shortDescription)
                        .font(.footnote)
                        .foregroundStyle(AppTheme.subtle)

                    LabeledContent("Status") {
                        Text(statusText(for: descriptor))
                            .foregroundStyle(AppTheme.subtle)
                    }

                    if let size = descriptor.totalDownloadSizeBytes {
                        LabeledContent("Download size") {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .foregroundStyle(AppTheme.subtle)
                                .monospacedDigit()
                        }
                    }

                    LabeledContent("License") {
                        Text(descriptor.license)
                            .foregroundStyle(AppTheme.subtle)
                    }

                    if case .downloading(let progress) = states[descriptor.id] {
                        ProgressView(value: progress) {
                            Text("Downloading model")
                        }
                        .accessibilityValue("\(Int(progress * 100)) percent")
                    }

                    if case .failed(let error) = states[descriptor.id] {
                        Text(error.localizedDescription)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    if !descriptor.downloadable, let status = descriptor.conversionStatus {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(AppTheme.subtle)
                    }

                    if descriptor.downloadable, states[descriptor.id] != .ready {
                        Button {
                            startDownload(descriptor)
                        } label: {
                            Label(states[descriptor.id] == nil || states[descriptor.id] == .notDownloaded ? "Download model" : "Retry download", systemImage: "arrow.down.circle")
                        }
                        .disabled(downloadingID != nil)
                    }

                    if states[descriptor.id] == .ready {
                        Button(role: .destructive) {
                            confirmDeleteID = descriptor.id
                        } label: {
                            Label("Delete model", systemImage: "trash")
                        }
                    }
                } header: {
                    Text(descriptor.displayName)
                } footer: {
                    Text(descriptor.attribution)
                        .font(.caption)
                }
            }

            Section("Storage") {
                LabeledContent("Models on disk") {
                    Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                LabeledContent("Cached stems") {
                    Text("\(stemCount) songs · \(ByteCountFormatter.string(fromByteCount: stemBytes, countStyle: .file))")
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }

                Button(role: .destructive) {
                    confirmClearStems = true
                } label: {
                    Label("Clear cached stems", systemImage: "trash")
                }
                .disabled(stemCount == 0)
            } footer: {
                Text("Sing separates vocals on-device. It works for downloaded and imported tracks — streamed tracks can't be separated, because the audio isn't available as local PCM. A song is separated once, in the background, and its stems are cached until the source file or the model changes. Nothing is uploaded.")
            }
        }
        .navigationTitle("Sing")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            refresh()
        }
        .task(id: downloadingID) {
            // Poll while a download runs: the manager reports progress
            // through `state(of:)`, and the download task below reports
            // completion or failure.
            guard downloadingID != nil else { return }
            while downloadingID != nil {
                refresh()
                try? await Task.sleep(for: .seconds(0.5))
            }
        }
        .alert("Model download failed", isPresented: Binding(
            get: { downloadError != nil },
            set: { if !$0 { downloadError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(downloadError ?? "")
        }
        .confirmationDialog("Delete this model?", isPresented: Binding(
            get: { confirmDeleteID != nil },
            set: { if !$0 { confirmDeleteID = nil } }
        ), titleVisibility: .visible) {
            Button("Delete Model", role: .destructive) {
                if let id = confirmDeleteID,
                   let descriptor = SingModelCatalog.descriptor(for: id) {
                    manager.delete(descriptor)
                    refresh()
                }
                confirmDeleteID = nil
            }
        } message: {
            Text("Cached stems keep working, but new separations will need the model again.")
        }
        .confirmationDialog("Clear all cached stems?", isPresented: $confirmClearStems, titleVisibility: .visible) {
            Button("Clear Stems", role: .destructive) {
                SingStemCache.shared.removeAll()
                refresh()
            }
        } message: {
            Text("Songs will need to be separated again the next time you use Sing on them.")
        }
    }

    private func statusText(for descriptor: SingModelDescriptor) -> String {
        switch states[descriptor.id] {
        case .ready: return String(localized: "Downloaded")
        case .downloading: return String(localized: "Downloading")
        case .failed: return String(localized: "Download failed")
        case .notDownloaded, nil:
            return descriptor.downloadable ? String(localized: "Not downloaded") : String(localized: "Not available yet")
        }
    }

    private func startDownload(_ descriptor: SingModelDescriptor) {
        downloadingID = descriptor.id
        downloadError = nil
        Task {
            do {
                try await manager.download(descriptor)
            } catch let singError as SingError {
                // Downcast: SingError carries its own localizedDescription;
                // the generic Error one would not use it.
                downloadError = singError.localizedDescription
            } catch {
                downloadError = error.localizedDescription
            }
            downloadingID = nil
            refresh()
        }
    }

    private func refresh() {
        states = Dictionary(
            uniqueKeysWithValues: SingModelCatalog.all.map { ($0.id, manager.state(of: $0)) }
        )
        totalBytes = manager.totalSizeBytes()
        stemBytes = SingStemCache.shared.totalSizeBytes()
        stemCount = SingStemCache.shared.entryCount()
    }
}
