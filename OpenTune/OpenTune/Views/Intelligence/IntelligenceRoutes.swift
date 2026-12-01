import OpenTuneCore
import SwiftUI

enum IntelligenceDestination: Hashable {
    case dj
    case station(id: String)
    case rediscover(RediscoverCollectionKind)
}

struct IntelligenceDestinationView: View {
    let destination: IntelligenceDestination

    var body: some View {
        switch destination {
        case .dj: DJView()
        case let .station(id): MoodStationDetailView(stationID: id)
        case let .rediscover(kind): RediscoverDetailView(kind: kind)
        }
    }
}
