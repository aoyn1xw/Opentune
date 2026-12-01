import SwiftUI

enum AudioDestination: Hashable {
    case outputProfiles
    case transitionOverrides
}

struct AudioDestinationView: View {
    let destination: AudioDestination

    var body: some View {
        switch destination {
        case .outputProfiles: AudioOutputProfilesView()
        case .transitionOverrides: TransitionOverridesView()
        }
    }
}
