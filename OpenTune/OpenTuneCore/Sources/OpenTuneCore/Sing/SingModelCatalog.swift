import Foundation

/**
 * The Sing model catalog: every vocal-separation model Sing can use, with
 * the download URLs, sizes, and SHA-256 hashes the manager verifies
 * against. This is the in-code form of `tools/sing/models.json` — the two
 * must agree; the conversion script re-generates the JSON from this list's
 * values, and the Mac gate re-checks them.
 *
 * Every URL and hash below was verified 2026-11-30 against the Hugging
 * Face API, except the SCNet ONNX hash, which is the hash published on the
 * model card and cited in R1 §1 — the manager verifies it on first
 * download, so a wrong value fails loudly with `.hashMismatch` instead of
 * silently shipping a bad file. Nothing here is a placeholder.
 *
 * What is NOT downloadable yet, and why:
 * - SCNet's Core ML artifact does not exist yet — it is produced by
 *   `tools/sing/convert-scnet-to-coreml.py` on a Mac and then hosted (a
 *   GitHub release in this repo). Until `files` is filled in and the
 *   output feature name recorded, SCNet reports "conversion pending" and
 *   the manager will not download it. The ONNX provenance is recorded so
 *   the conversion is reproducible.
 * - UMX-HQ's `vocals.onnx` has no published SHA-256, and its Core ML
 *   input contract is unverified — the manager refuses to download a model
 *   without a recorded hash, and the engine has no UMX adapter in v1.
 *   It stays listed so the fallback order is visible, not so it can run.
 */
public enum SingModelCatalog {

    /** All models, in the order Sing prefers them. */
    public static let all: [SingModelDescriptor] = [scnet, uvrmdxVocFT, umxhq]

    public static func descriptor(for id: SingModelID) -> SingModelDescriptor {
        all.first { $0.id == id } ?? uvrmdxVocFT
    }

    // MARK: SCNet (primary — conversion pending)

    public static let scnet = SingModelDescriptor(
        id: .scnet,
        displayName: "SCNet",
        shortDescription: "Best quality per megabyte. Vocals SDR 9.88 dB on MUSDB18.",
        license: "MIT",
        attribution: "SCNet by Tong et al. (ICASSP 2024) — starrytong/SCNet, MIT. Pretrained weights redistributed under MIT with the author's written confirmation (issue #35).",
        sourceURL: URL(string: "https://huggingface.co/audiojs/scnet")!,
        files: [],
        sampleRate: 44_100,
        segmentSamples: 485_100,
        framesPerSegment: 476,
        fftSize: 4096,
        hopSize: 1024,
        outputKind: .allStems,
        vocalsStemIndex: 0,
        outputFeatureName: nil,
        onnxSource: SingModelDownloadFile(
            relativePath: "scnet.int8.onnx",
            url: URL(string: "https://huggingface.co/audiojs/scnet/resolve/main/scnet.int8.onnx")!,
            expectedSizeBytes: 12_900_277,
            sha256Hex: "98228931494151762a1c4ab1ec7899a894b1f81fd4a509921a9d2f9bacc50845"
        ),
        conversionStatus: "Core ML artifact not built yet — run tools/sing/convert-scnet-to-coreml.py on a Mac, host the .mlpackage, then record its files and SHA-256 here and in tools/sing/models.json."
    )

    // MARK: UVR MDX-Net Voc FT (fallback 1 — downloadable now)

