import Foundation

public enum SingModelID: String, Codable, Sendable, CaseIterable {
    case scnet
    case uvrmdxVocFT = "uvr-mdx-voc-ft"
    case umxhq

    public static let fallbackOrder: [SingModelID] = [.scnet, .uvrmdxVocFT, .umxhq]
}

public struct SingModelDownloadFile: Codable, Sendable, Hashable {
    public var relativePath: String
    public var url: URL
    public var expectedSizeBytes: Int64?
    public var sha256Hex: String?
    public var verifyBySizeOnly: Bool

    public init(relativePath: String, url: URL, expectedSizeBytes: Int64? = nil, sha256Hex: String? = nil, verifyBySizeOnly: Bool = false) {
        self.relativePath = relativePath
        self.url = url
        self.expectedSizeBytes = expectedSizeBytes
        self.sha256Hex = sha256Hex
        self.verifyBySizeOnly = verifyBySizeOnly
    }
}

public enum SingModelOutputKind: String, Codable, Sendable {
    case allStems
    case vocalsOnly
}

public struct SingModelDescriptor: Codable, Sendable, Hashable {
    public var id: SingModelID
    public var displayName: String
    public var shortDescription: String
    public var license: String
    public var attribution: String
    public var sourceURL: URL
    public var files: [SingModelDownloadFile]
    public var totalDownloadSizeBytes: Int64? {
        let sizes = files.compactMap(\.expectedSizeBytes)
        guard sizes.count == files.count, !files.isEmpty else { return nil }
        return sizes.reduce(0, +)
    }
    public var downloadable: Bool {
        !files.isEmpty && files.allSatisfy { $0.sha256Hex != nil || ($0.verifyBySizeOnly && $0.expectedSizeBytes != nil) }
    }

    public var sampleRate: Double
    public var segmentSamples: Int
    public var framesPerSegment: Int
    public var fftSize: Int
    public var hopSize: Int
    public var outputKind: SingModelOutputKind
    public var vocalsStemIndex: Int
    public var outputFeatureName: String?
    public var inputFeatureName: String?
    public var onnxSource: SingModelDownloadFile?
    public var conversionStatus: String?

    public init(
        id: SingModelID, displayName: String, shortDescription: String, license: String,
        attribution: String, sourceURL: URL, files: [SingModelDownloadFile],
        sampleRate: Double, segmentSamples: Int, framesPerSegment: Int, fftSize: Int, hopSize: Int,
        outputKind: SingModelOutputKind, vocalsStemIndex: Int = 0, outputFeatureName: String? = nil,
        inputFeatureName: String? = nil,
        onnxSource: SingModelDownloadFile? = nil, conversionStatus: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.shortDescription = shortDescription
        self.license = license
        self.attribution = attribution
        self.sourceURL = sourceURL
        self.files = files
        self.sampleRate = sampleRate
        self.segmentSamples = segmentSamples
        self.framesPerSegment = framesPerSegment
        self.fftSize = fftSize
        self.hopSize = hopSize
        self.outputKind = outputKind
        self.vocalsStemIndex = vocalsStemIndex
        self.outputFeatureName = outputFeatureName
        self.inputFeatureName = inputFeatureName
        self.onnxSource = onnxSource
        self.conversionStatus = conversionStatus
    }
}

public enum SingEligibility: Equatable, Sendable {
    case eligible
    case noSong
    case streamOnly
    case localFileUnavailable
}

public enum SingSeparationState: Equatable, Sendable {
    case notSeparated
    case separating(progress: Double)
    case ready
    case failed(SingError)
}

public struct SingSeparatedStems: Sendable {
    public var videoId: String
    public var vocalsURL: URL
    public var instrumentalURL: URL
    public var modelID: SingModelID
    public var sourceSHA256Hex: String
    public var durationSeconds: Double
    public var sampleRate: Double

    public init(
        videoId: String, vocalsURL: URL, instrumentalURL: URL, modelID: SingModelID,
        sourceSHA256Hex: String, durationSeconds: Double, sampleRate: Double
    ) {
        self.videoId = videoId
        self.vocalsURL = vocalsURL
        self.instrumentalURL = instrumentalURL
        self.modelID = modelID
        self.sourceSHA256Hex = sourceSHA256Hex
        self.durationSeconds = durationSeconds
        self.sampleRate = sampleRate
    }
}

public enum SingError: Error, Equatable, Sendable {
    case unsupportedPlatform
    case noLocalFile
    case undecodableFile(String)
    case modelNotReady
    case modelNotConfigured(String)
    case hashMismatch(file: String)
    case downloadFailed(String)
    case unexpectedModelOutput(String)
    case staleStems
    case cancelled

    public var localizedDescription: String {
        switch self {
        case .unsupportedPlatform:
            return "Vocal separation isn't available on this device."
        case .noLocalFile:
            return "Download this song first — Sing separates downloaded songs only."
        case .undecodableFile(let detail):
            return "This file couldn't be decoded for separation. \(detail)"
        case .modelNotReady:
            return "No vocal-separation model is downloaded yet."
        case .modelNotConfigured(let detail):
            return "The separation model isn't set up yet. \(detail)"
        case .hashMismatch(let file):
            return "The downloaded model file \(file) failed its integrity check and was discarded."
        case .downloadFailed(let detail):
            return "The model download failed. \(detail)"
        case .unexpectedModelOutput(let detail):
            return "The separation model returned an unexpected result. \(detail)"
        case .staleStems:
            return "The saved stems don't match this file anymore — separate it again."
        case .cancelled:
            return "Separation was cancelled."
        }
    }
}
