"""Convert the BST stroke-type model (bst.py, the released bst_CG_AP_JnB_bone weights, MIT) to Core ML
for the iPhone app, and check it against PyTorch.

    python scripts/export_bst_coreml.py [--weights ~/codebase/third_party/BST_weights/weight/bst_CG_AP_JnB_bone.pt]
        [-o ~/.cache/badminton/bst_cg_ap_jnb_bone_fp32.mlpackage] [--check outputs/hits/x.strokes.clips.npz]

The Core ML model takes one clip (batch 1), the arrays strokes.Clip holds (Strokes.Clip in AnalysisKit):
pose (1, 30, 2, 72), shuttle (1, 30, 2), pos (1, 30, 2, 2), all float32, and length (1,) int32,
and gives "probs" (1, 35): the softmax of the 35 unmerged classes, as strokes.bst_probs computes it.
Kept in float32 (the model is small: ~1 ms a clip on the CPU), so the probabilities match PyTorch to ~1e-5.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from badminton import bst  # noqa: E402
from badminton import strokes as ST  # noqa: E402


def _allow_one_element_casts() -> None:
    """coremltools 9.0 with recent torch: the traced shape arithmetic (b * n, ...) folds to constants of
    shape (1,), and its int()/bool() conversion calls int(array) on them, which numpy refuses.
    Take the single element instead; nothing else changes."""
    from coremltools.converters.mil.frontend.torch import ops

    orig = ops._cast

    def cast(context, node, dtype, dtype_name):
        x = ops._get_inputs(context, node, expected=1)[0]
        if x.can_be_folded_to_const() and isinstance(x.val, np.ndarray) and x.val.size == 1:
            context.add(ops.mb.const(val=dtype(x.val.reshape(-1)[0]), name=node.name), node.name)
            return
        orig(context, node, dtype, dtype_name)

    ops._cast = cast


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--weights", default=str(ST.DEFAULT_WEIGHTS))
    ap.add_argument("-o", "--output", default=str(Path.home() / ".cache/badminton/bst_cg_ap_jnb_bone_fp32.mlpackage"))
    ap.add_argument("--samples", type=int, default=64, help="random clips to compare (plus every length 1..30)")
    a = ap.parse_args()

    import coremltools as ct
    import torch

    _allow_one_element_casts()
    model =bst.load_model(a.weights, n_class=ST.N_CLASSES_FULL)

    class WithSoftmax(torch.nn.Module):
        def __init__(self, m):
            super().__init__()
            self.m = m

        def forward(self, pose, shuttle, pos, length):
            return self.m(pose, shuttle, pos, length).softmax(-1)

    wrapped = WithSoftmax(model).eval()
    T = bst.SEQ_LEN
    ex = (torch.zeros(1, T, 2, 72), torch.zeros(1, T, 2), torch.zeros(1, T, 2, 2), torch.tensor([T], dtype=torch.int32))
    with torch.no_grad():
        traced = torch.jit.trace(wrapped, ex)
    ml = ct.convert(
        traced,
        inputs=[ct.TensorType("pose", shape=(1, T, 2, 72), dtype=np.float32),
                ct.TensorType("shuttle", shape=(1, T, 2), dtype=np.float32),
                ct.TensorType("pos", shape=(1, T, 2, 2), dtype=np.float32),
                ct.TensorType("length", shape=(1,), dtype=np.int32)],
        outputs=[ct.TensorType("probs")],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT32,
        minimum_deployment_target=ct.target.iOS17,
    )
    ml.short_description = "BST-CG-AP (bst_CG_AP_JnB_bone, ShuttleSet, MIT): stroke type probabilities, 35 classes"
    out = Path(a.output).expanduser()
    out.parent.mkdir(parents=True, exist_ok=True)
    ml.save(str(out))
    print(f"saved {out}")

    # check: random clips of every length, PyTorch vs Core ML (CPU, float32)
    check = ct.models.MLModel(str(out), compute_units=ct.ComputeUnit.CPU_ONLY)
    rng = np.random.default_rng(0)
    worst = 0.0
    for k in range(a.samples + T):
        n = k + 1 if k < T else int(rng.integers(1, T + 1))
        pose = rng.normal(0, 0.5, (1, T, 2, 72)).astype(np.float32)
        sh = rng.uniform(0, 1, (1, T, 2)).astype(np.float32)
        pos = rng.uniform(0, 1, (1, T, 2, 2)).astype(np.float32)
        pose[:, n:] = 0
        sh[:, n:] = 0
        pos[:, n:] = 0
        with torch.no_grad():
            ref = wrapped(torch.from_numpy(pose), torch.from_numpy(sh), torch.from_numpy(pos),
                          torch.tensor([n], dtype=torch.int32)).numpy()
        got = check.predict({"pose": pose, "shuttle": sh, "pos": pos, "length": np.array([n], np.int32)})["probs"]
        worst = max(worst, float(np.abs(ref - got).max()))
    print(f"largest difference to PyTorch over {a.samples + T} clips: {worst:.2e}")
    if worst > 1e-3:
        print("too large", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
