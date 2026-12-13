"""Phase 0 of the Android study: compile and profile the app's three default models on Qualcomm AI Hub
(real Snapdragon phones in Qualcomm's cloud), per model and chip: milliseconds, peak memory, and on which unit
(NPU / GPU / CPU) every layer ran.

Needs an AI Hub API token, configured once by the owner (never put it in this repository):
    .venv-android/bin/qai-hub configure --api_token <token>       # writes ~/.qai_hub/client.ini

Inputs are the files scripts/android/convert_models.py writes to android/models/:
    tracknet.onnx, yolox.onnx, rtmpose_b1.onnx, rtmpose_b4.onnx      (fp32 ONNX, what AI Hub compiles)
    <model>_fp32.tflite, <model>_fp16.tflite                         (litert-torch's own conversions)

Variants per model and chip:
    qnn_float     ONNX -> QNN context binary, float (runs fp16 on the Hexagon NPU)
    tflite_float  ONNX -> TFLite by AI Hub, float (QNN / GPU delegate)
    litert_fp16   our litert-torch fp16 .tflite, profiled as is (TFLite runtime, AI Hub picks the delegate)
    qnn_w8a16     ONNX -> AI Hub quantize job (int8 weights, int16 activations, calibrated on real frames) -> QNN
    tflite_w8a16  the same quantized model -> TFLite

usage:
    .venv-android/bin/python scripts/android/aihub_profile.py --list-devices
    .venv-android/bin/python scripts/android/aihub_profile.py --video ~/codebase/ba-app-test/clip.mov
        [--models tracknet yolox rtmpose_b1 rtmpose_b4] [--chips 8eg5 8e 8g3 7g4] [--variants ...] [--dry-run]
Writes android/aihub_results.json and prints a table (also android/aihub_results.md).
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import time
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parent))
MODELS_DIR = ROOT / "android/models"

# chip key -> label, chipset attribute pattern (AI Hub writes e.g. "chipset:qualcomm-snapdragon-8gen3")
CHIPS = {
    "8eg5": ("Snapdragon 8 Elite Gen 5", r"snapdragon-8-?elite-?gen-?5"),
    "8e": ("Snapdragon 8 Elite", r"snapdragon-8-?elite$"),
    "8g3": ("Snapdragon 8 Gen 3", r"snapdragon-8-?gen-?3$"),
    "7g4": ("Snapdragon 7 Gen 4", r"snapdragon-7-?gen-?4$"),
}
INPUTS = {  # name, shape, of the ONNX the app's models come from
    "tracknet": ("input", (2, 27, 288, 512)),
    "yolox": ("input", (1, 3, 640, 640)),
    "rtmpose_b1": ("input", (1, 3, 256, 192)),
    "rtmpose_b4": ("input", (4, 3, 256, 192)),
}
VARIANTS = ["qnn_float", "tflite_float", "litert_fp16", "qnn_w8a16", "tflite_w8a16"]


def resolve_devices(hub, keys: list[str]) -> dict:
    devices = hub.get_devices()
    out = {}
    for k in keys:
        label, pat = CHIPS[k]
        hits = []
        for d in devices:
            chip = next((a.split(":", 1)[1] for a in d.attributes if a.startswith("chipset:")), "")
            if re.search(pat, chip.replace("_", "-")) and d.os and "android" in " ".join(d.attributes).lower():
                hits.append(d)
        if not hits:
            print(f"!! no AI Hub device for {label} ({pat}); see --list-devices")
            continue
        # prefer a phone (not a QRD reference board, not an automotive/IoT SKU) when there are several
        hits.sort(key=lambda d: ("qrd" in d.name.lower(), "proxy" in d.name.lower(), d.name))
        out[k] = hits[0]
        print(f"{label}: {hits[0].name} ({hits[0].os})")
    return out


def calibration(video: Path, name: str, n: int = 24) -> dict:
    """Real preprocessed inputs for the quantize job (as convert_models.py builds them)."""
    import convert_models as cm
    inp, shape = INPUTS[name]
    if name == "tracknet":
        net = cm.tracknet_module()
        xs = [cm.tracknet_inputs(video, net) for _ in range(1)]
        xs = [np.ascontiguousarray(x) for x in xs]
    elif name == "yolox":
        frames = cm.read_frames(video, 0, n, 50)
        xs = [np.ascontiguousarray(cm.letterbox(f).transpose(2, 0, 1)[None].astype(np.float32)) for f in frames]
    else:
        # person crops from the fp32 TFLite detector
        frames = cm.read_frames(video, 0, n, 50)
        det = MODELS_DIR / "yolox_fp32.tflite"
        crops = []
        for f in frames:
            x = np.ascontiguousarray(cm.letterbox(f).transpose(2, 0, 1)[None].astype(np.float32))
            outs, _, _ = cm.run_tflite(det, [x], runs=0)
            boxes = next(o for o in outs if o.shape[-1] == 4)[0]
            scores = next(o for o in outs if o.shape[-1] == 80)[0, :, 0]
            r = min(640 / f.shape[0], 640 / f.shape[1])
            top = boxes[np.argsort(-scores)[:4]] / r
            crops.append(cm.pose_crops(f, top))
        b = shape[0]
        xs = [c[:b] for c in crops]
    return {inp: [x.astype(np.float32) for x in xs]}


def summarise(profile: dict) -> dict:
    s = profile.get("execution_summary", {})
    units: dict[str, int] = {}
    for layer in profile.get("execution_detail", []) or []:
        u = layer.get("compute_unit", "?")
        units[u] = units.get(u, 0) + 1
    t = s.get("estimated_inference_time")
    return {"ms": round(t / 1000, 2) if t else None,
            "peak_mem_MB": round(s.get("estimated_inference_peak_memory", 0) / 2**20, 1) or None,
            "first_load_ms": round(s.get("first_load_time", 0) / 1000, 1) or None,
            "layers_by_unit": units}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--list-devices", action="store_true")
    ap.add_argument("--video", type=Path, default=Path.home() / "codebase/ba-app-test/clip.mov")
    ap.add_argument("--models", nargs="*", default=list(INPUTS))
    ap.add_argument("--chips", nargs="*", default=list(CHIPS))
    ap.add_argument("--variants", nargs="*", default=VARIANTS)
    ap.add_argument("--dry-run", action="store_true", help="resolve devices and files, submit nothing")
    a = ap.parse_args()

    if not (Path.home() / ".qai_hub/client.ini").exists():
        raise SystemExit("还没有 AI Hub token：请先运行 .venv-android/bin/qai-hub configure --api_token <token>")
    import qai_hub as hub

    if a.list_devices:
        for d in hub.get_devices():
            chip = next((x for x in d.attributes if x.startswith("chipset:")), "")
            print(f"{d.name:45s} {d.os:8s} {chip}")
        return

    devices = resolve_devices(hub, a.chips)
    jobs = []  # (model, variant, chip, compile_job or None, profile_job)
    for name in a.models:
        onnx_path = MODELS_DIR / f"{name}.onnx"
        if not onnx_path.exists():
            raise SystemExit(f"{onnx_path} 不存在：先运行 scripts/android/convert_models.py")
        inp, shape = INPUTS[name]
        specs = {inp: (shape, "float32")}
        if a.dry_run:
            print("would submit", name, a.variants, list(devices))
            continue
        model = hub.upload_model(str(onnx_path), name=f"ba-{name}")
        quantized = None
        if any(v.endswith("w8a16") for v in a.variants):
            print(f"{name}: quantize job (w8a16, calibrated on {a.video.name})", flush=True)
            # quantize jobs take a float ONNX model; compile it to ONNX first so input specs are pinned
            pre = hub.submit_compile_job(model, device=next(iter(devices.values())), input_specs=specs,
                                         options="--target_runtime onnx", name=f"ba-{name}-onnx")
            qjob = hub.submit_quantize_job(pre.get_target_model(), calibration_data=calibration(a.video, name),
                                           weights_dtype=hub.QuantizeDtype.INT8,
                                           activations_dtype=hub.QuantizeDtype.INT16, name=f"ba-{name}-w8a16")
            quantized = qjob.get_target_model()
        for chip, dev in devices.items():
            for v in a.variants:
                src, opts = model, None
                if v == "qnn_float":
                    opts = "--target_runtime qnn_context_binary"
                elif v == "tflite_float":
                    opts = "--target_runtime tflite"
                elif v == "qnn_w8a16":
                    src, opts = quantized, "--target_runtime qnn_context_binary --quantize_io"
                elif v == "tflite_w8a16":
                    src, opts = quantized, "--target_runtime tflite --quantize_io"
                if v == "litert_fp16":
                    tfl = MODELS_DIR / f"{name}_fp16.tflite"
                    pj = hub.submit_profile_job(str(tfl), device=dev, name=f"ba-{name}-{v}")
                    jobs.append((name, v, chip, None, pj))
                    continue
                cj = hub.submit_compile_job(src, device=dev, input_specs=None if src is quantized else specs,
                                            options=opts, name=f"ba-{name}-{v}")
                pj = hub.submit_profile_job(cj.get_target_model(), device=dev, name=f"ba-{name}-{v}")
                jobs.append((name, v, chip, cj, pj))
                print(f"submitted {name} {v} {CHIPS[chip][0]}: {pj.url}", flush=True)
    if a.dry_run:
        return

    results = []
    for name, v, chip, cj, pj in jobs:
        rec = {"model": name, "variant": v, "chip": CHIPS[chip][0], "device": pj.device.name, "profile_job": pj.url}
        try:
            st = pj.wait()
            if not st.success:
                rec["error"] = st.message
            else:
                rec.update(summarise(pj.download_profile()))
        except Exception as e:  # noqa: BLE001 - keep the others
            rec["error"] = f"{type(e).__name__}: {e}"
        if cj is not None and "error" in rec:
            cst = cj.get_status()
            if not cst.success:
                rec["compile_error"] = cst.message
        results.append(rec)
        print(json.dumps(rec, ensure_ascii=False), flush=True)

    (ROOT / "android/aihub_results.json").write_text(json.dumps(
        {"date": time.strftime("%Y-%m-%d"), "results": results}, indent=1, ensure_ascii=False))
    lines = ["| 模型 | 方式 | 芯片 | ms | 峰值内存 MB | 层：NPU/GPU/CPU |", "|---|---|---|---|---|---|"]
    for r in results:
        u = r.get("layers_by_unit", {})
        lines.append(f"| {r['model']} | {r['variant']} | {r['chip']} | {r.get('ms', r.get('error', '')[:60])} | "
                     f"{r.get('peak_mem_MB', '')} | {u.get('NPU', 0)}/{u.get('GPU', 0)}/{u.get('CPU', 0)} |")
    (ROOT / "android/aihub_results.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
