import Foundation

public enum SingModelCatalog {

    public static let all: [SingModelDescriptor] = [scnet, uvrmdxVocFT, umxhq]

    public static func descriptor(for id: SingModelID) -> SingModelDescriptor {
        all.first { $0.id == id } ?? uvrmdxVocFT
    }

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

    public static let attributionText = """
        OpenTune Sing separates vocals on-device.
        SCNet by Tong et al. (MIT) — pretrained weights redistributed under MIT with the author's written confirmation. UVR MDX-Net Voc FT — MIT, with credit to Ultimate Vocal Remover and its developers. Open-Unmix UMX-HQ — MIT.
        """
}
