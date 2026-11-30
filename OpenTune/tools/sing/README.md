# OpenTune Sing — model tooling

This folder is the Mac-side half of Sing. It does **not** run on the Linux
VM that hosts this repo, and nothing here is part of the app bundle.

## What Sing is

Sing separates a downloaded song into a vocals stem and an instrumental
stem, entirely on-device, so the listener can lower (or remove) the vocals
while the song plays. Architecture: chunked **offline** processing plus
cached stems — never real-time. Sing only works where the app can read
decoded local PCM (a downloaded song or a local import). Stream-only songs
are ineligible, visibly, with a reason.

## Models

| Model | Size | Vocals SDR | Licence | Status |
|---|---|---|---|---|
| SCNet (standard) | 12.9 MB int8 ONNX / ~23 MB fp16 | 9.88 dB | **MIT, confirmed in writing by the author** (starrytong/SCNet#35, 2026-07-17) | **Conversion pending** — no Core ML artifact yet |
| UVR MDX-Net Voc FT | ~32 MB `.mlpackage` | unverified | MIT + credit | **Downloadable now** — ready artifact, verified hashes |
| Open-Unmix UMX-HQ vocals | 17.8 MB fp16 | 6.75 dB | MIT (Zenodo 3370489) | Not validated — no published SHA-256, no verified Core ML contract |

Fallback order is SCNet → UVR → UMX-HQ. **Demucs is never used**: its
pretrained weights are research-only, not MIT, and must not be shipped
(see R1 §1). UMX-L weights are CC BY-NC-SA 4.0 and must never be
substituted for UMX-HQ.

Full research: `~/workspace/opentune-ui/research-R1-sing-models.md`.

## Files

- `models.json` — the machine-readable manifest. Mirrors
  `SingModelCatalog.swift`; the two must agree. A model is downloadable
  only when every file carries a SHA-256 (small `.mlpackage`
  `Manifest.json` files excepted — verified by exact size plus the
  package loading). The app never downloads a model without a recorded
  hash.
- `convert-scnet-to-coreml.py` — converts the SCNet ONNX checkpoint into
  a Core ML `.mlpackage` and checks it against ONNX Runtime.

## Converting SCNet (Mac only)

```sh
cd OpenTune/tools/sing
pip install torch onnx2torch coremltools onnxruntime numpy
python3 convert-scnet-to-coreml.py
```

The script:

1. Downloads `scnet.int8.onnx` and verifies its SHA-256 against
   `models.json` (a mismatch aborts — never convert an unverified
   checkpoint).
2. Inspects the ONNX graph and aborts if the input/output shapes differ
   from the contract (`[1, 4, 2049, 476]` in, four stems out).
3. Converts ONNX → torch (`onnx2torch`) → `torch.jit.trace` → coremltools
   `mlprogram` (CPU+GPU; LSTM is not stable on the Neural Engine).
4. Runs a parity check: the same golden inputs through ONNX Runtime and
   the converted model. It fails if the max abs error exceeds 0.05 or the
   relative error exceeds 0.05 — a conversion that changes the model's
   maths is not a conversion.
5. Prints the manifest entry (files, sizes, SHA-256, feature names) to
   paste into `SingModelCatalog.swift` and `models.json`.

If `onnx2torch` fails on the graph (the known risk: LSTM / GroupNorm /
band-split ops), Sing still ships — UVR is the working fallback. Record
the failing op in the script output and try the coremltools built-in ONNX
converter as a second attempt (opset ≤ 10 only — likely to fail on this
opset-17 graph).

## Hosting the converted model

The app downloads Core ML artifacts; it never runs ONNX. After the
conversion succeeds:

1. Upload `output/scnet.mlpackage` to a GitHub release in
   `dylans2010/Opentune` (e.g.
   `https://github.com/dylans2010/Opentune/releases/download/sing-models-1/scnet.mlpackage`).
   A `.mlpackage` is a directory — zip it for the release and record the
   zip's contents, or host the files individually under stable URLs.
2. Put the release URLs, sizes, and SHA-256 hashes into `models.json`
   and `SingModelCatalog.swift` (the script prints the entry).
3. Fill in `inputFeatureName` / `outputFeatureName` from the script's
   output — the engine prefers those names and falls back to the model's
   single multi-array input/output.

## Mac gate (Dylan)

Before Sing is called done on a device:

- [ ] Run the conversion; record the parity numbers.
- [ ] Download UVR in the app; separate a downloaded song; listen to
      both stems (vocals-only and instrumental-only) for artefacts at
      segment boundaries.
- [ ] Measure on-device: separation time per minute of audio (RTF),
      peak RAM, and thermal behaviour on iPhone 15 Pro and one A16
      device; decide fp16 vs int8 for SCNet.
- [ ] Measure UVR's vocals SDR on MUSDB18-HQ excerpts (R1 claims none).
- [ ] Confirm the vocal-level slider mixes live with no gap at track
      boundaries, and that gapless advance falls back cleanly while
      stems are active (v1 refuses gapless + stems by design).
- [ ] `cd OpenTune/OpenTuneCore && swift test` — SingTests included.
