import SwiftUI

/**
 * How to get an Apple Music playlist into a file OpenTune can import.
 * Wording follows Apple's "Save a copy of a playlist in Music on Mac"
 * (support.apple.com/guide/music/mus27cd5060f/mac): File › Library › Export
 * Playlist, format XML or Text files. iPhone and iPad have no export.
 */
enum AppleMusicExportGuide {
    struct Section: Identifiable, Hashable {
        let id: String
        let title: String
        let steps: [String]
        let note: String?
    }

    static let sections: [Section] = [
        Section(
            id: "mac",
            title: String(localized: "On a Mac"),
            steps: [
                String(localized: "Open the Music app."),
                String(localized: "Select the playlist in the sidebar."),
                String(localized: "Choose File › Library › Export Playlist…"),
                String(localized: "Choose XML (or Text files) as the format and save."),
                String(localized: "Move the file to this iPhone or iPad (AirDrop, iCloud Drive or Files), then import it in OpenTune."),
            ],
            note: String(localized: "To export every playlist at once, choose File › Library › Export Library… — OpenTune can import that XML file too.")
        ),
        Section(
            id: "windows",
            title: String(localized: "On a Windows PC"),
            steps: [
                String(localized: "In iTunes, select the playlist."),
                String(localized: "Choose File › Library › Export Playlist…"),
                String(localized: "Save as XML (or Text files), then move the file to this device and import it."),
            ],
            note: nil
        ),
        Section(
            id: "iphone",
            title: String(localized: "On iPhone or iPad"),
            steps: [
                String(localized: "The Music app on iPhone and iPad can't export playlists to a file."),
                String(localized: "Connect Apple Music in OpenTune to read your library directly, or"),
                String(localized: "For a public playlist, use Share › Copy Link in Music and paste the link into OpenTune."),
            ],
            note: String(localized: "Links to playlists in your personal library (they contain “/library/”) only work for you; share the playlist publicly first, or use the Mac route.")
        ),
    ]

    /** What an export contains; songs themselves are never included. */
    static let footnote = String(localized: "Exports contain song information and playlist order only — never the audio. OpenTune matches each song to its own catalog.")
}

/** Sheet listing `AppleMusicExportGuide`. */
struct AppleMusicExportGuideView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(AppleMusicExportGuide.sections) { section in
                Section {
                    ForEach(Array(section.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1).")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Text(step)
                        }
                    }
                } header: {
                    Text(section.title)
                } footer: {
                    if let note = section.note { Text(note) }
                }
            }
            Section {
                Text(AppleMusicExportGuide.footnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Export from Apple Music")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}
