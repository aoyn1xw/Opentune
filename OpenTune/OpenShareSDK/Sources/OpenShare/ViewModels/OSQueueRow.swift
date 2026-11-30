#if canImport(SwiftUI)
import Foundation
import OpenShareCore
import SwiftUI

@MainActor
final class OSQueueRow: ObservableObject, Identifiable {
    nonisolated let id: String
    @Published private(set) var item: OpenShareTransferItem

    init(item: OpenShareTransferItem) {
        id = item.id
        self.item = item
    }

    func update(_ item: OpenShareTransferItem) {
        guard item != self.item else { return }
        self.item = item
    }
}

enum OSQueueFilter: String, CaseIterable, Identifiable {
    case all, queued, active, done, failed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .queued: return "Queued"
        case .active: return "Active"
        case .done: return "Done"
        case .failed: return "Failed"
        }
    }

    func includes(_ state: OpenShareTrackTransferState) -> Bool {
        switch self {
        case .all: return true
        case .queued: return state == .queued
        case .active: return state == .inProgress
        case .done: return state == .done
        case .failed: return state == .error
        }
    }

    func count(in counts: OpenShareTransferCounts) -> Int {
        switch self {
        case .all: return counts.total
        case .queued: return counts.queued
        case .active: return counts.inProgress
        case .done: return counts.done
        case .failed: return counts.failed
        }
    }
}
#endif
