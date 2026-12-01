import FoundationModels
import OpenTuneCore
import SwiftUI

struct LibrarySettingsView: View {
    @EnvironmentObject private var library: Library

    @AppStorage("library.layoutGrid") private var libraryGrid = false
    @AppStorage("discovery.personalizationEnabled") private var personalizationEnabled = true

    @State private var exportURL: URL?
    @State private var errorMessage: String?
    @State private var confirmResetProfile = false

    private var appleIntelligenceAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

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
                Toggle("Personalized mixes & collections", isOn: $personalizationEnabled)

                LabeledContent("Apple Intelligence") {
                    Text(appleIntelligenceAvailable ? "Available" : "Not available")
                        .foregroundStyle(AppTheme.subtle)
                }
            } header: {
                Text("Library Intelligence")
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
        .alert("Couldn't Export Backup", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(item: Binding(
            get: { exportURL.map { SettingsExportFile(url: $0) } },
            set: { if $0 == nil { exportURL = nil } }
        )) { item in
            ShareSheet(items: [item.url])
        }
        .confirmationDialog("Clear listening history & reset recommendations?", isPresented: $confirmResetProfile, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                library.clearHistory()
            }
        } message: {
            Text("This deletes all listening history and resets your statistics, personalized mixes and recommendations.")
        }
    }

    private func exportLibraryBackup() {
        exportURL = nil
        do {
            let data = try library.exportBackup()
            let filename = "OpenTune-Backup-\(Int(Date().timeIntervalSince1970)).json"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
            try data.write(to: url, options: .atomic)
            exportURL = url
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct SettingsExportFile: Identifiable {
    let id = UUID()
    let url: URL
}
