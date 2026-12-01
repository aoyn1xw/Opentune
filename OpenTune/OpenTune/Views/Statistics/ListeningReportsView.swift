import OpenTuneCore
import SwiftUI
import UniformTypeIdentifiers

struct ListeningReportsView: View {
    private struct Prepared: Sendable {
        var report: ListeningReport
        var files: StatisticsReportFiles?
        var storedBytes: Int64 = 0
    }

    private struct Export: Identifiable {
        let id = UUID()
        let document: StatisticsReportDocument
        let type: UTType
        let name: String
    }

    private struct Format: Identifiable {
        let title: LocalizedStringKey
        let detail: LocalizedStringKey
        let systemImage: String
        let type: UTType
        let url: URL

        var id: String { url.lastPathComponent }
    }

    @State private var period = StatisticsPeriod.month(containing: StatisticsDay.today())
    @State private var export: Export?
    @State private var exportMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                StatisticsPeriodBar(period: $period, kinds: [.month, .year, .custom, .allTime])
                StatisticsLoader(period) { [period] store in
                    let report = try await store.report(for: period)
                    guard !report.summary.isEmpty else { return Prepared(report: report, files: nil) }
                    return Prepared(report: report, files: try? StatisticsReportRenderer.write(report), storedBytes: await store.storageBytes())
                } content: { prepared in
                    if prepared.report.summary.isEmpty {
                        StatisticsEmptyState(
                            title: "Nothing to report for this period",
                            message: "OpenTune has no listening recorded for these dates, so there is no report to export."
                        )
                    } else {
                        content(prepared)
                    }
                }
            }
            .padding(AppSpacing.md)
            .statisticsPage()
        }
        .bottomScrollClearance()
        .background(AppTheme.background)
        .navigationTitle("Listening Reports")
        .navigationBarTitleDisplayMode(.large)
        .fileExporter(
            isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
            document: export?.document,
            contentType: export?.type ?? .data,
            defaultFilename: export?.name
        ) { result in
            if case let .failure(error) = result { exportMessage = error.localizedDescription }
        }
        .alert("Couldn't save the report", isPresented: Binding(get: { exportMessage != nil }, set: { if !$0 { exportMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportMessage ?? "")
        }
        .onDisappear {
            Task.detached(priority: .utility) { StatisticsReportRenderer.removeFiles() }
        }
    }

    @ViewBuilder
    private func content(_ prepared: Prepared) -> some View {
        let summary = prepared.report.summary
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text(StatFormat.period(summary.period))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.subtle)
            Text(StatFormat.duration(summary.totals.listenedMs))
                .font(.system(.largeTitle, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(AppTheme.primaryText)
            Text("\(StatFormat.plays(summary.totals.plays)) · \(summary.uniqueSongs.formatted()) songs · \(summary.uniqueArtists.formatted()) artists · \(summary.activeDays.formatted()) days")
                .font(.subheadline)
                .foregroundStyle(AppTheme.subtle)
            if let since = summary.trackedSince {
                Text("Statistics since \(since.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            }
            StatisticsUntimedNote(totals: summary.totals)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppSpacing.lg)
        .statisticsCard()
        .accessibilityElement(children: .combine)

        if let files = prepared.files {
            VStack(spacing: 0) {
                ForEach(formats(files)) { format in
                    row(format)
                    if format.id != files.json.lastPathComponent { Divider().padding(.leading, AppSpacing.xxl) }
                }
            }
            .statisticsCard()
        } else {
            Label("The report files could not be written. Free up some storage and try again.", systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(AppTheme.subtle)
                .padding(AppSpacing.md)
                .statisticsCard()
        }
        StatisticsFootnote(lines: [
            String(localized: "Reports contain only totals and rankings calculated from the listening OpenTune recorded. They are created on this device and are not uploaded anywhere."),
            String(localized: "Your listening history uses \(ByteCountFormatter.string(fromByteCount: prepared.storedBytes, countStyle: .file)) on this device. Clearing history in Privacy settings erases it."),
        ])
    }

    private func formats(_ files: StatisticsReportFiles) -> [Format] {
        [
            Format(title: "PDF", detail: "A printable summary with top lists and definitions", systemImage: "doc.richtext", type: .pdf, url: files.pdf),
            Format(title: "CSV", detail: "Totals, rankings and daily activity for spreadsheets", systemImage: "tablecells", type: .commaSeparatedText, url: files.csv),
            Format(title: "JSON", detail: "Structured data for your own tools", systemImage: "curlybraces", type: .json, url: files.json),
        ]
    }

    private func row(_ format: Format) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Image(systemName: format.systemImage)
                .font(.title3)
                .foregroundStyle(AppTheme.textAccent)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(format.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text(format.detail)
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            }
            Spacer(minLength: 0)
            Menu {
                ShareLink(item: format.url) { Label("Share", systemImage: "square.and.arrow.up") }
                Button {
                    save(format)
                } label: {
                    Label("Save to Files", systemImage: "folder")
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Export \(format.url.pathExtension.uppercased())")
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.xs)
    }

    private func save(_ format: Format) {
        let url = format.url
        Task {
            let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
            guard let data else {
                exportMessage = String(localized: "The report file is no longer available. Reopen this page and try again.")
                return
            }
            export = Export(document: StatisticsReportDocument(data: data), type: format.type, name: url.lastPathComponent)
        }
    }
}
