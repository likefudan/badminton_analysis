"""Native Core ML backend (device "coremlnative"), optional extra `[coreml]`.

ONNX Runtime's Core ML provider hands Core ML an fp32 model. That runs on the
GPU in fp32 and can never use the Neural Engine. Converting the same weights
to a native fp16 Core ML model with coremltools roughly halves the GPU time
(yolox-m 640x640: 22 -> 11 ms on an M5).

On first use each ONNX model is converted and cached under
~/.cache/badminton/ (ONNX -> PyTorch via onnx2torch -> coremltools, fp16).
Later runs only need coremltools. The detector is the graph cut before NMS
(see detector.py); the pose model is converted for fixed batches of 1, 2
and 4 people so that every player in a frame goes through one call (M5,
rtmpose-m: 2.0 / 2.7 / 4.0 ms per call).

coremltools has no ONNX front end any more, hence the PyTorch detour; torch
and onnx2torch are needed only for the one-off conversion.
"""

from __future__ import annotations

import hashlib
import os
import shutil
import tempfile
from pathlib import Path

import numpy as np

CACHE_DIR = Path(os.environ.get("BADMINTON_CACHE", Path.home() / ".cache" / "badminton"))
POSE_BATCHES = (1, 2, 4)  # one model per size; the smallest that fits is used (4 = doubles)
COMPUTE_UNITS = "CPU_AND_GPU"  # measured fastest on M5 before the rewrites below; the phone uses the Neural Engine
# Graph rewrites applied before conversion (_prepare_onnx), part of every cached model's name so that
# changing them converts again. Both keep the maths the same; they only keep every layer on the Neural
# Engine (docs/model_releases.md).
REWRITES = "spp5-wideconv2"
WIDE_CONV = 16384  # kernel_h * kernel_w * input channels above which Core ML ran a conv on the CPU


def available() -> bool:
    try:
        import coremltools  # noqa: F401
    except ImportError:
        return False
    return True


def can_convert() -> bool:
    try:
        import onnx2torch  # noqa: F401
        import torch  # noqa: F401
    except ImportError:
        return False
    return available()


def _cache_path(onnx_path: str, tag: str) -> Path:
    digest = hashlib.sha1(Path(onnx_path).read_bytes() + REWRITES.encode()).hexdigest()[:10]
    return CACHE_DIR / f"{Path(onnx_path).stem}_{tag}_{digest}.mlpackage"


