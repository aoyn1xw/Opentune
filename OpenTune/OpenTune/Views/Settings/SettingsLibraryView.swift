import FoundationModels
import OpenTuneCore
import SwiftUI

/** Settings › Library. Keys unchanged from the old single-page Settings. */
struct LibrarySettingsView: View {
    @EnvironmentObject private var library: Library

    @AppStorage("library.layoutGrid") private var libraryGrid = false

    @State private var exportURL: URL?

    var body: some View {
        Form {
            Section {
                Picker("Library layout", selection: $libraryGrid) {
                    Text("List").tag(false)
                    Text("Grid").tag(true)
                }

                LabeledContent("Liked songs") {
                    Text("\(library.liked.count)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                }
                LabeledContent("Playlists") {
                    Text("\(library.playlists.count)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                }
                LabeledContent("Saved collections") {
                    Text("\(library.saved.count)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                }
            }

            Section {
                Button {
                    exportLibraryBackup()
                } label: {
                    Label("Export library backup (JSON)", systemImage: "square.and.arrow.up")
                }
            } footer: {
                Text("A backup holds your playlists, likes, history and settings. It stays on this device until you share it.")
            }
        }
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: Binding(
            get: { exportURL.map { SettingsExportFile(url: $0) } },
            set: { if $0 == nil { exportURL = nil } }
        )) { item in
            ShareSheet(items: [item.url])
        }
    }

    private func exportLibraryBackup() {
        let data = library.exportBackup()
        let filename = "OpenTune-Backup-\(Int(Date().timeIntervalSince1970)).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try? data.write(to: url, options: .atomic)
        exportURL = url
    }
}

private struct SettingsExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

/** Settings › Library Intelligence. Keys unchanged from the old single-page Settings. */
struct IntelligenceSettingsView: View {
    @EnvironmentObject private var library: Library

    @AppStorage("discovery.personalizationEnabled") private var personalizationEnabled = true

    @State private var confirmResetProfile = false

    private var appleIntelligenceAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    var body: some View {
        Form {
            Section {
                Toggle("Personalized mixes & collections", isOn: $personalizationEnabled)

                LabeledContent("Apple Intelligence") {
                    Text(appleIntelligenceAvailable ? "Available" : "Not available")
                        .foregroundStyle(AppTheme.subtle)
                }
            } footer: {
                Text("Recommendations are computed on-device. Apple Intelligence refines them when it is available; the deterministic recommendations keep working when it is not.")
            }

            Section {
                Button(role: .destructive) {
                    confirmResetProfile = true
                } label: {
                    Label("Clear listening history & reset recommendations", systemImage: "arrow.counterclockwise")
                }
            } footer: {
                Text("This clears your listening history — including the statistics computed from it — and the signals used for personalized mixes and recommendations.")
            }
        }
        .navigationTitle("Library Intelligence")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear listening history & reset recommendations?", isPresented: $confirmResetProfile, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                library.clearHistory()
            }
        } message: {
            Text("This deletes all listening history and resets your statistics, personalized mixes and recommendations.")
        }
    }
}
