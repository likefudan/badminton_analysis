"""Phase 0 of the Android study: compile and profile the app's three default models on Qualcomm AI Hub
(real Snapdragon phones in Qualcomm's cloud), per model and chip: milliseconds, peak memory, and on which unit
(NPU / GPU / CPU) every layer ran.

Needs an AI Hub API token, configured once by the owner (never put it in this repository):
    .venv-android/bin/qai-hub configure --api_token <token>       # writes ~/.qai_hub/client.ini

Inputs are the files scripts/android/convert_models.py writes to android/models/:
    tracknet.onnx, yolox.onnx, rtmpose_b1.onnx, rtmpose_b4.onnx      (fp32 ONNX, what AI Hub compiles)
    <model>_fp32.tflite, <model>_fp16.tflite                         (litert-torch's own conversions)

Variants per model and chip:
    qnn_float     ONNX -> QNN DLC, float (runs fp16 on the Hexagon NPU)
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
    "8eg5": ("Snapdragon 8 Elite Gen 5", r"snapdragon-8-?elite-?gen-?5(-for-galaxy)?$"),
    "8e": ("Snapdragon 8 Elite", r"snapdragon-8-?elite(-for-galaxy)?$"),
    "8g3": ("Snapdragon 8 Gen 3", r"snapdragon-8-?gen-?3(-for-galaxy)?$"),
    "7g4": ("Snapdragon 7 Gen 4", r"snapdragon-7-?gen-?4$"),
}
INPUTS = {  # name, shape, of the ONNX the app's models come from
    "tracknet": ("input", (2, 27, 288, 512)),
    "yolox": ("input", (1, 3, 640, 640)),
    "rtmpose_b1": ("input", (1, 3, 256, 192)),
    "rtmpose_b4": ("input", (4, 3, 256, 192)),
}
VARIANTS = ["qnn_float", "tflite_float", "litert_fp16", "qnn_w8a16", "tflite_w8a16"]
EXTRA_VARIANTS = ["qnn_w8a8", "tflite_w8a8"]  # collected when present (int8 activations: 7 Gen 4 has no fp16 on its NPU)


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
        hits.sort(key=lambda d: ("(family)" in d.name.lower(), "qrd" in d.name.lower(), len(d.name), d.name))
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


def write_results(results: list[dict]) -> None:
    (ROOT / "android/aihub_results.json").write_text(json.dumps(
        {"date": time.strftime("%Y-%m-%d"), "results": results}, indent=1, ensure_ascii=False))
    lines = ["| 模型 | 方式 | 芯片 | ms | 峰值内存 MB | 层：NPU/GPU/CPU |", "|---|---|---|---|---|---|"]
    for r in results:
        u = r.get("layers_by_unit", {})
        lines.append(f"| {r['model']} | {r['variant']} | {r['chip']} | {r.get('ms', r.get('error', '')[:60])} | "
                     f"{r.get('peak_mem_MB', '')} | {u.get('NPU', 0)}/{u.get('GPU', 0)}/{u.get('CPU', 0)} |")
    (ROOT / "android/aihub_results.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))


def collect(hub, devices: dict) -> list[dict]:
    """The newest profile job per (name, device) among this account's ba-* jobs, plus why a compile failed."""
    by_dev = {d.name: k for k, d in devices.items()}
    latest, compiles = {}, {}
    for off in range(0, 2000, 50):
        page = hub.get_job_summaries(offset=off, limit=50)
        if not page:
            break
        for s in page:
            if not (s.name or "").startswith("ba-") or s.device_name not in by_dev:
                continue
            key = (s.name, s.device_name)
            target = latest if s.job_type == hub.JobType.INFERENCE else compiles if s.job_type == hub.JobType.COMPILE else None
            if target is not None and key not in target:  # newest first
                target[key] = s
    results = []
    for (name, dev), cs in sorted(compiles.items(), key=lambda kv: kv[0]) + [((n, d), None) for (n, d) in latest if (n, d) not in compiles]:
        model, variant = name[3:].rsplit("-", 1)
        if variant not in VARIANTS + EXTRA_VARIANTS or model not in INPUTS:
            continue  # ba-<model>-onnx (the step before quantizing), ba-acc-* inference runs
        rec = {"model": model, "variant": variant, "chip": CHIPS[by_dev[dev]][0], "device": dev}
        ps = latest.get((name, dev))
        if cs is not None and cs.status.code != "SUCCESS" and ps is None:
            rec["error"] = f"compile failed: {hub.get_job(cs.job_id).get_status().message}"
        elif ps is None:
            rec["error"] = "no profile job"
        else:
            rec["profile_job"] = ps.url
            st = ps.status
            if st.code != "SUCCESS":
                rec["error"] = f"profile {st.code}: {hub.get_job(ps.job_id).get_status().message}"
            else:
                rec.update(summarise(hub.get_job(ps.job_id).download_profile()))
        results.append(rec)
        print(json.dumps(rec, ensure_ascii=False)[:300], flush=True)
    order = {k: i for i, k in enumerate(INPUTS)}, {v: i for i, v in enumerate(VARIANTS + EXTRA_VARIANTS)}, {c[0]: i for i, c in enumerate(CHIPS.values())}
    results.sort(key=lambda r: (order[0].get(r["model"], 9), order[2].get(r["chip"], 9), order[1].get(r["variant"], 9)))
    return results


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--list-devices", action="store_true")
    ap.add_argument("--video", type=Path, default=Path.home() / "codebase/ba-app-test/clip.mov")
    ap.add_argument("--models", nargs="*", default=list(INPUTS))
    ap.add_argument("--chips", nargs="*", default=list(CHIPS))
    ap.add_argument("--variants", nargs="*", default=VARIANTS)
    ap.add_argument("--dry-run", action="store_true", help="resolve devices and files, submit nothing")
    ap.add_argument("--collect", action="store_true",
                    help="submit nothing: gather the latest finished ba-* profile jobs of this account and write the tables")
    a = ap.parse_args()

    if not (Path.home() / ".qai_hub/client.ini").exists():
        raise SystemExit("还没有 AI Hub token：请先运行 .venv-android/bin/qai-hub configure --api_token <token>")
    import qai_hub as hub
    hub.set_verbose(False)

    if a.list_devices:
        for d in hub.get_devices():
            chip = next((x for x in d.attributes if x.startswith("chipset:")), "")
            print(f"{d.name:45s} {d.os:8s} {chip}")
        return

    devices = resolve_devices(hub, a.chips)
    if a.collect:
        return write_results(collect(hub, devices))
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
          try:
            print(f"{name}: quantize job (w8a16, calibrated on {a.video.name})", flush=True)
            # quantize jobs take a float ONNX model; compile it to ONNX first so input specs are pinned
            pre = hub.submit_compile_job(model, device=next(iter(devices.values())), input_specs=specs,
                                         options="--target_runtime onnx", name=f"ba-{name}-onnx")
            qjob = hub.submit_quantize_job(pre.get_target_model(), calibration_data=calibration(a.video, name),
                                           weights_dtype=hub.QuantizeDtype.INT8,
                                           activations_dtype=hub.QuantizeDtype.INT16, name=f"ba-{name}-w8a16")
            quantized = qjob.get_target_model()
          except Exception as e:  # noqa: BLE001 - float variants still run
            print(f"{name}: quantize failed: {type(e).__name__}: {e}", flush=True)
            for chip in devices:
                for v in a.variants:
                    if v.endswith("w8a16"):
                        jobs.append((name, v, chip, None, f"quantize failed: {e}"[:300]))
        for chip, dev in devices.items():
            for v in a.variants:
                if v.endswith("w8a16") and quantized is None:
                    continue
                src, opts = model, None
                if v == "qnn_float":
                    opts = "--target_runtime qnn_dlc"
                elif v == "tflite_float":
                    opts = "--target_runtime tflite"
                elif v == "qnn_w8a16":
                    src, opts = quantized, "--target_runtime qnn_dlc --quantize_io"
                elif v == "tflite_w8a16":
                    src, opts = quantized, "--target_runtime tflite --quantize_io"
                if v == "litert_fp16":
                    tfl = MODELS_DIR / f"{name}_fp16.tflite"
                    pj = hub.submit_profile_job(str(tfl), device=dev, name=f"ba-{name}-{v}")
                    jobs.append((name, v, chip, None, pj))
                    continue
                cj = hub.submit_compile_job(src, device=dev, input_specs=None if src is quantized else specs,
                                            options=opts, name=f"ba-{name}-{v}")
                jobs.append((name, v, chip, cj, None))  # profile submitted once the compile is done
                print(f"submitted {name} {v} {CHIPS[chip][0]}: {cj.url}", flush=True)
    if a.dry_run:
        return

    # compile jobs first, then the profile jobs of those that compiled (all submitted before waiting on any)
    ready = []
    for name, v, chip, cj, pj in jobs:
        if isinstance(pj, str):
            ready.append((name, v, chip, None, pj))
            continue
        if pj is None:
            st = cj.wait()
            if not st.success:
                ready.append((name, v, chip, cj, f"compile failed: {st.message}"))
                continue
            pj = hub.submit_profile_job(cj.get_target_model(), device=devices[chip], name=f"ba-{name}-{v}")
        ready.append((name, v, chip, cj, pj))
    results = []
    for name, v, chip, cj, pj in ready:
        rec = {"model": name, "variant": v, "chip": CHIPS[chip][0]}
        if isinstance(pj, str):
            rec["error"] = pj
            results.append(rec)
            print(json.dumps(rec, ensure_ascii=False), flush=True)
            continue
        rec.update({"device": pj.device.name, "profile_job": pj.url})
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

    write_results(results)


if __name__ == "__main__":
    main()