def chain_spp_pools(graph) -> int:
    """SPP's parallel max pools (5, 9, 13, stride 1, "same" padding) -> 5x5 pools in a row.

    A 9x9 max pool is two 5x5 ones in a row and a 13x13 three (SPPF), exactly, padding included.
    Core ML puts 9x9 and 13x13 pools on the CPU, which cuts the model into Neural Engine ->
    CPU -> Neural Engine and made YOLOX-m four times slower there (M5: 32 -> 8 ms). Returns
    how many pools were changed."""
    def attr(n, name):
        return next((a for a in n.attribute if a.name == name), None)

    pools: dict[str, dict[int, object]] = {}
    for n in graph.node:
        if n.op_type != "MaxPool":
            continue
        k, p, s, c = (attr(n, x) for x in ("kernel_shape", "pads", "strides", "ceil_mode"))
        ks = list(k.ints) if k else []
        if len(ks) == 2 and ks[0] == ks[1] and ks[0] % 4 == 1 and (not s or set(s.ints) == {1}) \
                and p and set(p.ints) == {ks[0] // 2} and not (c and c.i):
            pools.setdefault(n.input[0], {})[ks[0]] = n
    changed = 0
    for siblings in pools.values():
        for k in sorted(siblings):
            smaller = siblings.get(k - 4)
            if k <= 5 or smaller is None:  # no smaller sibling to build on: not the SPP pattern
                continue
            n = siblings[k]
            n.input[0] = smaller.output[0]
            attr(n, "kernel_shape").ints[:] = [5, 5]
            attr(n, "pads").ints[:] = [2, 2, 2, 2]
            changed += 1
    if changed:  # a pool may now read one listed after it: put the nodes back in order
        done = {i.name for i in graph.input} | {i.name for i in graph.initializer} | {""}
        todo, ordered = list(graph.node), []
        while todo:
            ready = [n for n in todo if all(i in done for i in n.input)]
            if not ready:
                raise ValueError("graph has a cycle after chaining SPP pools")
            for n in ready:
                ordered.append(n)
                done.update(n.output)
            ready_ids = {id(n) for n in ready}
            todo = [n for n in todo if id(n) not in ready_ids]
        nodes = [type(n)() for n in ordered]
        for dst, src in zip(nodes, ordered):
            dst.CopyFrom(src)
        del graph.node[:]
        graph.node.extend(nodes)
    return changed


def split_wide_convs(graph, limit: int = WIDE_CONV) -> int:
    """Split a conv whose kernel_h * kernel_w * input channels is above `limit` into convs over
    parts of the input channels, summed: the same maths in another order.

    RTMPose-m's last layer (7x7, 768 -> 17) ran on the CPU in the batch 2 and 4 models
    (Neural Engine -> CPU -> Neural Engine); two 7x7 convs over 384 channels each stay on the
    Neural Engine (M5, batch 4: 7.9 -> 1.7 ms with the SPP change). Returns how many were split."""
    import numpy as np
    from onnx import helper, numpy_helper

    init = {i.name: i for i in graph.initializer}
    out, changed = [], 0
    for n in graph.node:
        attrs = {a.name: helper.get_attribute_value(a) for a in n.attribute}
        w = init.get(n.input[1]) if n.op_type == "Conv" and len(n.input) > 1 else None
        if w is None or attrs.get("group", 1) != 1:
            out.append(n)
            continue
        W = numpy_helper.to_array(w)
        size = int(np.prod(W.shape[1:]))
        parts = -(-size // limit)
        if parts < 2 or W.shape[1] % parts:
            out.append(n)
            continue
        c = W.shape[1] // parts
        base = n.name or n.output[0]
        xs = [f"{base}_in{k}" for k in range(parts)]
        out.append(helper.make_node("Split", [n.input[0]], xs, name=f"{base}_split", axis=1, split=[c] * parts))
        ys = []
        for k in range(parts):
            wk = f"{w.name}_part{k}"
            graph.initializer.append(numpy_helper.from_array(np.ascontiguousarray(W[:, k * c:(k + 1) * c]), wk))
            ins = [xs[k], wk] + (list(n.input[2:3]) if k == 0 else [])
            ys.append(f"{base}_out{k}")
            out.append(helper.make_node("Conv", ins, [ys[-1]], name=f"{base}_conv{k}", **attrs))
        acc = ys[0]
        for k in range(1, parts):
            o = n.output[0] if k == parts - 1 else f"{base}_sum{k}"
            out.append(helper.make_node("Add", [acc, ys[k]], [o], name=f"{base}_add{k}"))
            acc = o
        changed += 1
    if changed:
        del graph.node[:]
        graph.node.extend(out)
    return changed


def _prepare_onnx(src: str, dst: str, batch: int) -> None:
    """Pin the batch dimension, fold constants (ONNX Runtime basic optimisation),
    tidy Clip nodes so onnx2torch can read the graph, then keep every layer on the Neural
    Engine (chain_spp_pools, split_wide_convs)."""
    import onnx
    import onnxruntime as ort

    opts = ort.SessionOptions()
    opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC
    opts.optimized_model_filepath = dst
    for name in ("batch",):
        opts.add_free_dimension_override_by_name(name, batch)
    ort.InferenceSession(src, opts, providers=["CPUExecutionProvider"])
    m = onnx.load(dst)
    for inp in m.graph.input:
        d = inp.type.tensor_type.shape.dim[0]
        d.ClearField("dim_param")
        d.dim_value = batch
    for n in m.graph.node:
        if n.op_type == "Clip":  # onnx2torch rejects an empty trailing "max" input
            while n.input and n.input[-1] == "":
                n.input.pop()
    chain_spp_pools(m.graph)
    split_wide_convs(m.graph)
    onnx.save(m, dst)


def convert(onnx_path: str, out: Path, input_hw: tuple[int, int], batch: int, output_names: list[str]) -> Path:
    import coremltools as ct
    import onnx
    import torch
    from onnx2torch import convert as to_torch

    with tempfile.TemporaryDirectory() as tmp:
        prepared = os.path.join(tmp, "model.onnx")
        _prepare_onnx(onnx_path, prepared, batch)
        net = to_torch(onnx.load(prepared)).eval()
        x = torch.zeros(batch, 3, *input_hw)
        with torch.no_grad():
            traced = torch.jit.trace(net, x)
        ml = ct.convert(
            traced,
            inputs=[ct.TensorType(name="input", shape=x.shape)],
            outputs=[ct.TensorType(name=n) for n in output_names],
            compute_precision=ct.precision.FLOAT16,
            minimum_deployment_target=ct.target.macOS13,
        )
        out.parent.mkdir(parents=True, exist_ok=True)
        staging = Path(tmp) / out.name
        ml.save(str(staging))
        if out.exists():
            shutil.rmtree(out)
        shutil.move(str(staging), out)
    return out


def load(onnx_path: str, tag: str, input_hw, batch: int, output_names: list[str]):
    import coremltools as ct

    path = _cache_path(onnx_path, tag)
    if not path.exists():
        if not can_convert():
            raise RuntimeError("第一次使用 coremlnative 需要转换模型：pip install -e \".[coreml]\"")
        print(f"转换成 Core ML 模型（只在第一次）：{path.name}")
        convert(onnx_path, path, input_hw, batch, output_names)
    return ct.models.MLModel(str(path), compute_units=getattr(ct.ComputeUnit, COMPUTE_UNITS))


class _Session:
    """Just enough of an onnxruntime session for reporting."""

    def __init__(self, label: str) -> None:
        self.label = label

    def get_providers(self) -> list[str]:
        return [self.label]


class NativeDetector:
    """YOLOX without NMS on native Core ML; same interface as detector.NoNmsDetector."""

    def __init__(self, yolox, nonms_path: str, score_thr: float) -> None:
        h, w = yolox.model_input_size
        self.yolox = yolox
        self.onnx_model = nonms_path
        self.model_input_size = yolox.model_input_size
        self.score_thr = score_thr
        self.model = load(nonms_path, "det_fp16", (h, w), 1, ["boxes", "scores"])
        self.session = _Session(f"CoreML native ({COMPUTE_UNITS}, fp16)")

    def preprocess(self, img):
        return self.yolox.preprocess(img)

    def inference(self, img):
        x = np.ascontiguousarray(img.transpose(2, 0, 1)[None], dtype=np.float32)
        out = self.model.predict({"input": x})
        return out["boxes"], out["scores"]

    def postprocess(self, outputs, ratio):
        from .detector import person_boxes

        boxes, scores = outputs
        return person_boxes(boxes[0], scores[0][:, 0], ratio, self.score_thr)

    def __call__(self, img):
        x, ratio = self.preprocess(img)
        return self.postprocess(self.inference(x), ratio)


class NativePose:
    """RTMPose on native Core ML; all people of a frame in one call (up to 4)."""

    def __init__(self, rtmpose) -> None:
        self.rtmpose = rtmpose
        self.onnx_model = rtmpose.onnx_model
        self.model_input_size = rtmpose.model_input_size
        self._models: dict = {}
        self.model = self._model(2)  # the common case (singles); others load on first need
        self.session = _Session(f"CoreML native ({COMPUTE_UNITS}, fp16)")

    def _model(self, batch: int):
        if batch not in self._models:
            w, h = self.model_input_size
            self._models[batch] = load(self.onnx_model, f"pose_fp16_b{batch}", (h, w), batch,
                                       ["simcc_x", "simcc_y"])
        return self._models[batch]

    def preprocess(self, image, bbox):
        return self.rtmpose.preprocess(image, bbox)

    def inference(self, imgs: np.ndarray):
        """imgs: (n, H, W, 3) preprocessed crops -> (simcc_x, simcc_y) for those n."""
        n = len(imgs)
        xs, ys = [], []
        biggest = POSE_BATCHES[-1]
        for i in range(0, n, biggest):
            chunk = imgs[i:i + biggest]
            batch = next(b for b in POSE_BATCHES if b >= len(chunk))
            x = np.zeros((batch, 3, *chunk.shape[1:3]), np.float32)
            x[:len(chunk)] = chunk.transpose(0, 3, 1, 2)
            out = self._model(batch).predict({"input": x})
            xs.append(out["simcc_x"][:len(chunk)])
            ys.append(out["simcc_y"][:len(chunk)])
        return np.concatenate(xs), np.concatenate(ys)

    def postprocess(self, outputs, center, scale):
        return self.rtmpose.postprocess(outputs, center, scale)

    def __call__(self, image: np.ndarray, bboxes: list):
        if len(bboxes) == 0:
            bboxes = [[0, 0, image.shape[1], image.shape[0]]]
        prepped = [self.preprocess(image, b) for b in bboxes]
        sx, sy = self.inference(np.stack([p[0] for p in prepped]))
        kpts, scores = [], []
        for i, (_, center, scale) in enumerate(prepped):
            k, s = self.postprocess([sx[i:i + 1], sy[i:i + 1]], center, scale)
            kpts.append(k)
            scores.append(s)
        return np.concatenate(kpts), np.concatenate(scores)
