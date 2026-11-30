import Foundation

// MARK: - OpenTune Sing: shared types

/**
 * OpenTune Sing separates a downloaded song into a vocals stem and an
 * instrumental stem, entirely on-device, so the listener can lower (or
 * remove) the vocals while the song plays.
 *
 * Architecture, by design (see `~/workspace/opentune-ui/research-R1-sing-models.md`):
 * chunked OFFLINE processing plus cached stems — never real-time. Sing only
 * works where the app can read decoded local PCM (a downloaded song or a
 * local import). A stream-only song is ineligible, visibly, with a reason;
 * it is never silently degraded. Stems are written once per recording and
 * reused until the source file or the model changes.
 *
 * Nothing here is a mock: without a Core ML model on the device the engine
 * reports `.modelNotReady` / `.unsupportedPlatform` and does no separation.
 * Demucs is deliberately absent — its pretrained weights are research-only,
 * not MIT, and must not be shipped (R1 §1).
 */

// MARK: Models

/** The vocal-separation models Sing can use, in fallback order. */
public enum SingModelID: String, Codable, Sendable, CaseIterable {
    /// SCNet (standard), 10.1M params. MIT weights, confirmed in writing by
    /// the author (starrytong/SCNet#35, 2026-07-17). Vocals SDR 9.88 dB.
    case scnet
    /// UVR MDX-Net Voc FT, ready Core ML `.mlpackage`. MIT + credit.
    case uvrmdxVocFT = "uvr-mdx-voc-ft"
    /// Open-Unmix UMX-HQ vocals-only. MIT weights (Zenodo 3370489).
    case umxhq

    /** The order Sing tries models in when the preferred one is unavailable. */
    public static let fallbackOrder: [SingModelID] = [.scnet, .uvrmdxVocFT, .umxhq]
}

/** What a model file is (a single file, or one file of a `.mlpackage`). */
public struct SingModelDownloadFile: Codable, Sendable, Hashable {
    /** Path inside the model's folder, e.g. `scnet.mlpackage/Data/com.apple.CoreML/weights/weight.bin`. */
    public var relativePath: String
    public var url: URL
    /** Exact byte count when the source publishes one; nil means "unknown until downloaded". */
    public var expectedSizeBytes: Int64?
    /** SHA-256 hex of the file's contents, when one is published. A model
     whose files have no recorded hash is never downloaded — see
     `SingModelDescriptor.downloadable`. */
    public var sha256Hex: String?
    /**
     * True for small package-metadata files (a `.mlpackage` Manifest.json)
     * whose hash is not published anywhere: they are verified by exact size
     * plus the package loading, never by hash. Weight and model files must
     * never use this.
     */
    public var verifyBySizeOnly: Bool

    public init(relativePath: String, url: URL, expectedSizeBytes: Int64? = nil, sha256Hex: String? = nil, verifyBySizeOnly: Bool = false) {
        self.relativePath = relativePath
        self.url = url
        self.expectedSizeBytes = expectedSizeBytes
        self.sha256Hex = sha256Hex
        self.verifyBySizeOnly = verifyBySizeOnly
    }
}

/** How a model produces its stems. */
public enum SingModelOutputKind: String, Codable, Sendable {
    /// One prediction returns every stem (SCNet: vocals, drums, bass, other).
    /// Vocals are one stem; instrumental is the sum of the rest.
    case allStems
    /// One prediction returns the vocals stem only; instrumental is the
    /// mix minus vocals (UVR MDX-Net Voc FT).
    case vocalsOnly
}

/**
 * Everything Sing knows about one model: where its artifact comes from,
 * how to verify it, and the DSP contract the engine must honour.
 * The catalog is data, not code — `SingModelCatalog` holds the list, and
 * `tools/sing/models.json` is the same list in JSON for the conversion
 * script and for auditing.
 */
