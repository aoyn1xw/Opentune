import SwiftUI
import UIKit
import UniformTypeIdentifiers

/**
 * "Transfer to OpenTune" in the system Share Sheet. It accepts one playlist
 * link, a block of text, or a playlist file, and hands it to the app through
 * the shared App Group. Extensions can't launch their app, so it asks the
 * user to open OpenTune, which picks the item up when it becomes active.
 */
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task { await model.receive(providers) }
    }
}

@MainActor
final class ShareModel: ObservableObject {
    enum State: Equatable {
        case working
        case saved(String)
        case failed(String)
    }

    @Published var state: State = .working
    var finish: () -> Void = {}

    /** Largest shared file accepted; matches the app's archive limit. */
    private static let maxFileBytes: Int64 = 512 * 1024 * 1024

    func receive(_ providers: [NSItemProvider]) async {
        do {
            if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
                let url = try await loadURL(provider, type: .fileURL)
                try PendingTransferInbox.saveFile(at: url, maxBytes: Self.maxFileBytes)
                state = .saved(url.lastPathComponent)
            } else if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }) {
                let url = try await loadURL(provider, type: .url)
                guard url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "spotify" else {
                    throw ShareError.unsupported
                }
                try PendingTransferInbox.save(kind: "url", value: url.absoluteString)
                state = .saved(url.host ?? url.absoluteString)
            } else if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }) {
                let text = try await loadText(provider)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.utf8.count <= 2_000_000 else { throw ShareError.unsupported }
                let isLink = !trimmed.contains("\n") && (trimmed.hasPrefix("https://") || trimmed.hasPrefix("spotify:"))
                try PendingTransferInbox.save(kind: isLink ? "url" : "text", value: trimmed)
                state = .saved(isLink ? trimmed : String(localized: "Shared text"))
            } else {
                throw ShareError.unsupported
            }
        } catch {
            state = .failed((error as? ShareError)?.message ?? error.localizedDescription)
        }
    }

    private func loadURL(_ provider: NSItemProvider, type: UTType) async throws -> URL {
        if type == .fileURL {
            // Copy while the provider's temporary file still exists.
            return try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.data.identifier) { url, error in
                    guard let url else { return continuation.resume(throwing: error ?? ShareError.unsupported) }
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                        .appendingPathComponent(url.lastPathComponent)
                    do {
                        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try FileManager.default.copyItem(at: url, to: copy)
                        continuation.resume(returning: copy)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                if let url { continuation.resume(returning: url) } else { continuation.resume(throwing: error ?? ShareError.unsupported) }
            }
        }
    }

    private func loadText(_ provider: NSItemProvider) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { text, error in
                if let text { continuation.resume(returning: text) } else { continuation.resume(throwing: error ?? ShareError.unsupported) }
            }
        }
    }
}

enum ShareError: Error {
    case unsupported
    case noAppGroup
    case tooLarge

    var message: String {
        switch self {
        case .unsupported: return String(localized: "OpenTune can import playlist links, playlist files and track lists.")
        case .noAppGroup: return String(localized: "OpenTune couldn't reach its shared storage. Open OpenTune and import from there instead.")
        case .tooLarge: return String(localized: "This file is too large to import.")
        }
    }
}

/** The App Group folder the app reads when it becomes active (see PendingTransferPickup: the app opens shared items with OpenShare). */
enum PendingTransferInbox {
    static let appGroupID = "group.com.opentune.ios"

    private static func directory() throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            throw ShareError.noAppGroup
        }
        let dir = container.appendingPathComponent("PendingTransfers", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func save(kind: String, value: String) throws {
        let id = UUID().uuidString
        let payload = try JSONSerialization.data(withJSONObject: ["kind": kind, "value": value, "createdAt": Date().timeIntervalSince1970])
        try payload.write(to: try directory().appendingPathComponent("\(id).json"), options: .atomic)
    }

    static func saveFile(at url: URL, maxBytes: Int64) throws {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard size <= maxBytes else { throw ShareError.tooLarge }
        let id = UUID().uuidString
        // Only the last path component is kept, so a crafted name can't escape the folder.
        let safeName = url.lastPathComponent.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
        let stored = "\(id)-\(safeName)"
        try FileManager.default.copyItem(at: url, to: try directory().appendingPathComponent(stored))
        try save(kind: "file", value: stored)
    }
}

private struct ShareView: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                switch model.state {
                case .working:
                    ProgressView("Preparing…")
                case let .saved(name):
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("Ready to transfer")
                        .font(.headline)
                    Text(name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text("Open OpenTune to choose playlists and start the transfer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                case let .failed(message):
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(message)
                        .multilineTextAlignment(.center)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Transfer to OpenTune")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.finish() }
                        .disabled(model.state == .working)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}
