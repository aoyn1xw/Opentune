import OpenTuneCore
import SwiftUI
import UniformTypeIdentifiers

struct AudioSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RoutedStack {
            AudioEffectsForm()
                .navigationTitle("Equalizer & Audio")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

struct EqualizerPresetDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
