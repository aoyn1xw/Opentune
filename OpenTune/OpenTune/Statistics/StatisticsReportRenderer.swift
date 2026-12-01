import OpenTuneCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct StatisticsReportFiles: Sendable {
    var pdf: URL
    var csv: URL
    var json: URL
}

struct StatisticsReportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.pdf, .commaSeparatedText, .json]

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum StatisticsReportRenderer {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("OpenTuneReports", isDirectory: true)
    }

    static func removeFiles() {
        try? FileManager.default.removeItem(at: directory)
    }

    static func write(_ report: ListeningReport) throws -> StatisticsReportFiles {
        removeFiles()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = StatisticsReportFiles(
            pdf: directory.appendingPathComponent(ListeningReportEncoder.fileName(report, extension: "pdf")),
            csv: directory.appendingPathComponent(ListeningReportEncoder.fileName(report, extension: "csv")),
            json: directory.appendingPathComponent(ListeningReportEncoder.fileName(report, extension: "json"))
        )
        try pdf(ListeningReportEncoder.layout(report), footer: footer(report)).write(to: files.pdf, options: .atomic)
        try Data(ListeningReportEncoder.csv(report).utf8).write(to: files.csv, options: .atomic)
        try ListeningReportEncoder.json(report).write(to: files.json, options: .atomic)
        return files
    }

    private static func footer(_ report: ListeningReport) -> String {
        "OpenTune · \(report.generatedAt.formatted(date: .abbreviated, time: .shortened))"
    }

    static func pdf(_ layout: ReportLayout, footer: String) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 48
        let width = page.width - margin * 2
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: "Listening Report", kCGPDFContextCreator as String: "OpenTune"]
        let renderer = UIGraphicsPDFRenderer(bounds: page, format: format)
        let primary = UIColor.black
        let secondary = UIColor.darkGray

        func attributes(_ font: UIFont, _ color: UIColor, alignment: NSTextAlignment = .left, wraps: Bool = false) -> [NSAttributedString.Key: Any] {
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            style.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
            return [.font: font, .foregroundColor: color, .paragraphStyle: style]
        }

        func draw(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, _ attributes: [NSAttributedString.Key: Any]) {
            NSAttributedString(string: text, attributes: attributes).draw(in: CGRect(x: x, y: y, width: width, height: height))
        }

        return renderer.pdfData { context in
            for (number, lines) in layout.pages.enumerated() {
                context.beginPage()
                var y = margin
                for line in lines {
                    switch line {
                    case let .title(text):
                        draw(text, x: margin, y: y, width: width, height: 34, attributes(.boldSystemFont(ofSize: 26), primary))
                        y += 40
                    case let .subtitle(text):
                        draw(text, x: margin, y: y, width: width, height: 18, attributes(.systemFont(ofSize: 13), secondary))
                        y += 18
                    case let .heading(text):
                        y += 12
                        draw(text, x: margin, y: y, width: width, height: 20, attributes(.boldSystemFont(ofSize: 15), primary))
                        y += 24
                    case let .keyValue(key, value):
                        draw(key, x: margin, y: y, width: width * 0.7, height: 16, attributes(.systemFont(ofSize: 11), primary))
                        draw(value, x: margin + width * 0.7, y: y, width: width * 0.3, height: 16, attributes(.monospacedDigitSystemFont(ofSize: 11, weight: .medium), primary, alignment: .right))
                        y += 17
                    case let .row(rank, name, detail, value):
                        draw("\(rank)", x: margin, y: y, width: 24, height: 16, attributes(.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), secondary))
                        draw(detail.isEmpty ? name : "\(name) — \(detail)", x: margin + 28, y: y, width: width * 0.66 - 28, height: 16, attributes(.systemFont(ofSize: 11), primary))
                        draw(value, x: margin + width * 0.66, y: y, width: width * 0.34, height: 16, attributes(.monospacedDigitSystemFont(ofSize: 10, weight: .regular), secondary, alignment: .right))
                        y += 17
                    case let .note(text):
                        draw(text, x: margin, y: y, width: width, height: 30, attributes(.systemFont(ofSize: 10), secondary, wraps: true))
                        y += 32
                    }
                }
                draw("\(footer) · \(number + 1)/\(layout.pages.count)", x: margin, y: page.height - margin + 10, width: width, height: 14, attributes(.systemFont(ofSize: 9), secondary, alignment: .center))
            }
        }
    }
}
