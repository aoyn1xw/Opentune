#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

extension View {
    @ViewBuilder
    func osOnChange<Value: Equatable>(of value: Value, perform action: @escaping (Value) -> Void) -> some View {
        if #available(iOS 17.0, macOS 14.0, visionOS 1.0, *) {
            onChange(of: value) { _, newValue in action(newValue) }
        } else {
            onChange(of: value) { newValue in action(newValue) }
        }
    }

    func osErrorAlert(_ title: String, message: Binding<String?>) -> some View {
        alert(title, isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }

    @ViewBuilder
    func osInlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

struct OSUnavailableView<Actions: View>: View {
    let title: String
    let systemImage: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        Group {
            if #available(iOS 17.0, macOS 14.0, visionOS 1.0, *) {
                ContentUnavailableView {
                    Label(title, systemImage: systemImage)
                } description: {
                    Text(message)
                } actions: {
                    actions()
                }
            } else {
                VStack(spacing: OSMetrics.spacingM) {
                    Image(systemName: systemImage)
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(title).font(.headline)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    actions()
                }
                .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension OSUnavailableView where Actions == EmptyView {
    init(title: String, systemImage: String, message: String) {
        self.init(title: title, systemImage: systemImage, message: message) { EmptyView() }
    }
}

struct OSPlaylistRow: View {
    let playlist: OpenShareLibraryPlaylist
    var isSelected: Bool
    var order: Int?

    @Environment(\.osBrandAccent) private var accent

    var body: some View {
        HStack(spacing: OSMetrics.spacingM) {
            OSArtworkView(url: playlist.artwork?.url, size: OSMetrics.rowArtwork, symbol: "music.note.list")
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(playlist.trackCount == 1 ? "1 song" : "\(playlist.trackCount) songs")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: OSMetrics.spacingS)
            if isSelected, let order {
                Text("\(order)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(accent, in: Circle())
                    .accessibilityHidden(true)
            } else {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accent : Color.secondary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct OSTrackLine: View {
    let title: String
    let subtitle: String
    var symbol: String?
    var tint: Color = .secondary
    var artworkURL: URL?

    var body: some View {
        HStack(spacing: OSMetrics.spacingM) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24)
                    .accessibilityHidden(true)
            } else if artworkURL != nil {
                OSArtworkView(url: artworkURL, size: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).lineLimit(2)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

struct OSProgressRow: View {
    let label: String
    var completed: Int = 0
    var total: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            if let total, total > 0 {
                ProgressView(value: Double(min(completed, total)), total: Double(total)) {
                    Text(label).font(.subheadline)
                } currentValueLabel: {
                    Text("\(min(completed, total)) of \(total)").monospacedDigit()
                }
            } else {
                ProgressView {
                    Text(label).font(.subheadline)
                }
                .progressViewStyle(.linear)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