public struct SingModelDescriptor: Codable, Sendable, Hashable {
    public var id: SingModelID
    public var displayName: String
    public var shortDescription: String
    /** SPDX-style licence of the weights, e.g. "MIT". */
    public var license: String
    /** The attribution string the app must show for this model. */
    public var attribution: String
    /** Source page for the weights (model card / repo). */
    public var sourceURL: URL
    /** Files that make up the Core ML artifact. Empty while the artifact
     does not exist yet (SCNet before conversion). */
    public var files: [SingModelDownloadFile]
    /** Total download size in bytes, when every file publishes one. */
    public var totalDownloadSizeBytes: Int64? {
        let sizes = files.compactMap(\.expectedSizeBytes)
        guard sizes.count == files.count, !files.isEmpty else { return nil }
        return sizes.reduce(0, +)
    }
    /** True only when the artifact exists AND every file is verifiable:
     weight/model files by SHA-256, small package-metadata files by exact
     size plus the package loading. The manager refuses to download
     anything else — a model without a recorded hash cannot be trusted. */
    public var downloadable: Bool {
        !files.isEmpty && files.allSatisfy { $0.sha256Hex != nil || ($0.verifyBySizeOnly && $0.expectedSizeBytes != nil) }
    }

    // MARK: DSP contract (from R1 §1; the engine asserts these at runtime)

    /** Sample rate the model was trained at. Sources are resampled to this. */
    public var sampleRate: Double
    /** Samples per processing segment (SCNet: 485,100 = 11 s @ 44.1 kHz). */
    public var segmentSamples: Int
    /** STFT frames per segment — the model's fixed input width (SCNet: 476, UVR: 256). */
    public var framesPerSegment: Int
    public var fftSize: Int
    public var hopSize: Int
    public var outputKind: SingModelOutputKind
    /** Index of the vocals stem in an `allStems` output (SCNet: 0). */
    public var vocalsStemIndex: Int
    /**
     * Name of the model's output feature, when known. Nil until the
     * conversion (SCNet) records it — the engine prefers this hint, then
     * falls back to the model's single multi-array output, and throws
     * `.unexpectedModelOutput` rather than guessing.
     */
    public var outputFeatureName: String?
    /** Same, for the input feature. */
    public var inputFeatureName: String?
    /**
     * The ONNX checkpoint the Core ML artifact is converted from, when the
     * model has no ready Core ML artifact (SCNet). This is provenance for
     * the conversion script (`tools/sing/`), not something the app
     * downloads — the app only ever downloads Core ML artifacts.
     */
    public var onnxSource: SingModelDownloadFile?
    /** Where the SCNet conversion stands, while `files` is empty. */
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

// MARK: Separation state

/** Why Sing can or cannot separate a song. Source eligibility only — model readiness is `SingSeparationState`. */
public enum SingEligibility: Equatable, Sendable {
    /// A local decodable file exists for this song.
    case eligible
    /// No song is playing.
    case noSong
    /// The song is stream-only. The message says what would make it eligible.
    case streamOnly
    /// The song has a local file, but it could not be read (deleted, corrupt).
    case localFileUnavailable
}

/** Where one song is in the Sing lifecycle. */
public enum SingSeparationState: Equatable, Sendable {
    /// No stems exist for this song yet.
    case notSeparated
    /// Separation is running; `progress` is 0...1.
    case separating(progress: Double)
    /// Stems are on disk and validated for this song.
    case ready
    /// Separation failed, or no model is available. The error is real and shown to the user.
    case failed(SingError)
}

/** A separated song: the two stem files plus their provenance. */
public struct SingSeparatedStems: Sendable {
    public var videoId: String
    public var vocalsURL: URL
    public var instrumentalURL: URL
    public var modelID: SingModelID
    /** SHA-256 of the source file the stems were separated from. */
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

// MARK: Errors

/** Every Sing failure, with a message the UI can show verbatim. */
public enum SingError: Error, Equatable, Sendable {
    /// No Core ML / AVFoundation on this platform (Linux build, or below the floor).
    case unsupportedPlatform
    /// The song has no local file to separate.
    case noLocalFile
    /// The local file could not be decoded (corrupt, or an unsupported codec).
    case undecodableFile(String)
    /// No model is downloaded, and none could be selected.
    case modelNotReady
    /// The model exists but its descriptor is incomplete (e.g. SCNet before
    /// the conversion records the output feature name).
    case modelNotConfigured(String)
    /// A model file failed its SHA-256 check after downloading.
    case hashMismatch(file: String)
    /// The download itself failed (network, HTTP status, cancelled).
    case downloadFailed(String)
    /// The model ran but its output did not match the contract in the catalog
    /// (wrong shape, wrong feature). This is a Mac-gate diagnostic, not a
    /// user error — the shape is in the message.
    case unexpectedModelOutput(String)
    /// The cached stems do not match the current source file.
    case staleStems
    /// Separation was cancelled by the user.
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
