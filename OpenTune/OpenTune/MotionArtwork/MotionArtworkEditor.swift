import CoreTransferable
import OpenTuneCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct MotionArtworkTarget: Hashable, Sendable {
    let keys: [String]
    let title: String

    static func album(browseId: String, title: String, songs: [Song]) -> MotionArtworkTarget {
        MotionArtworkTarget(keys: MotionArtworkPolicy.albumKeys(browseId: browseId, title: title, songs: songs), title: title)
    }

    static func song(_ song: Song) -> MotionArtworkTarget {
        MotionArtworkTarget(keys: MotionArtworkPolicy.songKey(song.videoId).map { [$0] } ?? [], title: song.title)
    }
}

private struct MotionArtworkMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("motion-import-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return MotionArtworkMovie(url: copy)
        }
    }
}

@MainActor
@Observable
final class MotionArtworkEditorModel {
    var showsPhotos = false
    var showsFiles = false
    var photoItem: PhotosPickerItem?
    var errorMessage: String?
    private(set) var isProcessing = false
    private(set) var hasArtwork = false
    @ObservationIgnored private var work: Task<Void, Never>?

    static let fileTypes: [UTType] = [.movie, .video, .gif, .png, .webP] + [UTType("public.heics")].compactMap { $0 }

    func refresh(_ target: MotionArtworkTarget?) async {
        guard let target, !target.keys.isEmpty else {
            hasArtwork = false
            return
        }
        hasArtwork = await MotionArtworkManager.shared.hasUserArtwork(keys: target.keys)
    }

    func importFile(_ result: Result<URL, Error>, for target: MotionArtworkTarget) {
        switch result {
        case .success(let url):
            run(target) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try await MotionArtworkManager.shared.addUserArtwork(from: url, keys: target.keys, title: target.title)
            }
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled { errorMessage = error.localizedDescription }
        }
    }

    func importPhoto(for target: MotionArtworkTarget) {
        guard let item = photoItem else { return }
        photoItem = nil
        run(target) {
            guard let movie = try await item.loadTransferable(type: MotionArtworkMovie.self) else { throw MotionArtworkError.unreadable }
            defer { try? FileManager.default.removeItem(at: movie.url) }
            try await MotionArtworkManager.shared.addUserArtwork(from: movie.url, keys: target.keys, title: target.title)
        }
    }

    func remove(_ target: MotionArtworkTarget) {
        run(target) {
            try await MotionArtworkManager.shared.removeUserArtwork(keys: target.keys)
        }
    }

    private func run(_ target: MotionArtworkTarget, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !target.keys.isEmpty else { return }
        work?.cancel()
        isProcessing = true
        work = Task {
            do {
                try await operation()
                Haptics.notification(.success)
            } catch is CancellationError {
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            guard !Task.isCancelled else { return }
            isProcessing = false
            await refresh(target)
        }
    }
}

struct MotionArtworkMenuItems: View {
    let model: MotionArtworkEditorModel
    let target: MotionArtworkTarget

    var body: some View {
        Menu {
            Button {
                model.showsPhotos = true
            } label: {
                Label("Choose from Photos…", systemImage: "photo.on.rectangle")
            }
            Button {
                model.showsFiles = true
            } label: {
                Label("Choose File…", systemImage: "folder")
            }
        } label: {
            Label(model.hasArtwork ? "Replace Motion Artwork…" : "Add Motion Artwork…", systemImage: "livephoto.play")
        }
        .disabled(model.isProcessing)

        if model.hasArtwork {
            Button(role: .destructive) {
                model.remove(target)
            } label: {
                Label("Remove Motion Artwork", systemImage: "trash")
            }
        }
    }
}

struct MotionArtworkStatusLabel: View {
    let model: MotionArtworkEditorModel

    var body: some View {
        if model.isProcessing {
            Label("Preparing motion artwork…", systemImage: "livephoto.play")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textAccent)
                .padding(.bottom, AppSpacing.sm)
        }
    }
}

private struct MotionArtworkEditorModifier: ViewModifier {
    @Bindable var model: MotionArtworkEditorModel
    let target: MotionArtworkTarget?
    @ObservedObject private var manager = MotionArtworkManager.shared

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $model.showsPhotos, selection: $model.photoItem, matching: .videos, preferredItemEncoding: .current)
            .fileImporter(isPresented: $model.showsFiles, allowedContentTypes: MotionArtworkEditorModel.fileTypes, allowsMultipleSelection: false) { result in
                guard let target else { return }
                model.importFile(result.flatMap { urls in urls.first.map(Result.success) ?? .failure(CocoaError(.userCancelled)) }, for: target)
            }
            .onChange(of: model.photoItem) { _, item in
                guard item != nil, let target else { return }
                model.importPhoto(for: target)
            }
            .alert("Motion Artwork", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .task(id: RefreshID(target: target, revision: manager.revision)) {
                await model.refresh(target)
            }
    }

    private struct RefreshID: Hashable {
        let target: MotionArtworkTarget?
        let revision: Int
    }
}

extension View {
    func motionArtworkEditor(_ model: MotionArtworkEditorModel, target: MotionArtworkTarget?) -> some View {
        modifier(MotionArtworkEditorModifier(model: model, target: target))
    }
}
