"""Reference outputs for the Android app's model runners (Native "modelCheck"), from the Mac.

  people    frames of the video, BGR, through badminton.pose.PoseEstimator on onnxruntime CPU
            (COCO YOLOX-m cut before NMS + RTMPose-m, float32): boxes, keypoints, scores per frame
  tracknet  two 8-frame windows (+ median background) as 512x288 RGB pictures and the fine-tuned
            TrackNet's PyTorch heatmaps for them

Writes <out>/manifest.json, frame_<n>.bgr, tracknet_pictures.u8, tracknet_heatmaps.f16 (push the folder to
the app's files, see android/README.md).

usage: ../badminton_analysis/.venv/bin/python scripts/android/make_model_fixture.py --video clip.mov --out <dir>
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(Path(__file__).resolve().parent))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--video", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--frames", default="300,900,1500,2100")
    a = ap.parse_args()
    import cv2
    import torch
    from badminton.pose import PoseEstimator
    from convert_models import read_frames, tracknet_inputs, tracknet_module

    a.out.mkdir(parents=True, exist_ok=True)
    est = PoseEstimator(mode="balanced", device="cpu", det_model="coco", cut_nms=True)
    people = []
    for n in [int(x) for x in a.frames.split(",")]:
        fr = read_frames(a.video, n, 1)[0]
        (a.out / f"frame_{n}.bgr").write_bytes(np.ascontiguousarray(fr).tobytes())
        r = est(fr)
        people.append({"file": f"frame_{n}.bgr", "width": fr.shape[1], "height": fr.shape[0],
                       "boxes": np.asarray(r.bboxes).tolist(), "keypoints": np.asarray(r.keypoints).tolist(),
                       "scores": np.asarray(r.scores).tolist()})
        print(f"frame {n}: {len(r)} people", flush=True)

    net = tracknet_module()
    x = tracknet_inputs(a.video, net)  # (2, 27, 288, 512) float32 0..1, from uint8 pictures
    pics = np.rint(x.reshape(2, 9, 3, 288, 512) * 255).astype(np.uint8).transpose(0, 1, 3, 4, 2)  # (2, 9, 288, 512, 3) RGB
    assert np.array_equal(pics.transpose(0, 1, 4, 2, 3).reshape(x.shape).astype(np.float32) / 255, x)
    (a.out / "tracknet_pictures.u8").write_bytes(np.ascontiguousarray(pics).tobytes())
    with torch.no_grad():
        hm = net(torch.from_numpy(x)).numpy()
    (a.out / "tracknet_heatmaps.f16").write_bytes(hm.astype(np.float16).tobytes())
    (a.out / "manifest.json").write_text(json.dumps({
        "video": a.video.name, "people": people,
        "tracknet": {"windows": 2, "pictures": "tracknet_pictures.u8", "heatmaps": "tracknet_heatmaps.f16",
                     "pixels_above_half": int((hm > 0.5).sum())},
    }))
    print("wrote", a.out)


if __name__ == "__main__":
    main()
