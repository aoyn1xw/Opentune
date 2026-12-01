import OpenShare
import SwiftUI
import UniformTypeIdentifiers

struct TransferExportView: View {
    @EnvironmentObject private var openShare: OpenShareCenter
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    var preselected: Set<String> = []
    var showsDoneButton = false

    @State private var showBackupExporter = false
    @State private var backupDocument = LibraryBackupDocument(data: Data())
    @State private var errorMessage: String?

    var body: some View {
        OpenShareExportView(configuration: openShare.configuration, preselectedPlaylistIDs: preselected)
            .toolbar {
                if showsDoneButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            do {
                                backupDocument = LibraryBackupDocument(data: try library.exportBackup())
                                showBackupExporter = true
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        } label: {
                            Label("Back Up Entire Library", systemImage: "externaldrive")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
            .fileExporter(
                isPresented: $showBackupExporter,
                document: backupDocument,
                contentType: .json,
                defaultFilename: "OpenTune-Library-Backup"
            ) { result in
                switch result {
                case .success:
                    Haptics.notification(.success)
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .alert("Couldn't Export Backup", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }
}
