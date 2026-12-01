import OpenTuneCore
import SwiftUI

enum OfflineDestination: Hashable {
    case mixes
    case mix(OfflineMixKind)
}

struct OfflineDestinationView: View {
    let destination: OfflineDestination

    var body: some View {
        switch destination {
        case .mixes: OfflineMixListView()
        case let .mix(kind): OfflineMixView(kind: kind)
        }
    }
}
