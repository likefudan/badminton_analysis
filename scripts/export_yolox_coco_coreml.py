"""COCO-only YOLOX-m person detector -> ONNX and Core ML with the same interface as the rtmlib one.

Source: Megvii's official YOLOX release (Apache-2.0, trained on COCO 2017 only)
  https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_m.onnx
  sha256 21ff6cfdeb53b013bac2249599e55f00bff3cfdfdab37ed7a4620818c1d15b3f
Licence: Apache-2.0 (https://github.com/Megvii-BaseDetection/YOLOX/blob/main/LICENSE).
It replaces rtmlib's yolox_m_8xb8-300e_humanart, whose Human-Art training data is
non-commercial (see NOTICE).

Megvii's ONNX stops before decoding: one output (1, 8400, 85) = grid offsets, log sizes,
sigmoid objectness and 80 sigmoid class scores. This script appends the decoding so the
graph ends exactly like rtmlib's YOLOX cut before NMS (src/badminton/detector.py):

  input  "input"  (1, 3, 640, 640) BGR 0..255, letterboxed with 114 (rtmlib's preprocessing)
  boxes  (1, 8400, 4)  x0, y0, x1, y1 in model-input pixels
  scores (1, 8400, 80) objectness x class score (column 0 = person)

Two rewrites keep every layer on the Neural Engine, with the same maths: Focus becomes a 6x6
stride-2 conv (focus_to_conv here) and SPP's 9x9 / 13x13 max pools become 5x5 pools in a row
(coreml_native.chain_spp_pools, used for every model the Mac converts). On an M5 the Neural
Engine went from 32 to 8 ms per frame.

It then converts it to Core ML fp16 the way coreml_native does, so iOS (PersonModels.swift) and
the Mac's coremlnative backend take it unchanged. Outputs, in the badminton cache:

  yolox_m_coco.onnx                         (use with --det-model coco)
  yolox_m_coco_det_fp16_<sha1>.mlpackage    (what scripts/publish_app_models.py publishes)

usage: python scripts/export_yolox_coco_coreml.py [--src yolox_m.onnx]
"""
from __future__ import annotations

import argparse
import hashlib
import sys
import urllib.request
from pathlib import Path

import numpy as np

URL = "https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_m.onnx"
SHA256 = "21ff6cfdeb53b013bac2249599e55f00bff3cfdfdab37ed7a4620818c1d15b3f"
STRIDES = (8, 16, 32)
SIZE = (640, 640)

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
from badminton.coreml_native import CACHE_DIR, load  # noqa: E402


def fetch(src: Path | None) -> Path:
    path = src or CACHE_DIR / "megvii_yolox_m.onnx"
    if not path.exists():
        print(f"下载 {URL}")
        path.parent.mkdir(parents=True, exist_ok=True)
        urllib.request.urlretrieve(URL, path)
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"{path} 的 sha256 不对：{digest}")
    return path


def focus_to_conv(g) -> None:
    """YOLOX's Focus (four stride-2 slices of the image, concatenated, then a 3x3 conv) -> one
    6x6 stride-2 conv on the image with the same weights rearranged (YOLOv5 did the same in v6.0).
    The same sums in another order: outputs agree to fp32 rounding (max 2e-3 px on a real frame)."""
    from onnx import helper, numpy_helper

    init = {i.name: i for i in g.initializer}
    def const(name):
        return int(numpy_helper.to_array(init[name]).reshape(-1)[0])

    made = {o: n for n in g.node for o in n.output}
    cat = next(n for n in g.node if n.op_type == "Concat" and len(n.input) == 4)
    offsets = []  # (row, column) offset of each concatenated block
    for x in cat.input:
        off = {}
        while x != "input":
            sl = made[x]
            if sl.op_type != "Slice" or const(sl.input[4]) != 2:
                raise SystemExit(f"Focus 不是预期的样子：{sl.op_type} {sl.name}")
            off[const(sl.input[3])] = const(sl.input[1])
            x = sl.input[0]
        offsets.append((off[2], off[3]))
    conv = next(n for n in g.node if n.op_type == "Conv" and n.input[0] == cat.output[0])
    w = numpy_helper.to_array(init[conv.input[1]])  # (out, 12, 3, 3), stride 1, pad 1
    k = np.zeros((w.shape[0], 3, 6, 6), w.dtype)
    for b, (dh, dw) in enumerate(offsets):
        for kh in range(3):
            for kw in range(3):
                k[:, :, 2 * kh + dh, 2 * kw + dw] = w[:, 3 * b:3 * b + 3, kh, kw]
    g.initializer.append(numpy_helper.from_array(k, "focus_conv_w"))
    stem = helper.make_node("Conv", ["input", "focus_conv_w", conv.input[2]], [conv.output[0]], name="focus_conv",
                            kernel_shape=[6, 6], strides=[2, 2], pads=[2, 2, 2, 2])
    dead = {id(conv), id(cat)}
    todo = list(cat.input)
    while todo:
        n = made[todo.pop()]
        if id(n) not in dead:
            dead.add(id(n))
            todo += [i for i in n.input[:1] if i != "input"]
    keep = [n for n in g.node if id(n) not in dead]
    del g.node[:]
    g.node.extend([stem] + keep)


