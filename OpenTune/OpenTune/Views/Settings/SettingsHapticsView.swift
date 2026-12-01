import SwiftUI

struct HapticsSettingsView: View {
    @EnvironmentObject private var haptics: MusicHapticsManager

    var body: some View {
        Form {
            HapticsSettingsSection(haptics: haptics)
        }
        .navigationTitle("Haptics")
        .navigationBarTitleDisplayMode(.inline)
    }
}
