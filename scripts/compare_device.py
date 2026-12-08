"""Compare the phone's people analysis of a recording with the Mac's.

  python scripts/compare_device.py MAC_ANALYSIS_DIR DEVICE_DIR

MAC_ANALYSIS_DIR: the Mac node's analysis-doubles folder (<stem>.skeleton.npz, movement.json, positioning.json).
DEVICE_DIR: the files the app wrote (Documents/results/<stem>: <stem>.skeleton.bin + .skeleton.json,
movement.json, positioning.json).

Prints how often both found the same people, how far their boxes and keypoints are apart, and
every number of movement.json and positioning.json side by side with the difference.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

PER_SLOT = 1 + 4 + 34 + 17 + 2 + 1


def load_device(d: Path):
    head = json.loads(next(d.glob("*.skeleton.json")).read_text())
    raw = np.fromfile(next(d.glob("*.skeleton.bin")), np.float32)
    P = head["slots"]
    a = raw.reshape(-1, P, PER_SLOT).astype(np.float64)
    return {"frame": np.asarray(head["frame"]), "valid": a[:, :, 0] > 0.5, "bbox": a[:, :, 1:5],
            "keypoints": a[:, :, 5:39].reshape(-1, P, 17, 2), "scores": a[:, :, 39:56], "court_xy": a[:, :, 56:58],
            "side": a[:, :, 58].astype(int)}


def skeleton(mac: dict, dev: dict) -> None:
    common, im, idv = np.intersect1d(mac["frame"], dev["frame"], return_indices=True)
    print(f"骨架：Mac {len(mac['frame'])} 帧，手机 {len(dev['frame'])} 帧，共同 {len(common)} 帧")
    nm = mac["valid"][im].sum(1)
    nd = dev["valid"][idv].sum(1)
    print(f"  每帧选中的人数相同：{100 * np.mean(nm == nd):.2f}%（Mac 平均 {nm.mean():.3f} 人，手机 {nd.mean():.3f} 人）")
    box_d, kp_d, xy_d, side_same, n = [], [], [], 0, 0
    for a, b in zip(im, idv):
        ma = np.flatnonzero(mac["valid"][a])
        mb = np.flatnonzero(dev["valid"][b])
        for p in ma:  # nearest box on the phone
            if not len(mb):
                break
            cb = mac["bbox"][a, p]
            dist = [np.abs(dev["bbox"][b, q] - cb).max() for q in mb]
            q = mb[int(np.argmin(dist))]
            n += 1
            box_d.append(min(dist))
            ok = (mac["scores"][a, p] > 0.3) & (dev["scores"][b, q] > 0.3)
            if ok.any():
                kp_d.append(np.linalg.norm(mac["keypoints"][a, p][ok] - dev["keypoints"][b, q][ok], axis=1).mean())
            xy_d.append(np.linalg.norm(mac["court_xy"][a, p] - dev["court_xy"][b, q]))
            side_same += int(mac["side"][a, p] == dev["side"][b, q])
    box_d, kp_d, xy_d = map(np.asarray, (box_d, kp_d, xy_d))
    pct = lambda v: f"中位数 {np.median(v):.2f}，90% {np.percentile(v, 90):.2f}，99% {np.percentile(v, 99):.2f}"
    print(f"  对上的人 {n} 个：框的最大边差（像素）{pct(box_d)}")
    print(f"  关键点平均距离（像素）{pct(kp_d)}")
    print(f"  脚下球场位置（米）{pct(xy_d[np.isfinite(xy_d)])}；同一侧 {100 * side_same / max(n, 1):.2f}%")


def flat(o, prefix=""):
    if isinstance(o, dict):
        for k, v in o.items():
            yield from flat(v, f"{prefix}.{k}" if prefix else k)
    elif isinstance(o, list) and o and not isinstance(o[0], (dict, list)) and len(o) <= 12:
        for i, v in enumerate(o):
            yield f"{prefix}[{i}]", v
    elif isinstance(o, list):
        if prefix.endswith(("counts", "edges", "track", "rallies", "frames")) or len(o) > 12:
            yield f"{prefix} (列表长度)", len(o)
        else:
            for i, v in enumerate(o):
                yield from flat(v, f"{prefix}[{i}]")
    else:
        yield prefix, o


def numbers(mac_file: Path, dev_file: Path) -> None:
    if not mac_file.exists() or not dev_file.exists():
        print(f"缺少 {mac_file.name}")
        return
    a, b = dict(flat(json.loads(mac_file.read_text()))), dict(flat(json.loads(dev_file.read_text())))
    print(f"\n{mac_file.name.split('.', 1)[1]}：Mac / 手机 / 差")
    for k in a:
        if k not in b:
            print(f"  {k}: {a[k]} / （手机没有）")
            continue
        x, y = a[k], b[k]
        if isinstance(x, (int, float)) and isinstance(y, (int, float)) and not isinstance(x, bool):
            d = y - x
            rel = f"（{100 * d / x:+.1f}%）" if x else ""
            print(f"  {k}: {x} / {y} / {d:+.4g}{rel}")
        elif x != y:
            print(f"  {k}: {x} / {y}")
    for k in b:
        if k not in a:
            print(f"  {k}: （Mac 没有） / {b[k]}")


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 2:
        print(__doc__)
        return 2
    mac_dir, dev_dir = Path(argv[0]), Path(argv[1])
    npz = next(mac_dir.glob("*.skeleton.npz"))
    mac = dict(np.load(npz))
    skeleton(mac, load_device(dev_dir))
    stem = npz.name[: -len(".skeleton.npz")]
    for kind in ("movement", "positioning"):
        dev = list(dev_dir.glob(f"*.{kind}.json"))
        numbers(mac_dir / f"{stem}.{kind}.json", dev[0] if dev else dev_dir / f"missing.{kind}.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
