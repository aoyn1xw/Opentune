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
                            backupDocument = LibraryBackupDocument(data: library.exportBackup())
                            showBackupExporter = true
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
                if case .success = result { Haptics.notification(.success) }
            }
    }
}
