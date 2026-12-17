"""Phase 0 of the Android study: the app's three default models -> LiteRT (.tflite fp32 / fp16) and ONNX,
then each run on the Mac CPU on real frames and compared with PyTorch.

  TrackNet  fine-tuned tracknet-ft-v1 (TrackNet_best.pt, sha256 a16e9641...), 2 windows per call:
            (2, 27, 288, 512) 0..1 RGB [median, 8 frames] -> heatmaps (2, 8, 288, 512)
  YOLOX-m   Megvii COCO yolox_m.onnx + decoding (scripts/export_yolox_coco_coreml.py), SPP pools chained
            into 5x5 (coreml_native.chain_spp_pools, as the app's Core ML model):
            (1, 3, 640, 640) BGR 0..255 -> boxes (1, 8400, 4), scores (1, 8400, 80)
  RTMPose-m body7 256x192, batch 1 and 4: (n, 3, 256, 192) normalised RGB -> simcc_x (n,17,384), simcc_y (n,17,512)

The ONNX models are read into PyTorch with onnx2torch the same way coreml_native.convert does (that module
is the PyTorch reference for them); TrackNet is built from TrackNetV3's model.py.

usage: .venv-android/bin/python scripts/android/convert_models.py --video clip.mov [--out android/models]
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import sys
import tempfile
import time
import traceback
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))
from badminton.coreml_native import CACHE_DIR, _prepare_onnx  # noqa: E402

TRACKNET_DIR = Path(os.environ.get("TRACKNETV3_DIR", Path.home() / "codebase/third_party/TrackNetV3"))
TRACKNET_CKPT = Path(os.environ.get("TRACKNET_FT", Path.home() / "codebase/badminton_analysis/data/tracknet_exp_0971/TrackNet_best.pt"))
YOLOX_ONNX = CACHE_DIR / "yolox_m_coco.onnx"
RTMPOSE_ONNX = Path.home() / ".cache/rtmlib/hub/checkpoints/rtmpose-m_simcc-body7_pt-body7_420e-256x192-e48f03d0_20230504.onnx"
MEAN = np.array([123.675, 116.28, 103.53], np.float32)
STD = np.array([58.395, 57.12, 57.375], np.float32)


# --- frames ------------------------------------------------------------------------

def read_frames(video: Path, start: int, n: int, step: int = 1) -> list[np.ndarray]:
    import cv2
    cap = cv2.VideoCapture(str(video))
    cap.set(cv2.CAP_PROP_POS_FRAMES, start)
    out = []
    while len(out) < n:
        ok, fr = cap.read()
        if not ok:
            break
        out.append(fr)
        for _ in range(step - 1):
            cap.grab()
    return out


def tracknet_inputs(video: Path, net) -> np.ndarray:
    """Two 8-frame windows of the video (with the median background), picked as the two where the PyTorch
    model sees the ball most (so the comparison covers real peaks, not just an empty heatmap)."""
    import cv2
    import torch
    rgb = lambda f: cv2.cvtColor(cv2.resize(f, (512, 288), interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2RGB)
    med = np.median(np.stack([rgb(f) for f in read_frames(video, 0, 40, 30)]), 0).astype(np.uint8)
    cands = []
    for s in range(60, 2400, 120):
        fr = [rgb(f) for f in read_frames(video, s, 8)]
        if len(fr) < 8:
            break
        x = np.concatenate([med] + fr, 2).transpose(2, 0, 1).astype(np.float32) / 255
        with torch.no_grad():
            hm = net(torch.from_numpy(x[None])).numpy()[0]
        cands.append(((hm.reshape(8, -1).max(1) > 0.5).sum(), s, x))
    cands.sort(key=lambda c: -c[0])
    print("TrackNet windows (frames with ball / start):", [(int(c[0]), c[1]) for c in cands[:2]], flush=True)
    return np.ascontiguousarray(np.stack([c[2] for c in cands[:2]]))


def letterbox(fr: np.ndarray) -> np.ndarray:
    import cv2
    h, w = fr.shape[:2]
    r = min(640 / h, 640 / w)
    img = np.full((640, 640, 3), 114, np.uint8)
    img[:int(h * r), :int(w * r)] = cv2.resize(fr, (int(w * r), int(h * r)), interpolation=cv2.INTER_LINEAR)
    return img


def pose_crops(fr: np.ndarray, boxes: np.ndarray) -> np.ndarray:
    """Simplified top-down crop (box x1.25, 192x256, RGB, normalised): enough to feed realistic inputs."""
    import cv2
    out = []
    for x0, y0, x1, y1 in boxes:
        cx, cy, bw, bh = (x0 + x1) / 2, (y0 + y1) / 2, (x1 - x0) * 1.25, (y1 - y0) * 1.25
        bw, bh = max(bw, bh * 0.75), max(bh, bw / 0.75)
        src = np.float32([[cx - bw / 2, cy - bh / 2], [cx + bw / 2, cy - bh / 2], [cx - bw / 2, cy + bh / 2]])
        dst = np.float32([[0, 0], [192, 0], [0, 256]])
        crop = cv2.warpAffine(fr, cv2.getAffineTransform(src, dst), (192, 256))
        out.append(((cv2.cvtColor(crop, cv2.COLOR_BGR2RGB).astype(np.float32) - MEAN) / STD).transpose(2, 0, 1))
    return np.ascontiguousarray(np.stack(out).astype(np.float32))


# --- models ------------------------------------------------------------------------

def tracknet_module():
    import torch
    spec = importlib.util.spec_from_file_location("tracknetv3_model", TRACKNET_DIR / "model.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    core = getattr(np, "_core", None) or np.core
    with torch.serialization.safe_globals([core.multiarray.scalar, np.dtype, type(np.dtype(np.float64))]):
        ckpt = torch.load(TRACKNET_CKPT, map_location="cpu")
    m = mod.TrackNet(in_dim=27, out_dim=8)
    m.load_state_dict(ckpt["model"])
    return m.eval()


class Named(__import__("torch").nn.Module):
    """onnx2torch module with a fixed tuple of outputs."""
    def __init__(self, net):
        super().__init__()
        self.net = net

    def forward(self, x):
        out = self.net(x)
        return tuple(out) if isinstance(out, (list, tuple)) else (out,)


class ConstArg:
    """A constant shape input (Slice starts, Resize scales...) as plain numbers, so torch.export does not
    see a data-dependent .tolist() on a lifted tensor. Duck-types the bits of torch.Tensor onnx2torch uses."""
    def __init__(self, a):
        self.a = np.asarray(a)

    def nelement(self): return self.a.size
    def tolist(self): return self.a.tolist()
    def detach(self): return self
    def cpu(self): return self
    def numpy(self): return self.a
    def __iter__(self): return iter(self.a.tolist())
    def __len__(self): return len(self.a)


class Bound(__import__("torch").nn.Module):
    """An onnx2torch op with its constant inputs baked in as Python numbers."""
    def __init__(self, mod, consts: dict[int, np.ndarray], n_args: int):
        super().__init__()
        self.mod, self.consts, self.n_args = mod, consts, n_args

    def forward(self, *dyn):
        it = iter(dyn)
        args = [ConstArg(self.consts[i]) if i in self.consts else next(it) for i in range(self.n_args)]
        if type(self.mod).__name__ == "OnnxReshape":
            shape = [int(v) for v in args[1].a]
            shape = [args[0].shape[i] if v == 0 else v for i, v in enumerate(shape)]
            return args[0].reshape(shape)
        if type(self.mod).__name__ == "OnnxSlice":
            from onnx2torch.node_converters.slice import _do_slice, _get_slices
            return _do_slice(args[0], *_get_slices(*(list(args[1:]) + [None] * (5 - len(args)))))
        return self.mod(*args)


def bake_constants(gm):
    """Slice / Reshape / Resize whose shape inputs are constants -> Bound modules (fx graph pass)."""
    n_baked = 0
    for node in list(gm.graph.nodes):
        if node.op != "call_module":
            continue
        mod = gm.get_submodule(node.target)
        if type(mod).__name__ not in ("OnnxSlice", "OnnxReshape", "OnnxResize"):
            continue
        consts = {}
        for i, a in enumerate(node.args):
            if getattr(a, "op", None) == "get_attr":
                obj = gm
                for part in a.target.split("."):
                    obj = getattr(obj, part)
                consts[i] = obj.detach().cpu().numpy()
            elif a is None and i > 0:
                consts[i] = None
        if not consts:
            continue
        consts = {i: v for i, v in consts.items() if v is not None}
        name = node.target.replace(".", "_") + "_baked"
        gm.add_submodule(name, Bound(mod, consts, len(node.args)))
        dyn = [a for i, a in enumerate(node.args) if i not in consts and a is not None]
        # None placeholders (e.g. Resize roi) stay positional: rebuild args keeping None
        with gm.graph.inserting_after(node):
            new = gm.graph.call_module(name, tuple(a for i, a in enumerate(node.args) if i not in consts))
        node.replace_all_uses_with(new)
        gm.graph.erase_node(node)
        n_baked += 1
    gm.graph.eliminate_dead_code()
    gm.recompile()
    return n_baked


def onnx_module(src: Path, batch: int, prepared: Path):
    import onnx
    from onnx2torch import convert as to_torch
    _prepare_onnx(str(src), str(prepared), batch)
    gm = to_torch(onnx.load(str(prepared)))
    print("baked", bake_constants(gm), "constant shape inputs", flush=True)
    return Named(gm).eval()


# --- run / compare -------------------------------------------------------------------

def run_tflite(path: Path, inputs: list[np.ndarray], runs: int = 5, threads: int = 4):
    from ai_edge_litert.interpreter import Interpreter
    it = Interpreter(model_path=str(path), num_threads=threads)
    it.allocate_tensors()
    ins = it.get_input_details()
    for d, x in zip(ins, inputs):
        it.set_tensor(d["index"], x.astype(d["dtype"]))
    it.invoke()
    outs = [it.get_tensor(d["index"]).copy() for d in it.get_output_details()]
    ts = []
    for _ in range(runs):
        t = time.perf_counter(); it.invoke(); ts.append((time.perf_counter() - t) * 1000)
    ops = op_counts(path)
    return outs, float(np.median(ts)), ops


def op_counts(path: Path) -> dict:
    try:
        from ai_edge_litert import schema_py_generated as s  # noqa
    except Exception:
        s = None
    try:
        from ai_edge_litert.interpreter import Interpreter
        it = Interpreter(model_path=str(path))
        counts: dict[str, int] = {}
        for op in it._get_ops_details():
            counts[op["op_name"]] = counts.get(op["op_name"], 0) + 1
        return dict(sorted(counts.items(), key=lambda kv: -kv[1]))
    except Exception as e:  # noqa
        return {"error": str(e)}


def match_outputs(ref: list[np.ndarray], got: list[np.ndarray]) -> list[np.ndarray]:
    """TFLite output order is not guaranteed: pair by shape (then order)."""
    left = list(got)
    out = []
    for r in ref:
        i = next(i for i, g in enumerate(left) if tuple(g.shape) == tuple(r.shape))
        out.append(left.pop(i))
    return out


def diffs(ref: list[np.ndarray], got: list[np.ndarray]) -> list[dict]:
    return [{"shape": list(r.shape), "max_abs": float(np.abs(r - g).max()), "mean_abs": float(np.abs(r - g).mean()),
             "ref_absmax": float(np.abs(r).max())} for r, g in zip(ref, got)]


def task_metrics(name: str, ref: list[np.ndarray], got: list[np.ndarray]) -> dict:
    if name == "tracknet":
        r, g = ref[0], got[0]
        pk = []
        for a, b in zip(r.reshape(-1, 288 * 512), g.reshape(-1, 288 * 512)):
            if a.max() < 0.5:
                continue
            ya, xa = divmod(int(a.argmax()), 512); yb, xb = divmod(int(b.argmax()), 512)
            pk.append(np.hypot(xa - xb, ya - yb))
        thr = [(int((a > 0.5).sum()), int((b > 0.5).sum())) for a, b in zip(r.reshape(-1, 288 * 512), g.reshape(-1, 288 * 512))]
        flips = int(sum(((a > 0.5) != (b > 0.5)).sum() for a, b in zip(r.reshape(-1, 288 * 512), g.reshape(-1, 288 * 512))))
        return {"frames_with_ball": len(pk), "peak_shift_px_max": float(max(pk) if pk else 0),
                "pixels_flipped_at_0.5": flips, "pixels_over_0.5_ref": sum(t[0] for t in thr)}
    if name == "yolox":
        rb, rs = ref; gb, gs = got
        a, b = rs[0, :, 0] > 0.3, gs[0, :, 0] > 0.3
        both = a & b
        return {"people_ref": int(a.sum()), "people_got": int(b.sum()), "disagree": int((a != b).sum()),
                "box_px_max_on_people": float(np.abs(rb[0][both] - gb[0][both]).max()) if both.any() else 0.0}
    if name.startswith("rtmpose"):
        (rx, ry), (gx, gy) = ref, got
        dx = np.abs(rx.argmax(-1) - gx.argmax(-1)) / 2  # simcc split ratio 2 -> input px
        dy = np.abs(ry.argmax(-1) - gy.argmax(-1)) / 2
        return {"keypoints": int(dx.size), "kp_shift_px_max": float(max(dx.max(), dy.max())),
                "kp_changed": int(((dx > 0) | (dy > 0)).sum())}
    return {}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--video", type=Path, required=True)
    ap.add_argument("--out", type=Path, default=ROOT / "android/models")
    ap.add_argument("--only", nargs="*")
    a = ap.parse_args()
    import torch
    import litert_torch
    from litert_torch.generative.quantize import quant_recipes

    a.out.mkdir(parents=True, exist_ok=True)
    tmp = Path(tempfile.mkdtemp())
    torch.manual_seed(0)

    # real inputs
    tn_in = tracknet_inputs(a.video, tracknet_module())
    frames = read_frames(a.video, 600, 3, 300)
    det_in = [np.ascontiguousarray(letterbox(f).transpose(2, 0, 1)[None].astype(np.float32)) for f in frames]

    models = {}
    models["tracknet"] = (lambda: tracknet_module(), [tn_in], ["heatmaps"])
    models["yolox"] = (lambda: onnx_module(YOLOX_ONNX, 1, tmp / "yolox_m_coco_spp5.onnx"), det_in, ["boxes", "scores"],
                       tmp / "yolox_m_coco_spp5.onnx")
    report = {"video": str(a.video), "torch": torch.__version__, "litert_torch": getattr(litert_torch, "__version__", "?"), "models": {}}

    def one(name, build, inputs_list, out_names, onnx_src=None):
        rec = report["models"].setdefault(name, {})
        try:
            t = time.perf_counter()
            net = build()
            with torch.no_grad():
                refs = [[o.numpy() for o in (lambda r: r if isinstance(r, tuple) else (r,))(net(torch.from_numpy(x)))] for x in inputs_list]
            sample = (torch.from_numpy(inputs_list[0]),)
            # ONNX
            onnx_path = a.out / f"{name}.onnx"
            try:
                if onnx_src is not None:  # the ONNX the app's Core ML model is converted from, batch pinned, SPP chained
                    import shutil
                    shutil.copy(onnx_src, onnx_path)
                else:
                  torch.onnx.export(net, sample, str(onnx_path), input_names=["input"], output_names=out_names,
                                    opset_version=18, dynamo=False)
                import onnxruntime as ort
                s = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
                got = [s.run(None, {"input": x}) for x in inputs_list]
                rec["onnx"] = {"file": onnx_path.name, "MB": round(onnx_path.stat().st_size / 2**20, 1),
                               "diff": [diffs(r, g) for r, g in zip(refs, got)]}
            except Exception as e:
                rec["onnx"] = {"error": f"{type(e).__name__}: {e}"[:600]}
            for prec in ("fp32", "fp16"):
                path = a.out / f"{name}_{prec}.tflite"
                try:
                    t0 = time.perf_counter()
                    kw = {"quant_config": quant_recipes.full_fp16_recipe()} if prec == "fp16" else {}
                    edge = litert_torch.convert(net, sample, **kw)
                    edge.export(str(path))
                    conv_s = time.perf_counter() - t0
                    outs, ms, ops = [], None, None
                    for x in inputs_list:
                        o, ms, ops = run_tflite(path, [x], runs=3)
                        outs.append(o)
                    outs = [match_outputs(r, o) for r, o in zip(refs, outs)]
                    rec[prec] = {"file": path.name, "MB": round(path.stat().st_size / 2**20, 1), "convert_s": round(conv_s, 1),
                                 "mac_cpu_ms_4threads": round(ms, 1), "ops": ops,
                                 "diff": [diffs(r, g) for r, g in zip(refs, outs)],
                                 "task": [task_metrics(name, r, g) for r, g in zip(refs, outs)]}
                except Exception as e:
                    rec[prec] = {"error": f"{type(e).__name__}: {e}"[:1500], "trace": traceback.format_exc()[-1500:]}
                print(name, prec, json.dumps({k: v for k, v in rec[prec].items() if k not in ("ops", "trace")})[:800], flush=True)
            rec["total_s"] = round(time.perf_counter() - t, 1)
            return refs
        except Exception as e:
            rec["error"] = f"{type(e).__name__}: {e}"[:1500]
            rec["trace"] = traceback.format_exc()[-2000:]
            print(name, "FAILED", rec["error"], flush=True)
            return None

    todo = a.only or ["tracknet", "yolox", "rtmpose_b1", "rtmpose_b4"]
    det_refs = None
    for name in ("tracknet", "yolox"):
        if name in todo or "rtmpose_b1" in todo or "rtmpose_b4" in todo and name == "yolox":
            if name not in todo and name != "yolox":
                continue
            r = one(name, *models[name])
            if name == "yolox":
                det_refs = r
    # person crops from the PyTorch detector's boxes, frame by frame
    if any(n.startswith("rtmpose") for n in todo):
        crops = []
        for i, f in enumerate(frames):
            if det_refs is None:
                break
            boxes, scores = det_refs[i]
            keep = np.argsort(-scores[0, :, 0])[:200]
            keep = keep[scores[0, keep, 0] > 0.3]
            r = min(640 / f.shape[0], 640 / f.shape[1])
            chosen = []
            for k in keep:  # greedy NMS-ish: skip boxes overlapping a chosen one
                b = boxes[0, k] / r
                if all(max(0, min(b[2], c[2]) - max(b[0], c[0])) * max(0, min(b[3], c[3]) - max(b[1], c[1])) <
                       0.5 * (b[2] - b[0]) * (b[3] - b[1]) for c in chosen):
                    chosen.append(b)
                if len(chosen) == 4:
                    break
            if len(chosen) == 4:
                crops.append(pose_crops(f, np.array(chosen)))
        if not crops:
            print("no 4-person frames, using random crops")
            crops = [np.random.default_rng(0).normal(size=(4, 3, 256, 192)).astype(np.float32)]
        if "rtmpose_b1" in todo:
            one("rtmpose_b1", lambda: onnx_module(RTMPOSE_ONNX, 1, tmp / "rtmpose_b1.onnx"),
                [c[i:i + 1].copy() for c in crops for i in range(4)][:6], ["simcc_x", "simcc_y"], tmp / "rtmpose_b1.onnx")
        if "rtmpose_b4" in todo:
            one("rtmpose_b4", lambda: onnx_module(RTMPOSE_ONNX, 4, tmp / "rtmpose_b4.onnx"), crops, ["simcc_x", "simcc_y"], tmp / "rtmpose_b4.onnx")
    (a.out / "convert_report.json").write_text(json.dumps(report, indent=1, ensure_ascii=False))
    print("report:", a.out / "convert_report.json")


if __name__ == "__main__":
    main()
