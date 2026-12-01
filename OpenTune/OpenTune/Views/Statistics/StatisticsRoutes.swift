import OpenTuneCore
import SwiftUI

enum StatisticsDestination: Hashable {
    case replay
    case timeline(artistKey: String?, artistName: String?, day: Int?)
    case artists
    case artistInsights(key: String)
    case streaks
    case evolution
    case calendar
    case charts
    case reports

    static let fullTimeline = StatisticsDestination.timeline(artistKey: nil, artistName: nil, day: nil)
}

struct StatisticsDestinationView: View {
    let destination: StatisticsDestination

    var body: some View {
        switch destination {
        case .replay: ReplayView()
        case let .timeline(artistKey, artistName, day):
            ListeningTimelineView(artistKey: artistKey, artistName: artistName, day: day)
        case .artists: ArtistInsightsListView()
        case let .artistInsights(key): ArtistInsightsView(artistKey: key)
        case .streaks: ListeningStreaksView()
        case .evolution: MusicEvolutionView()
        case .calendar: ListeningCalendarView()
        case .charts: PersonalChartsView()
        case .reports: ListeningReportsView()
        }
    }
}
