"""The Android app's model set in one folder, as ModelDownload expects it (and as adb-pushed for development):

  tracknet_fp16.tflite, yolox_fp16.tflite, rtmpose_b1_fp16.tflite, rtmpose_b4_fp16.tflite   (convert_models.py)
  bst_cg_ap_fp32.tflite                                                                    (convert_bst.py)
  trees/hit_classifier.json, trees/hit_side_model.json   (the same tree models as the iPhone's current release)
  version.txt, manifest.json  {"version", "files": [{"path", "size", "sha256"}]}

Publishing it (the server's /models/manifest?platform=android and /models/files/...) is a separate step that needs
the owner's OK; this only lays the folder out.

usage: python3 scripts/android/make_model_set.py --models android/models --trees <folder with the two json> --out <dir>
"""
import argparse
import hashlib
import json
import shutil
import sys
import time
from pathlib import Path

NAMES = ["tracknet_fp16.tflite", "yolox_fp16.tflite", "rtmpose_b1_fp16.tflite", "rtmpose_b4_fp16.tflite", "bst_cg_ap_fp32.tflite"]
TREES = ["hit_classifier.json", "hit_side_model.json"]


def sha(p: Path) -> str:
    h = hashlib.sha256()
    with p.open("rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", type=Path, required=True)
    ap.add_argument("--trees", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--version", default=None)
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    files = [(a.models / n, n) for n in NAMES] + [(a.trees / n, f"trees/{n}") for n in TREES]
    for src, rel in files:
        if not src.exists():
            print(f"missing {src}", file=sys.stderr)
            return 1
        (a.out / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, a.out / rel)
    entries = [{"path": rel, "size": (a.out / rel).stat().st_size, "sha256": sha(a.out / rel)} for _, rel in files]
    digest = hashlib.sha256("".join(e["sha256"] for e in entries).encode()).hexdigest()[:8]
    version = a.version or "android-" + time.strftime("%Y%m%d") + "-" + digest
    (a.out / "manifest.json").write_text(json.dumps({"version": version, "platform": "android", "files": entries}, indent=1))
    (a.out / "version.txt").write_text(version + "\n")
    print(version, sum(e["size"] for e in entries) // 1_000_000, "MB")
    return 0


if __name__ == "__main__":
    sys.exit(main())
