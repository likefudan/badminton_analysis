"""Release records of the iPhone app's analysis models: what is in each published version, where every
model came from, how it was converted, how fast it runs and how it differs from the version before.

One record per published version, models/releases/<version>.json in this repository (the git history is
the release history), uploaded next to the manifest by scripts/publish_app_models.py and shown on the
website's 「模型管理」 page (owner and admins). Format 1:

  {"format": 1, "version": "20261210-9b705c85", "created": "...Z", "previous": "20261208-4226ef85",
   "note": "why this version (required)", "git_commit": "...", "backfilled": false,
   "storage": {"provider": "r2", "url": "https://ba.llmat.dev/api/v1/models/files/{version}/{path}"},
   "kinds": [{"kind": "detector", "label": "人体检测", "models": [
       {"name": "yolox_m_coco", "label": "YOLOX-m（COCO）", "version": "20261210-1a2b3c4d", "changed": true,
        "content_sha256": "...", "files": ["yolox_m_coco_det_fp16_46c6649008.mlpackage"],
        "source": {"upstream": "...", "sha256": "...", "license": "Apache-2.0", "training_data": "COCO 2017"},
        "export": {"script": "...", "commit": "...", "precision": "fp16", "target": "iOS 16 / macOS 13", ...},
        "checks": {"units": "neural_engine", "ops": 265, "ops_off_unit": {}, "mac_ms": {...}, "iphone_ms": {...},
                   "vs_previous": {...}},
        "notes": "what changed in this model"}]}]}

 * A model's version is the date it first shipped and the first 8 hex digits of its content hash (the
   sha256 of its files), so a model that did not change keeps its version from one release to the next.
 * "storage" is where the files of the version are; the App reads the manifest, not this, so moving the
   files elsewhere (Hugging Face, say) only changes this template and the manifest's host.

Commands (on the Mac):

  python scripts/model_release.py check [DIR] [--previous DIR] [--video clip.mp4]
      the pre-release checks on a staged folder (default: the models publish_app_models.py would pick):
      every layer on the unit it is meant for (MLComputePlan), Mac timing, and the outputs of every
      changed model against the previous version's on random inputs and real frames
  python scripts/model_release.py compare OLD_JOB NEW_JOB
      the same recording analysed in the App (Simulator or BA Dev, -modelsDir) with both versions:
      people found, keypoint differences, hits, rallies, running distances
  python scripts/model_release.py record DIR --note "..." [--previous DIR] [--iphone detector=9.2 ...]
      runs the checks and writes models/releases/<version>.json for the staged folder DIR
      (scripts/publish_app_models.py --out DIR stages it)
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import subprocess
import sys
import time
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
RELEASES = ROOT / "models" / "releases"
STORAGE = {"provider": "r2", "url": "https://ba.llmat.dev/api/v1/models/files/{version}/{path}"}
MEGVII = "https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_m.onnx"
RTMPOSE = "https://download.openmmlab.com/mmpose/v1/projects/rtmposev1/onnx_sdk/rtmpose-m_simcc-body7_pt-body7_420e-256x192-e48f03d0_20230504.zip"

# kind -> label; then every model of the app: name, label, which published names are its files,
# the unit the app runs it on, where it comes from and how it is made. The licences are NOTICE's.
KINDS = {"detector": "人体检测", "pose": "骨架", "shuttle": "找球", "stroke": "击球类型", "hit_side": "击球方判断",
         "hit_events": "击球/落地判断"}
MODELS = [
    {"kind": "detector", "name": "yolox_m_coco", "label": "YOLOX-m（COCO）", "units": "neural_engine",
     "match": lambda n: n.startswith("yolox_m_coco_det_fp16_"),
     "source": {"upstream": MEGVII, "sha256": "21ff6cfdeb53b013bac2249599e55f00bff3cfdfdab37ed7a4620818c1d15b3f",
                "license": "Apache-2.0", "training_data": "COCO 2017"},
     "export": {"script": "scripts/export_yolox_coco_coreml.py", "precision": "fp16", "target": "iOS 16 / macOS 13",
                "input": "1x3x640x640 BGR 0-255", "outputs": "boxes (1,8400,4), scores (1,8400,80)"}},
    {"kind": "pose", "name": "rtmpose_m", "label": "RTMPose-m（body7）", "units": "neural_engine",
     "match": lambda n: n.startswith("rtmpose-m_") and "pose_fp16_b" in n,
     "source": {"upstream": RTMPOSE, "license": "Apache-2.0（权重）；训练数据有非商用的，见 NOTICE",
                "training_data": "body7（7 个人体关键点数据集）"},
     "export": {"script": "src/badminton/coreml_native.py", "precision": "fp16", "target": "iOS 16 / macOS 13",
                "batches": [1, 2, 4], "input": "nx3x256x192"},
     # 2 and 4 at once: Core ML runs the last 7x7, 768 -> 17 conv on the CPU. Split in two it stays on the
     # Neural Engine, but the sums' order changes and the outputs are no longer the old ones bit for bit.
     "allow_off_unit": {"conv": "2 人、4 人版本末尾 7×7 卷积在 CPU 上：拆开能留在神经引擎，但输出就不再逐位相同"}},
    {"kind": "shuttle", "name": "tracknet", "label": "TrackNetV3（微调 tracknet-ft-v1）", "units": "neural_engine",
     "match": lambda n: n.startswith("tracknetv3_tracknet_fp16_"),
     "source": {"upstream": "https://github.com/likefudan/badminton_analysis/releases/download/tracknet-ft-v1/tracknetv3_tracknet_fp16_b2.mlpackage.zip",
                "sha256": "0822dc0b7ae0a7cd91e9153e99582063913acf40e982ec0bcc2d51fb2ebae548", "license": "MIT",
                "training_data": "TrackNetV3 原始权重 + IMG_0971 的 1247 帧标注（docs/tracknet_finetune.md）"},
     "export": {"script": "src/badminton/shuttle.py（GitHub Release 资产）", "precision": "fp16", "batches": [2]}},
    {"kind": "stroke", "name": "bst_cg_ap", "label": "BST-CG-AP", "units": "cpu",
     "match": lambda n: n.startswith("bst_"),
     "source": {"upstream": "BST 仓库发布的 bst_CG_AP_JnB_bone 权重", "license": "MIT", "training_data": "ShuttleSet"},
     "export": {"script": "scripts/export_bst_coreml.py", "precision": "fp32"}},
    {"kind": "hit_side", "name": "hit_side_model", "label": "击球方树模型（FineBadminton）", "units": "cpu",
     "match": lambda n: n == "hit_side_model.json",
     "source": {"upstream": "hit_side_model_fb.json", "license": "Apache-2.0（FineBadminton-20K 标注）",
                "training_data": "FineBadminton-20K"},
     "export": {"script": "scripts/train_side_model.py", "precision": "JSON 树"}},
    {"kind": "hit_events", "name": "hit_classifier", "label": "击球/落地树模型（FineBadminton）", "units": "cpu",
     "match": lambda n: n == "hit_classifier.json",
     "source": {"upstream": "hit_classifier_fb.json", "license": "Apache-2.0（FineBadminton-20K 标注）",
                "training_data": "FineBadminton-20K"},
     "export": {"script": "scripts/train_hit_classifier.py", "precision": "JSON 树"}},
]


def model_of(name: str) -> dict | None:
    """The MODELS entry a published top-level name (file or .mlpackage) belongs to."""
    return next((m for m in MODELS if m["match"](name)), None)


def git_commit() -> str:
    try:
        return subprocess.run(["git", "-C", str(ROOT), "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return ""


def group(manifest: dict) -> dict[str, list[dict]]:
    """model name -> its manifest entries (path, size, sha256)."""
    out: dict[str, list[dict]] = {}
    for f in manifest["files"]:
        top = f["path"].split("/")[0]
        m = model_of(top)
        if m is None:
            raise SystemExit(f"{top} 不在 scripts/model_release.py 的 MODELS 里：先登记它的来源和许可证")
        out.setdefault(m["name"], []).append(f)
    return out


def content_sha(entries: list[dict]) -> str:
    """The hash of a model's files: inside each package, path and sha256 (the package's own name,
    which carries a cache digest, does not count)."""
    inner = sorted((f["path"].split("/", 1)[-1] if "/" in f["path"] else "", f["sha256"]) for f in entries)
    tops = sorted({f["path"].split("/")[0].rsplit("_", 1)[0] for f in entries})
    return hashlib.sha256(json.dumps([tops, inner]).encode()).hexdigest()


def load_record(version: str) -> dict | None:
    p = RELEASES / f"{version}.json"
    return json.loads(p.read_text()) if p.exists() else None


def latest_record() -> dict | None:
    recs = [json.loads(p.read_text()) for p in sorted(RELEASES.glob("*.json"))]
    return max(recs, key=lambda r: r["created"]) if recs else None


# ---------- checks ----------

def plan_units(pkg: Path) -> tuple[int, dict[str, int]]:
    """(number of operations, {"op@unit": count} of those not on the Neural Engine) for CPU_AND_NE."""
    import coremltools as ct
    from coremltools.models.compute_device import MLNeuralEngineComputeDevice
    from coremltools.models.compute_plan import MLComputePlan

    m = ct.models.MLModel(str(pkg), compute_units=ct.ComputeUnit.CPU_AND_NE)
    plan = MLComputePlan.load_from_path(m.get_compiled_model_path(), compute_units=ct.ComputeUnit.CPU_AND_NE)
    ops = [o for o in plan.model_structure.program.functions["main"].block.operations if o.operator_name != "const"]
    off: dict[str, int] = {}
    for o in ops:
        u = plan.get_compute_device_usage_for_mlprogram_operation(o)
        if u is None or not isinstance(u.preferred_compute_device, MLNeuralEngineComputeDevice):
            dev = type(u.preferred_compute_device).__name__.replace("ML", "").replace("ComputeDevice", "") if u else "?"
            key = f"{o.operator_name.split('.')[-1]}@{dev}"
            off[key] = off.get(key, 0) + 1
    return len(ops), off


def _inputs(model, rng, real: dict | None):
    d = model.get_spec().description
    feed = {}
    for i in d.input:
        t = i.type.multiArrayType
        shape = list(t.shape)
        dtype = np.int32 if t.dataType == t.INT32 else np.float32
        if real is not None and i.name in real and list(real[i.name].shape) == shape:
            feed[i.name] = real[i.name]
        elif dtype == np.int32:
            feed[i.name] = np.full(shape, shape[-1] if shape else 1, np.int32)
        else:
            lo, hi = (0, 255) if shape[-2:] == [640, 640] else (-2, 2)
            feed[i.name] = rng.uniform(lo, hi, shape).astype(np.float32)
    return feed


def time_model(pkg: Path, units: str, runs: int = 20) -> float:
    import coremltools as ct

    m = ct.models.MLModel(str(pkg), compute_units=getattr(ct.ComputeUnit, units))
    feed = _inputs(m, np.random.RandomState(0), None)
    for _ in range(3):
        m.predict(feed)
    ts = []
    for _ in range(runs):
        t = time.perf_counter()
        m.predict(feed)
        ts.append((time.perf_counter() - t) * 1000)
    return round(float(np.median(ts)), 2)


def real_frames(video: Path | None, n: int = 8) -> list[np.ndarray]:
    if video is None or not video.exists():
        return []
    import cv2

    cap = cv2.VideoCapture(str(video))
    total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT)) or 1
    out = []
    for k in range(n):
        cap.set(cv2.CAP_PROP_POS_FRAMES, int(total * (k + 0.5) / n))
        ok, fr = cap.read()
        if ok:
            out.append(fr)
    return out


def letterbox(fr: np.ndarray) -> np.ndarray:
    import cv2

    h, w = fr.shape[:2]
    r = min(640 / h, 640 / w)
    img = np.full((640, 640, 3), 114, np.uint8)
    img[:int(h * r), :int(w * r)] = cv2.resize(fr, (int(w * r), int(h * r)))
    return img.transpose(2, 0, 1)[None].astype(np.float32)


def people(out: dict, thr: float = 0.3) -> np.ndarray:
    import cv2

    b, s = out["boxes"][0].astype(np.float32), out["scores"][0][:, 0].astype(np.float32)
    k = s > thr
    b, s = b[k], s[k]
    idx = cv2.dnn.NMSBoxes([[*x[:2], *(x[2:] - x[:2])] for x in b], s.tolist(), thr, 0.45) if len(b) else []
    return b[np.array(idx).reshape(-1)] if len(idx) else np.zeros((0, 4), np.float32)


def compare(kind: str, old: Path, new: Path, frames: list[np.ndarray]) -> dict:
    """Outputs of the previous and the new package on the same inputs, both on their app unit."""
    import coremltools as ct

    unit = ct.ComputeUnit.CPU_ONLY if kind in ("stroke",) else ct.ComputeUnit.CPU_AND_NE
    a, b = ct.models.MLModel(str(old), compute_units=unit), ct.models.MLModel(str(new), compute_units=unit)
    rng = np.random.RandomState(0)
    feed = _inputs(a, rng, None)
    oa, ob = a.predict(feed), b.predict(feed)
    res = {"random_max_abs_diff": {k: round(float(np.abs(np.asarray(oa[k], np.float32) - np.asarray(ob[k], np.float32)).max()), 5) for k in oa}}
    if kind == "detector" and frames:
        na = nb = 0
        diffs = []
        for fr in frames:
            x = letterbox(fr)
            pa, pb = people(a.predict({"input": x})), people(b.predict({"input": x}))
            na, nb = na + len(pa), nb + len(pb)
            for p in pa:
                if len(pb):
                    diffs.append(float(np.abs(pb - p).max(1).min()))
        res["real_frames"] = len(frames)
        res["people_previous"], res["people_new"] = na, nb
        if diffs:
            res["box_diff_px"] = {"median": round(float(np.median(diffs)), 2), "p95": round(float(np.percentile(diffs, 95)), 2)}
    if kind == "pose" and frames:
        import cv2

        shape = list(a.get_spec().description.input[0].type.multiArrayType.shape)
        mean, std = np.array([123.675, 116.28, 103.53]), np.array([58.395, 57.12, 57.375])
        crops = []
        for fr in frames:  # the middle of the picture, where the players are, resized like rtmlib's crop
            h, w = fr.shape[:2]
            c = cv2.resize(fr[h // 4:3 * h // 4, w // 3:2 * w // 3], (shape[3], shape[2]))
            crops.append(((c - mean) / std).transpose(2, 0, 1).astype(np.float32))
        d = []
        for i in range(0, len(crops) - shape[0] + 1, shape[0]):
            x = np.stack(crops[i:i + shape[0]])
            ra, rb = a.predict({"input": x}), b.predict({"input": x})
            ka = np.stack([ra["simcc_x"].argmax(-1), ra["simcc_y"].argmax(-1)], -1) / 2.0
            kb = np.stack([rb["simcc_x"].argmax(-1), rb["simcc_y"].argmax(-1)], -1) / 2.0
            d.append(np.linalg.norm(ka - kb, axis=-1).ravel())
        if d:
            dd = np.concatenate(d)
            res["keypoint_diff_px"] = {"median": round(float(np.median(dd)), 2), "p95": round(float(np.percentile(dd, 95)), 2),
                                       "n": int(len(dd))}
    res["bit_identical"] = bit_identical(kind, old, new, frames)
    return res


def bit_identical(kind: str, old: Path, new: Path, frames: list[np.ndarray]) -> dict:
    """Are the raw outputs of the two packages the same bit for bit, on each compute unit? Inputs: two
    random ones and the real frames (letterboxed for the detector, middle crops for pose)."""
    import coremltools as ct

    units = ["CPU_ONLY"] if kind == "stroke" else ["CPU_ONLY", "CPU_AND_NE", "CPU_AND_GPU"]
    out: dict = {}
    for u in units:
        cu = getattr(ct.ComputeUnit, u)
        a, b = ct.models.MLModel(str(old), compute_units=cu), ct.models.MLModel(str(new), compute_units=cu)
        rng = np.random.RandomState(1)
        feeds = [_inputs(a, rng, None) for _ in range(2)]
        if kind == "detector":
            feeds += [{"input": letterbox(fr)} for fr in frames]
        if kind == "pose" and frames:
            import cv2

            shape = list(a.get_spec().description.input[0].type.multiArrayType.shape)
            mean, std = np.array([123.675, 116.28, 103.53]), np.array([58.395, 57.12, 57.375])
            crops = []
            for fr in frames:
                h, w = fr.shape[:2]
                c = cv2.resize(fr[h // 4:3 * h // 4, w // 3:2 * w // 3], (shape[3], shape[2]))
                crops.append(((c - mean) / std).transpose(2, 0, 1).astype(np.float32))
            feeds += [{"input": np.stack(crops[i:i + shape[0]])} for i in range(0, len(crops) - shape[0] + 1, shape[0])]
        same = 0
        for f in feeds:
            oa, ob = a.predict(f), b.predict(f)
            same += all(np.array_equal(np.asarray(oa[k]), np.asarray(ob[k])) for k in oa)
        out[u] = {"inputs": len(feeds), "identical": same}
    return out


def check(folder: Path, previous: Path | None, video: Path | None, previous_record: dict | None) -> dict[str, dict]:
    """model name -> checks of the staged folder. Prints a summary; nothing is written."""
    manifest = json.loads((folder / "manifest.json").read_text())
    groups = group(manifest)
    prev_groups = group(json.loads((previous / "manifest.json").read_text())) if previous else {}
    prev_sha = {m["name"]: m["content_sha256"] for k in (previous_record or {}).get("kinds", []) for m in k["models"]}
    frames = real_frames(video)
    out: dict[str, dict] = {}
    problems = []
    for spec in MODELS:
        name = spec["name"]
        if name not in groups:
            continue
        tops = sorted({f["path"].split("/")[0] for f in groups[name]})
        pkgs = [folder / t for t in tops if t.endswith(".mlpackage")]
        c: dict = {"units": spec["units"]}
        if pkgs:
            c["ops"], c["ops_off_unit"], c["mac_ms"] = {}, {}, {}
            for p in pkgs:
                n, off = plan_units(p)
                c["ops"][p.name] = n
                if spec["units"] == "neural_engine" and off:
                    c["ops_off_unit"][p.name] = off
                    allowed = spec.get("allow_off_unit", {})
                    if all(op.split("@")[0] in allowed for op in off):
                        print(f"{p.name}：{off}，已知：{'；'.join(allowed.values())}")
                    else:
                        problems.append(f"{p.name}：{sum(off.values())} 个操作不在神经引擎上 {off}")
                runits = {"neural_engine": "CPU_AND_NE", "cpu": "CPU_ONLY"}[spec["units"]]
                c["mac_ms"][p.name] = {"app_unit": time_model(p, runits)}
                if spec["units"] == "neural_engine":  # the CPU models (BST) can crash Core ML's GPU path
                    c["mac_ms"][p.name]["gpu"] = time_model(p, "CPU_AND_GPU")
        changed = prev_sha.get(name) != content_sha(groups[name]) if prev_sha else True
        if changed and name in prev_groups and pkgs:
            olds = sorted({f["path"].split("/")[0] for f in prev_groups[name]})
            pairs = list(zip([previous / o for o in olds if o.endswith(".mlpackage")], pkgs))
            c["vs_previous"] = {new.name: compare(spec["kind"], old, new, frames) for old, new in pairs}
        out[name] = c
        print(f"{name}: {json.dumps(c, ensure_ascii=False)}")
    if problems:
        print("\n有问题：\n  " + "\n  ".join(problems))
    else:
        print("\n检查通过：每个模型的每一层都在它该用的计算单元上")
    return out


# ---------- the same recording analysed with two model versions ----------

def read_people_log(path: Path) -> dict[int, list[tuple[np.ndarray, np.ndarray]]]:
    """people.log of an App analysis (Checkpoint.swift PeopleLog): frame -> [(box (4,), keypoints (k, 2))]."""
    import struct

    data, at, out = path.read_bytes(), 0, {}

    def take(fmt):
        nonlocal at
        v = struct.unpack_from("<" + fmt, data, at)
        at += struct.calcsize("<" + fmt)
        return v

    while at < len(data):
        frame, n = take("ii")
        people = []
        for _ in range(n):
            box = np.array(take("4d"))
            (k,) = take("i")
            kp = np.array(take(f"{2 * k}d")).reshape(k, 2)
            take(f"{k}d")
            people.append((box, kp))
        if take("B")[0] == 1:
            (slots,) = take("i")
            for _ in range(slots):
                if take("B")[0] == 1:
                    (m,) = take("i")
                    take(f"{m}f")
            (m,) = take("i")
            take(f"{m}f")
        out[frame] = people
    return out


def compare_results(old: Path, new: Path) -> dict:
    """Two App analyses of the same recording (a job folder with people.log and results/): people found,
    keypoints of matched people, hits (frame, player, type), rallies and running distances."""
    def results(d: Path) -> Path:
        return d / "results" if (d / "results").is_dir() else d

    def doc(d: Path, suffix: str):
        f = next(results(d).glob(f"*.{suffix}.json"), None)
        return json.loads(f.read_text()) if f else None

    out: dict = {}
    for log in ("people.log", "shuttle.log"):
        if (old / log).exists() and (new / log).exists():
            out[log.replace(".", "_") + "_identical"] = (old / log).read_bytes() == (new / log).read_bytes()
    if (old / "people.log").exists() and (new / "people.log").exists():
        a, b = read_people_log(old / "people.log"), read_people_log(new / "people.log")
        frames = sorted(set(a) & set(b))
        same_n = sum(len(a[f]) == len(b[f]) for f in frames)
        d = []
        for f in frames:
            for box, kp in a[f]:
                if not b[f]:
                    continue
                j = int(np.argmin([np.abs(bb - box).max() for bb, _ in b[f]]))
                if np.abs(b[f][j][0] - box).max() < 20:
                    d.append(np.linalg.norm(b[f][j][1] - kp, axis=1))
        dd = np.concatenate(d) if d else np.zeros(0)
        out["people"] = {"frames": len(frames), "same_count_pct": round(100 * same_n / max(len(frames), 1), 1),
                         "people_old": sum(len(a[f]) for f in frames), "people_new": sum(len(b[f]) for f in frames)}
        if len(dd):
            out["people"]["keypoint_diff_px"] = {"median": round(float(np.median(dd)), 2), "p95": round(float(np.percentile(dd, 95)), 2),
                                                 "max": round(float(dd.max()), 1)}
    sa, sb = doc(old, "strokes"), doc(new, "strokes")
    if sa and sb:
        ka = [(s["frame"], s.get("player_id"), s.get("type")) for s in sa["strokes"]]
        kb = [(s["frame"], s.get("player_id"), s.get("type")) for s in sb["strokes"]]
        near = sum(any(abs(x[0] - y[0]) <= 2 for y in kb) for x in ka)
        out["hits"] = {"old": len(ka), "new": len(kb), "within_2_frames": near,
                       "same_type": sum(any(abs(x[0] - y[0]) <= 2 and x[2] == y[2] for y in kb) for x in ka)}
    ca, cb = doc(old, "cut"), doc(new, "cut")
    if ca and cb:
        out["rallies"] = {"old": len(ca["rallies"]), "new": len(cb["rallies"]),
                          "max_edge_diff_s": round(max((abs(x - y) for p, q in zip(ca["rallies"], cb["rallies"]) for x, y in zip(p, q)), default=0), 3)}
    ma, mb = doc(old, "movement"), doc(new, "movement")
    if ma and mb:
        out["distance_m"] = {str(p["id"]): [p["distance_m"], q["distance_m"]] for p, q in zip(ma["players"], mb["players"])}
    return out


# ---------- the record ----------

def build_record(manifest: dict, note: str, checks: dict[str, dict], previous: dict | None,
                 iphone: dict[str, dict] | None = None, notes: dict[str, str] | None = None, backfilled: bool = False,
                 created: str | None = None, export_extra: dict[str, dict] | None = None) -> dict:
    if not note.strip():
        raise SystemExit("发布记录必须写说明（--note）")
    groups = group(manifest)
    prev_models = {m["name"]: m for k in (previous or {}).get("kinds", []) for m in k["models"]}
    day = manifest["version"].split("-")[0]
    commit = git_commit()
    kinds = []
    for kind, label in KINDS.items():
        models = []
        for spec in (s for s in MODELS if s["kind"] == kind and s["name"] in groups):
            entries = groups[spec["name"]]
            sha = content_sha(entries)
            prev = prev_models.get(spec["name"])
            same = prev is not None and prev["content_sha256"] == sha
            export = dict(spec["export"])
            export.update((export_extra or {}).get(spec["name"], {}))
            if not backfilled:
                export["commit"] = commit
                if spec["export"].get("precision") == "fp16":
                    from badminton import coreml_native as cn  # noqa: PLC0415

                    export["rewrites"] = cn.REWRITES
            m = {"name": spec["name"], "label": spec["label"],
                 "version": prev["version"] if same else f"{day}-{sha[:8]}", "changed": not same,
                 "content_sha256": sha, "files": sorted({f["path"].split("/")[0] for f in entries}),
                 "bytes": sum(f["size"] for f in entries), "source": spec["source"], "export": export,
                 "checks": {**(checks.get(spec["name"]) or {}), "iphone_ms": (iphone or {}).get(spec["name"])},
                 "notes": (notes or {}).get(spec["name"]) or ("和上一版相同" if same else "")}
            if same and not m["checks"].get("iphone_ms"):
                m["checks"]["iphone_ms"] = prev["checks"].get("iphone_ms")
            models.append(m)
        if models:
            kinds.append({"kind": kind, "label": label, "models": models})
    return {"format": 1, "version": manifest["version"],
            "created": created or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "previous": previous["version"] if previous else None, "note": note.strip(),
            "git_commit": "" if backfilled else commit, "backfilled": backfilled, "storage": STORAGE, "kinds": kinds}


def parse_iphone(items: list[str]) -> dict[str, dict]:
    """["rtmpose_m=1.2", "yolox_m_coco=9.1", "rtmpose_m:b4=2.0"] -> {name: {"app_unit": ms} or {"b4": ms}}"""
    out: dict[str, dict] = {}
    for it in items:
        k, _, v = it.partition("=")
        name, _, sub = k.partition(":")
        out.setdefault(name, {})[sub or "app_unit"] = float(v)
    return out


def main() -> None:
    sys.path.insert(0, str(ROOT / "src"))
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("check", "record"):
        p = sub.add_parser(name)
        p.add_argument("folder", type=Path, nargs="?" if name == "check" else None,
                       help="publish_app_models.py --out 放好的文件夹（有 manifest.json）")
        p.add_argument("--previous", type=Path, help="上一版的模型文件夹（比输出用；默认 ~/ba-models-local 如果版本对得上）")
        p.add_argument("--video", type=Path, default=Path.home() / "codebase/ba-models-test/sgl12.mp4",
                       help="取几帧真实画面比检测和骨架")
        if name == "record":
            p.add_argument("--note", required=True, help="这一版为什么发（必填）")
            p.add_argument("--iphone", action="append", default=[], help="真机测速，模型名=毫秒，比如 yolox_m_coco=9.1")
            p.add_argument("--model-note", action="append", default=[], help="模型名=这个模型改了什么")
    p = sub.add_parser("compare", help="同一段录像用新旧模型在 App 里分析的两个任务文件夹（模拟器或真机拷出来的）")
    p.add_argument("old", type=Path)
    p.add_argument("new", type=Path)
    a = ap.parse_args()
    if a.cmd == "compare":
        print(json.dumps(compare_results(a.old, a.new), ensure_ascii=False, indent=1))
        return
    folder = a.folder
    if folder is None:
        import tempfile

        folder = Path(tempfile.mkdtemp(prefix="ba-models-check-"))
        subprocess.run([sys.executable, str(ROOT / "scripts/publish_app_models.py"), "--out", str(folder)], check=True)
    prev_rec = latest_record()
    previous = a.previous
    if previous is None and prev_rec:
        guess = Path.home() / "ba-models-local"
        if (guess / "manifest.json").exists() and json.loads((guess / "manifest.json").read_text())["version"] == prev_rec["version"]:
            previous = guess
    checks = check(folder, previous, a.video, prev_rec)
    if a.cmd == "record":
        manifest = json.loads((folder / "manifest.json").read_text())
        if prev_rec and prev_rec["version"] == manifest["version"]:
            raise SystemExit(f"{manifest['version']} 已经有记录了")
        notes = dict(x.split("=", 1) for x in a.model_note)
        rec = build_record(manifest, a.note, checks, prev_rec, parse_iphone(a.iphone), notes)
        RELEASES.mkdir(parents=True, exist_ok=True)
        dst = RELEASES / f"{manifest['version']}.json"
        dst.write_text(json.dumps(rec, ensure_ascii=False, indent=1) + "\n")
        (folder / "release.json").write_text(dst.read_text())
        print(f"写好了：{dst.relative_to(ROOT)}（提交进仓库后再用 publish_app_models.py --from {folder} 发布）")


if __name__ == "__main__":
    main()
