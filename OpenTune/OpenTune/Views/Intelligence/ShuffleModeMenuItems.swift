import OpenTuneCore
import SwiftUI

struct ShuffleModeMenuItems: View {
    @EnvironmentObject private var player: Player
    @ObservedObject private var controller = IntelligentShuffleController.shared

    var body: some View {
        Picker("Shuffle Mode", selection: $player.shuffleMode) {
            ForEach(ShuffleMode.allCases) { mode in
                Label(LocalizedStringKey(mode.title), systemImage: mode == .intelligent ? "sparkles" : "shuffle")
                    .tag(mode)
            }
        }
        Section {
            Toggle(isOn: $controller.includeRecommendations) {
                Text("Include Recommendations")
                Text("Adds a few related songs from outside this list")
            }
            .disabled(player.shuffleMode != .intelligent)
        }
    }
}