    /**
     * Ready `.mlpackage`, fp16, mlprogram. Files verified against the
     * Hugging Face API 2026-11-30: the two LFS `oid`s below ARE the
     * SHA-256 of the file contents (verified via the repo tree API), and
     * the sizes are the LFS sizes. `Manifest.json` is a 617-byte plain
     * git file, verified by size and by the package loading.
     */
    public static let uvrmdxVocFT: SingModelDescriptor = {
        let base = "https://huggingface.co/gyoom/UVR-MDX-CoreML/resolve/main/UVR-MDX-NET-Voc_FT.mlpackage"
        return SingModelDescriptor(
            id: .uvrmdxVocFT,
            displayName: "UVR MDX-Net (Voc FT)",
            shortDescription: "Ready Core ML model. Vocals quality unverified on MUSDB — measure before relying on it.",
            license: "MIT + credit",
            attribution: "UVR MDX-Net Voc FT, from Ultimate Vocal Remover — MIT, with credit to UVR and its developers.",
            sourceURL: URL(string: "https://huggingface.co/gyoom/UVR-MDX-CoreML")!,
            files: [
                SingModelDownloadFile(
                    relativePath: "UVR-MDX-NET-Voc_FT.mlpackage/Data/com.apple.CoreML/model.mlmodel",
                    url: URL(string: "\(base)/Data/com.apple.CoreML/model.mlmodel")!,
                    expectedSizeBytes: 115_669,
                    sha256Hex: "bdd6a5c0b2d3d9eae431f82a58e194c43f08cc3f9da664fdb4daa9d7c4b9bc43"
                ),
                SingModelDownloadFile(
                    relativePath: "UVR-MDX-NET-Voc_FT.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
                    url: URL(string: "\(base)/Data/com.apple.CoreML/weights/weight.bin")!,
                    expectedSizeBytes: 33_377_792,
                    sha256Hex: "ee8aeba2251618d8248bfc3bbad49bb5d3b3ee0b6caa47182e08f2e5e3131c22"
                ),
                SingModelDownloadFile(
                    relativePath: "UVR-MDX-NET-Voc_FT.mlpackage/Manifest.json",
                    url: URL(string: "\(base)/Manifest.json")!,
                    expectedSizeBytes: 617,
                    sha256Hex: nil,
                    verifyBySizeOnly: true
                ),
            ],
            sampleRate: 44_100,
            segmentSamples: 262_144,
            framesPerSegment: 256,
            fftSize: 6144,
            hopSize: 1024,
            outputKind: .vocalsOnly,
            vocalsStemIndex: 0,
            outputFeatureName: nil
        )
    }()

    // MARK: Open-Unmix UMX-HQ (fallback 2 — not validated)

    /**
     * Vocals-only, fp16 17.8 MB, MIT weights (Zenodo 3370489). Weakest
     * quality (vocals SDR 6.75 dB), fastest inference. NOT downloadable:
     * the `vocals.onnx` in `edgetools/umx-hq` has no published SHA-256,
     * and the Core ML input contract is unverified. Do not fill in a hash
     * from anywhere but a verified download — the manager refuses to
     * download a model without one. UMX-L weights are CC BY-NC-SA 4.0
     * and must never be substituted here; this entry is UMX-HQ only.
     */
    public static let umxhq = SingModelDescriptor(
        id: .umxhq,
        displayName: "Open-Unmix UMX-HQ",
        shortDescription: "Simplest and fastest, weakest quality. Not yet validated for download.",
        license: "MIT",
        attribution: "Open-Unmix UMX-HQ — MIT (Zenodo 3370489).",
        sourceURL: URL(string: "https://huggingface.co/edgetools/umx-hq")!,
        files: [],
        sampleRate: 44_100,
        segmentSamples: 262_144,
        framesPerSegment: 256,
        fftSize: 4096,
        hopSize: 1024,
        outputKind: .vocalsOnly,
        vocalsStemIndex: 0,
        outputFeatureName: nil,
        onnxSource: SingModelDownloadFile(
            relativePath: "vocals.onnx",
            url: URL(string: "https://huggingface.co/edgetools/umx-hq/resolve/main/vocals.onnx")!,
            expectedSizeBytes: nil,
            sha256Hex: nil
        ),
        conversionStatus: "No published SHA-256 for vocals.onnx and no verified Core ML input contract — do not download until both are recorded."
    )

    // MARK: Attribution

    /**
     * The credit string the app must show for Sing's models. The Settings
     * slice owns the Settings/About file — this string lives here so there
     * is one source of truth, and the slice should render it verbatim in
     * Settings › About › Acknowledgements (or the Sing screen, whichever
     * lands first).
     */
    public static let attributionText = """
        OpenTune Sing separates vocals on-device.
        SCNet by Tong et al. (MIT) — pretrained weights redistributed under MIT with the author's written confirmation. UVR MDX-Net Voc FT — MIT, with credit to Ultimate Vocal Remover and its developers. Open-Unmix UMX-HQ — MIT.
        """
}
