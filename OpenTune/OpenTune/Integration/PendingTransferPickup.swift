import Foundation
import OpenShare

/**
 * Picks up what the "Transfer to OpenTune" share extension left in the App
 * Group's `PendingTransfers/` folder and hands it to OpenShare: a link is
 * pre-entered on the SDK's link screen, a file (`.openshare`, CSV, M3U, JSON,
 * …) is opened with `OpenShareCenter.open(file:)`, and pasted text is written
 * to a temporary `.txt` file and opened the same way.
 *
 * Mirrors the old stack's pickup semantics: one JSON manifest per item
 * (`{"kind": "url"|"file"|"text", "value": …}`), oldest first, one item per
 * call (the rest wait for the next activation), each manifest consumed once.
 */
@MainActor
enum PendingTransferPickup {
    static let appGroupID = "group.com.opentune.ios"

    /** Consumes the oldest pending item, if any. Safe to call on every activation. */
    static func consumeNext(openShare: OpenShareCenter) async {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else { return }
        let folder = container.appendingPathComponent("PendingTransfers", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        let manifests = entries.filter { $0.pathExtension.lowercased() == "json" }
            .sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        guard let manifest = manifests.first else { return }
        defer { try? FileManager.default.removeItem(at: manifest) }
        guard let data = try? Data(contentsOf: manifest),
              let item = try? JSONDecoder().decode(PendingTransferItem.self, from: data) else { return }
        switch item.kind {
        case "url":
            guard let url = URL(string: item.value) else { return }
            openShare.present(.link(url.absoluteString))
        case "text":
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("txt")
            do {
                try item.value.write(to: temp, atomically: true, encoding: .utf8)
            } catch { return }
            openShare.open(file: temp)
            try? FileManager.default.removeItem(at: temp)
        case "file":
            let name = (item.value as NSString).lastPathComponent
            let fileURL = folder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
            openShare.open(file: fileURL)
            // OpenShare copied the file into its own working folder; the shared copy is spent.
            try? FileManager.default.removeItem(at: fileURL)
        default:
            break
        }
    }
}

private struct PendingTransferItem: Decodable {
    var kind: String
    var value: String
}

private extension URL {
    var creationDate: Date? { (try? resourceValues(forKeys: [.creationDateKey]))?.creationDate }
}
