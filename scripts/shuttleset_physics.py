"""ShuttleSet labels -> rows for the physics model of `badminton strokes` (scripts/train_stroke_physics.py --table).

ShuttleSet (github.com/wywyWang/CoachAI-Projects, folder ShuttleSet/set; the repository is MIT-licensed
and the folder states no other licence) labels 36k shots of 44 professional singles matches: the
ShuttleSet type, hit_height (1 = above the net, 2 = below; as DShuttleNet), the frame and, in camera
pixels, where the hitter and the opponent stood. homography.csv maps camera pixels to a court whose
corners are (25, 150) .. (325, 810): 300 x 660 units for 6.10 x 13.40 m, the net at y = 480.

Each shot gives what strokes.physics_features measures at run time: the hitter's distance from the
net, the distance from the net at which the other side hit the reply (the next shot's hitter
position), the seconds in between (frames at 30 fps), overhead (hit_height) and how far across the
court the reply was hit. The type maps to strokes.PHYSICS_CLASSES through stroke_model.NAMES
(serves, 未知球種 and 小平球 left out).

    python scripts/shuttleset_physics.py CoachAI-Projects/ShuttleSet/set -o shuttleset_physics.csv

The downloaded files are untrusted data: this only reads CSV.
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from pathlib import Path

import numpy as np

M_PER_UNIT = 6.10 / 300  # = 13.40 / 660
NET_Y = 480.0
FPS = 30.0
MAX_REPLY_S = 2.5  # strokes.NEXT_HIT_MAX_S
ALIASES = {"過度切球": "過渡切球"}  # the data spells 過渡切球 (stroke_model.NAMES) with 度


def physics_class_of(shuttleset_type: str) -> str | None:
    from badminton.stroke_model import CLASSES, SHUTTLESET_TO_CLASS
    from badminton.strokes import PHYSICS_CLASSES

    k = SHUTTLESET_TO_CLASS.get(ALIASES.get(shuttleset_type, shuttleset_type))
    c = CLASSES[k] if k is not None else None
    return c if c in PHYSICS_CLASSES else None


def _num(v) -> float:
    try:
        return float(v)
    except (TypeError, ValueError):
        return float("nan")


def to_court(H: np.ndarray, x: float, y: float) -> np.ndarray:
    p = H @ np.array([x, y, 1.0])
    return p[:2] / p[2] if np.isfinite(p).all() and p[2] != 0 else np.array([np.nan, np.nan])


def rally_rows(shots: list[dict], H: np.ndarray, match: str) -> list[dict]:
    """Rows of one rally (shots in order)."""
    out = []
    pos = [to_court(H, _num(s["player_location_x"]), _num(s["player_location_y"])) for s in shots]
    for i, s in enumerate(shots):
        a = pos[i]
        f = [abs(a[1] - NET_Y) * M_PER_UNIT, np.nan, np.nan, {"1": 1.0, "2": 0.0}.get(s["hit_height"][:1], np.nan), np.nan]
        if i + 1 < len(shots) and shots[i + 1]["player"] != s["player"]:
            b = pos[i + 1]
            dt = (_num(shots[i + 1]["frame_num"]) - _num(s["frame_num"])) / FPS
            if 0 < dt <= MAX_REPLY_S and np.isfinite(b).all():
                f[1], f[2] = abs(b[1] - NET_Y) * M_PER_UNIT, dt
                f[4] = abs(b[0] - a[0]) * M_PER_UNIT
        out.append({"match": match, "frame": int(_num(s["frame_num"])) if np.isfinite(_num(s["frame_num"])) else "",
                    "type": s["type"], "class": physics_class_of(s["type"]) or "",
                    **dict(zip(("from_net_m", "reply_from_net_m", "flight_s", "overhead", "across_m"), f))})
    return out


def match_rows(folder: Path, H: np.ndarray) -> list[dict]:
    rows = []
    for set_csv in sorted(folder.glob("set*.csv")):
        with open(set_csv, newline="") as f:
            shots = list(csv.DictReader(f))
        rallies: dict = {}
        for s in shots:
            rallies.setdefault(s["rally"], []).append(s)
        for r in rallies.values():
            r.sort(key=lambda s: _num(s["ball_round"]))
            rows += rally_rows(r, H, folder.name)
    return rows


def main(argv=None) -> int:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
    from badminton.strokes import PHYSICS_FEATURES

    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("set_dir", help="ShuttleSet/set（每场一个文件夹，加 homography.csv）")
    ap.add_argument("-o", "--output", required=True)
    a = ap.parse_args(argv)
    root = Path(a.set_dir)
    with open(root / "homography.csv", newline="") as f:
        homs = {r["video"]: np.array(json.loads(r["homography_matrix"]), float) for r in csv.DictReader(f)}
    fields = ["match", "frame", "type", "class", *PHYSICS_FEATURES]
    n = 0
    with open(a.output, "w", newline="") as out:
        w = csv.DictWriter(out, fields)
        w.writeheader()
        for video, H in sorted(homs.items()):
            if not (root / video).is_dir():
                print(f"{video}：没有这个文件夹，跳过")
                continue
            rows = match_rows(root / video, H)
            for r in rows:
                w.writerow({k: ("" if isinstance(v, float) and not np.isfinite(v) else round(v, 4) if isinstance(v, float) else v)
                            for k, v in r.items()})
            n += len(rows)
    print(f"{len(homs)} 场，{n} 拍，写入 {a.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