def decoded(src: Path, dst: Path) -> None:
    import onnx
    from onnx import TensorProto, helper, numpy_helper

    m = onnx.load(str(src))
    g = m.graph
    old_in = g.input[0].name
    for n in g.node:
        n.input[:] = ["input" if i == old_in else i for i in n.input]
    g.input[0].name = "input"
    focus_to_conv(g)
    raw = g.output[0].name
    grids, strides = [], []
    for s in STRIDES:
        h, w = SIZE[0] // s, SIZE[1] // s
        xv, yv = np.meshgrid(np.arange(w), np.arange(h))
        grids.append(np.stack((xv, yv), 2).reshape(-1, 2))
        strides.append(np.full((h * w, 1), s))
    grid = np.concatenate(grids)[None].astype(np.float32)
    stride = np.concatenate(strides)[None].astype(np.float32)
    c = lambda name, v: g.initializer.append(numpy_helper.from_array(np.asarray(v), name))
    c("dec_grid", grid); c("dec_stride", stride); c("dec_half", np.float32(0.5))
    for name, a, b in (("xy", 0, 2), ("wh", 2, 4), ("obj", 4, 5), ("cls", 5, 85)):
        c(f"dec_{name}_start", np.array([a], np.int64)); c(f"dec_{name}_end", np.array([b], np.int64))
    c("dec_axis", np.array([2], np.int64))
    N = helper.make_node
    g.node.extend([
        *[N("Slice", [raw, f"dec_{k}_start", f"dec_{k}_end", "dec_axis"], [f"dec_{k}"]) for k in ("xy", "wh", "obj", "cls")],
        N("Add", ["dec_xy", "dec_grid"], ["dec_xy_g"]), N("Mul", ["dec_xy_g", "dec_stride"], ["dec_c"]),
        N("Exp", ["dec_wh"], ["dec_wh_e"]), N("Mul", ["dec_wh_e", "dec_stride"], ["dec_wh_s"]),
        N("Mul", ["dec_wh_s", "dec_half"], ["dec_hw"]),
        N("Sub", ["dec_c", "dec_hw"], ["dec_p0"]), N("Add", ["dec_c", "dec_hw"], ["dec_p1"]),
        N("Concat", ["dec_p0", "dec_p1"], ["boxes"], axis=2),
        N("Mul", ["dec_obj", "dec_cls"], ["scores"]),
    ])
    del g.output[:]
    g.output.extend([helper.make_tensor_value_info("boxes", TensorProto.FLOAT, [1, 8400, 4]),
                     helper.make_tensor_value_info("scores", TensorProto.FLOAT, [1, 8400, 80])])
    onnx.checker.check_model(m)
    onnx.save(m, str(dst))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", type=Path, help="已下载的 Megvii yolox_m.onnx（不给就下载）")
    a = ap.parse_args()
    onnx_out = CACHE_DIR / "yolox_m_coco.onnx"
    decoded(fetch(a.src), onnx_out)
    print(f"ONNX：{onnx_out}")
    model = load(str(onnx_out), "det_fp16", SIZE, 1, ["boxes", "scores"])
    spec = model.get_spec().description
    print("Core ML：", [(o.name, list(o.type.multiArrayType.shape)) for o in spec.output])


if __name__ == "__main__":
    main()
