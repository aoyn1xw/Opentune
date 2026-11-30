#!/usr/bin/env python3
"""
Convert the SCNet ONNX checkpoint into a Core ML .mlpackage for OpenTune Sing.

MAC ONLY — do not run this on Linux or in CI without macOS. coremltools'
model conversion (and the parity check, which runs the converted model)
requires macOS. Nothing in this script runs on the Linux VM that hosts
this repo; that is expected, and the script says so instead of failing
obscurely.

What it does:
  1. Downloads scnet.int8.onnx from Hugging Face and verifies its SHA-256
     against tools/sing/models.json (a mismatch aborts — never convert an
     unverified checkpoint).
  2. Inspects the ONNX graph with onnxruntime and prints the input/output
     names, shapes, and dtypes. SCNet's contract (R1 §1) is one input
     [1, 4, 2049, 476] (L/R real+imag) and four stems out; the script
     trusts the graph, not the doc — if the shapes differ, it prints them
     and aborts rather than guessing.
  3. Converts ONNX -> torch (onnx2torch) -> torch.jit.trace -> coremltools
     mlprogram. The built-in coremltools ONNX converter only supports
     opset <= 10 and is no longer developed; SCNet is opset 17, so the
     onnx2torch route is the recommended first attempt (R1 §1).
  4. Runs a parity check: the same golden inputs through ONNX Runtime and
     through the converted Core ML model, reporting max abs error and
     relative error. The numbers are printed and the script fails if they
     exceed the thresholds — a conversion that "succeeds" but changes the
     model's maths is not a conversion.
  5. Writes the .mlpackage plus a manifest entry (file list, sizes,
     SHA-256, input/output feature names and shapes) to paste into
     SingModelCatalog.swift and tools/sing/models.json, and prints the
     upload step (GitHub release) that makes the artifact downloadable.

Requirements (Mac, Python 3.10+):
    pip install torch onnx2torch coremltools onnxruntime numpy

Usage:
    python3 convert-scnet-to-coreml.py [--output DIR] [--skip-parity]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import sys
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
MODELS_JSON = HERE / "models.json"

# Parity thresholds. int8 weights + fp32 compute drift a little; anything
# above these means the conversion changed the model's maths.
MAX_ABS_ERROR = 0.05
MAX_REL_ERROR = 0.05


def fail(message: str) -> "SystemExit":
    print(f"ERROR: {message}", file=sys.stderr)
    return SystemExit(1)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def download(url: str, dest: Path, expected_sha256: str, expected_size: int | None) -> None:
    print(f"Downloading {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "OpenTune-Sing-Converter/1.0"})
    with urllib.request.urlopen(req) as response, dest.open("wb") as out:
        while chunk := response.read(1024 * 1024):
            out.write(chunk)
    size = dest.stat().st_size
    if expected_size is not None and size != expected_size:
        dest.unlink(missing_ok=True)
        raise SystemExit(f"Size mismatch for {dest.name}: got {size}, expected {expected_size}")
    actual = sha256_file(dest)
    if actual.lower() != expected_sha256.lower():
        dest.unlink(missing_ok=True)
        raise SystemExit(
            f"SHA-256 mismatch for {dest.name}:\n  got      {actual}\n  expected {expected_sha256}\n"
            "The checkpoint was deleted, not converted."
        )
    print(f"Verified {dest.name}: {size} bytes, sha256 {actual}")


def load_manifest() -> dict:
    with MODELS_JSON.open() as f:
        return json.load(f)


def inspect_onnx(onnx_path: Path) -> tuple[dict, dict]:
    import onnxruntime as ort

    session = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    inputs = {i.name: (i.shape, i.type) for i in session.get_inputs()}
    outputs = {o.name: (o.shape, o.type) for o in session.get_outputs()}
    print("ONNX inputs:")
    for name, (shape, dtype) in inputs.items():
        print(f"  {name}: shape={shape} dtype={dtype}")
    print("ONNX outputs:")
    for name, (shape, dtype) in outputs.items():
        print(f"  {name}: shape={shape} dtype={dtype}")
    return inputs, outputs


def convert(onnx_path: Path, output_dir: Path) -> Path:
    import numpy as np
    import onnx2torch
    import torch

    print("Converting ONNX -> torch (onnx2torch) ...")
    try:
        torch_model = onnx2torch.convert(str(onnx_path))
    except Exception as exc:  # noqa: BLE001 - the diagnostic matters more than the type
        raise SystemExit(
            "onnx2torch failed to convert the SCNet graph. This is the known "
            f"conversion risk (R1 §1: LSTM / GroupNorm / band-split ops): {exc}\n"
            "Sing still ships: UVR MDX-Net Voc FT is the working fallback. "
            "Record the failing op here and try the coremltools built-in ONNX "
            "converter as a second attempt (opset <= 10 only — likely to fail "
            "on this opset-17 graph)."
        ) from exc
    torch_model.eval()

    import onnxruntime as ort

    session = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    input_meta = session.get_inputs()[0]
    shape = [int(d) if isinstance(d, int) else 1 for d in input_meta.shape]
    print(f"Tracing with dummy input shape {shape} ...")
    dummy = torch.randn(*shape)
    with torch.no_grad():
        try:
            traced = torch.jit.trace(torch_model, dummy)
        except Exception as exc:  # noqa: BLE001
            raise SystemExit(f"torch.jit.trace failed: {exc}") from exc

    print("Converting traced model -> Core ML mlprogram ...")
    import coremltools as ct

    # The traced graph's input name comes from the graph itself, not the doc.
    graph_inputs = [n.debugName() for n in traced.graph.inputs()]
    input_name = graph_inputs[0] if graph_inputs else "input"
    print(f"Traced input name: {input_name}")
    try:
        mlmodel = ct.convert(
            traced,
            inputs=[ct.TensorType(name=input_name, shape=shape)],
            convert_to="mlprogram",
            compute_units=ct.ComputeUnit.CPU_AND_GPU,
            # LSTM is not stable on the Neural Engine (R1 §1); CPU+GPU is
            # the safe default. The engine uses the same setting at load.
            minimum_deployment_target=ct.target.iOS17,
        )
    except Exception as exc:  # noqa: BLE001
        raise SystemExit(f"coremltools conversion failed: {exc}") from exc

    package_path = output_dir / "scnet.mlpackage"
    mlmodel.save(str(package_path))
    print(f"Wrote {package_path}")
    return package_path


def parity_check(onnx_path: Path, package_path: Path) -> None:
    import numpy as np
    import onnxruntime as ort

    print("Parity check: ONNX Runtime vs converted Core ML, same golden inputs ...")
    session = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    input_meta = session.get_inputs()[0]
    shape = [int(d) if isinstance(d, int) else 1 for d in input_meta.shape]

    import coremltools as ct

    mlmodel = ct.models.MLModel(str(package_path))
    coreml_input = mlmodel.get_spec().description.input[0].name

    rng = np.random.default_rng(20261130)
    worst_abs = 0.0
    worst_rel = 0.0
    for trial, golden in enumerate(
        [
            rng.standard_normal(shape, dtype=np.float32) * 0.1,
            np.sin(np.linspace(0, 200, num=int(np.prod(shape)), dtype=np.float32)).reshape(shape) * 0.5,
        ]
    ):
        expected = session.run(None, {input_meta.name: golden})[0]
        got = mlmodel.predict({coreml_input: golden})
        # The Core ML output is a dict of feature name -> array.
        got_array = next(iter(got.values()))
        got_array = np.asarray(got_array, dtype=np.float32)
        expected = np.asarray(expected, dtype=np.float32)
        if got_array.shape != expected.shape:
            raise SystemExit(
                f"Parity trial {trial}: shape mismatch — ONNX {expected.shape} vs Core ML {got_array.shape}. "
                "Record the Core ML output shape in the manifest; the engine must be taught it."
            )
        abs_err = float(np.max(np.abs(got_array - expected)))
        denom = float(np.max(np.abs(expected))) or 1.0
        rel_err = abs_err / denom
        print(f"  trial {trial}: max abs error {abs_err:.6f}, relative {rel_err:.6f}")
        worst_abs = max(worst_abs, abs_err)
        worst_rel = max(worst_rel, rel_err)
    print(f"Parity: worst max abs error {worst_abs:.6f} (limit {MAX_ABS_ERROR}), worst relative {worst_rel:.6f} (limit {MAX_REL_ERROR})")
    if worst_abs > MAX_ABS_ERROR or worst_rel > MAX_REL_ERROR:
        raise SystemExit("Parity check FAILED — the conversion changed the model's maths. Do not ship this artifact.")
    print("Parity check PASSED.")


def manifest_entry(package_path: Path) -> dict:
    import coremltools as ct

    files = []
    for path in sorted(package_path.rglob("*")):
        if not path.is_file():
            continue
        rel = str(path.relative_to(package_path.parent))
        files.append(
            {
                "relativePath": rel,
                "sizeBytes": path.stat().st_size,
                "sha256": sha256_file(path),
            }
        )
    spec = ct.models.MLModel(str(package_path)).get_spec()
    return {
        "packageName": package_path.name,
        "files": files,
        "inputFeatures": [i.name for i in spec.description.input],
        "outputFeatures": [o.name for o in spec.description.output],
    }


def main() -> int:
    if platform.system() != "Darwin":
        print(
            "This conversion runs on macOS only (coremltools model conversion "
            "and the Core ML parity check need a Mac). You are on "
            f"{platform.system()} — run it on Dylan's Mac instead. Nothing was downloaded.",
            file=sys.stderr,
        )
        return 1

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=HERE / "output", help="Directory for the .mlpackage")
    parser.add_argument("--skip-parity", action="store_true", help="Skip the ONNX-vs-Core ML parity check (not recommended)")
    parser.add_argument("--keep-onnx", action="store_true", help="Keep the downloaded ONNX file after conversion")
    args = parser.parse_args()

    manifest = load_manifest()
    scnet = next(m for m in manifest["models"] if m["id"] == "scnet")
    onnx_source = scnet["onnxSource"]
    onnx_path = HERE / "output" / "scnet.int8.onnx"
    args.output.mkdir(parents=True, exist_ok=True)
    onnx_path.parent.mkdir(parents=True, exist_ok=True)

    if not onnx_path.exists():
        download(onnx_source["url"], onnx_path, onnx_source["sha256"], onnx_source.get("sizeBytes"))
    else:
        actual = sha256_file(onnx_path)
        if actual.lower() != onnx_source["sha256"].lower():
            return fail(f"Existing {onnx_path} has the wrong SHA-256 ({actual}); delete it and re-run.")
        print(f"Using existing verified {onnx_path}")

    inputs, outputs = inspect_onnx(onnx_path)
    # The contract, from R1 §1. The script aborts if the graph disagrees.
    if len(inputs) != 1 or len(outputs) < 1:
        return fail(f"Unexpected graph: {len(inputs)} inputs, {len(outputs)} outputs — expected 1 input and >= 1 output.")
    input_shape = list(inputs.values())[0][0]
    if len(input_shape) != 4 or input_shape[1] != 4:
        return fail(f"Unexpected input shape {input_shape} — expected [1, 4, bins, frames].")

    package_path = convert(onnx_path, args.output)
    if not args.skip_parity:
        parity_check(onnx_path, package_path)
    else:
        print("WARNING: parity check skipped — do not ship an unchecked artifact.")

    entry = manifest_entry(package_path)
    print("\nManifest entry — paste into SingModelCatalog.swift (scnet.files) and tools/sing/models.json:")
    print(json.dumps(entry, indent=2))
    print(
        "\nNext step: upload the .mlpackage to a GitHub release in "
        "dylans2010/Opentune (e.g. https://github.com/dylans2010/Opentune/"
        "releases/download/sing-models-1/scnet.mlpackage) and put the "
        "release URLs in the manifest. The app downloads from those URLs "
        "and verifies every file's SHA-256 before keeping it."
    )
    if not args.keep_onnx:
        onnx_path.unlink(missing_ok=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
