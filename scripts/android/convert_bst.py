"""The BST stroke-type model (bst_CG_AP_JnB_bone, MIT) for the Android app: PyTorch -> LiteRT (.tflite, float32),
the same model and inputs as the iPhone's Core ML version (scripts/export_bst_coreml.py), checked against PyTorch.

inputs pose (1, 30, 2, 72), shuttle (1, 30, 2), pos (1, 30, 2, 2) float32, length (1,) int32
-> probs (1, 35): the softmax of the 35 unmerged classes (strokes.bst_probs).

usage: .venv-android/bin/python scripts/android/convert_bst.py [--out android/models/bst_cg_ap_fp32.tflite]
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", type=Path, default=ROOT / "android/models/bst_cg_ap_fp32.tflite")
    ap.add_argument("--samples", type=int, default=64)
    a = ap.parse_args()
    import litert_torch
    import torch
    from ai_edge_litert.interpreter import Interpreter
    from badminton import bst
    from badminton import strokes as ST

    model = bst.load_model(str(ST.DEFAULT_WEIGHTS), n_class=ST.N_CLASSES_FULL)

    class WithSoftmax(torch.nn.Module):
        def __init__(self, m):
            super().__init__()
            self.m = m

        def forward(self, pose, shuttle, pos, length):
            return self.m(pose, shuttle, pos, length).softmax(-1)

    wrapped = WithSoftmax(model).eval()
    T = bst.SEQ_LEN
    ex = (torch.zeros(1, T, 2, 72), torch.zeros(1, T, 2), torch.zeros(1, T, 2, 2), torch.tensor([T], dtype=torch.int32))
    edge = litert_torch.convert(wrapped, ex)
    a.out.parent.mkdir(parents=True, exist_ok=True)
    edge.export(str(a.out))
    print("saved", a.out)

    it = Interpreter(str(a.out))
    run = it.get_signature_runner()
    names = list(it.get_signature_list()["serving_default"]["inputs"])
    rng = np.random.default_rng(0)
    worst = 0.0
    for k in range(a.samples + T):
        n = k + 1 if k < T else int(rng.integers(1, T + 1))
        pose = rng.normal(0, 0.5, (1, T, 2, 72)).astype(np.float32)
        sh = rng.uniform(0, 1, (1, T, 2)).astype(np.float32)
        pos = rng.uniform(0, 1, (1, T, 2, 2)).astype(np.float32)
        pose[:, n:] = 0; sh[:, n:] = 0; pos[:, n:] = 0
        ln = np.array([n], np.int32)
        with torch.no_grad():
            ref = wrapped(torch.from_numpy(pose), torch.from_numpy(sh), torch.from_numpy(pos), torch.from_numpy(ln)).numpy()
        got = list(run(**dict(zip(names, [pose, sh, pos, ln]))).values())[0]
        worst = max(worst, float(np.abs(ref - got).max()))
    print(f"inputs {names}; largest difference to PyTorch over {a.samples + T} clips: {worst:.2e}")
    return 0 if worst < 1e-3 else 1


if __name__ == "__main__":
    sys.exit(main())
