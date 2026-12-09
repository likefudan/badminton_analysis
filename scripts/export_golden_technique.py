"""Reference for AnalysisKit's Technique.swift (technique.py: 逐拍分析, the numbers of each stroke).

    python scripts/export_golden_technique.py fixtures ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures/technique.json
    python scripts/export_golden_technique.py real <stem>.skeleton.npz <stem>.strokes.json <court.json> <stem>.shuttle.csv \
        out.json [--singles]

`fixtures` has
  * units: synthetic stroke windows (a swing, gaps, low scores, left / right labels that flip, with and
    without the shuttle, 30 fps and 60 fps with every other frame) and what stroke_metrics() makes of them;
  * fill: fill_and_smooth() on windows with gaps;
  * percentile: percentile_of() on a few values;
  * matches: the whole `badminton technique` on the synthetic doubles match of shuttle_match.json (run
    export_golden_shuttle.py first) with a few stroke lists, near / both sides, with and without the pro
    reference: technique.json (json.dumps indent=1) and digest(); the inputs are read from shuttle_match.json;
  * reference: the pro reference the package ships (the app ships the same file).
`real`: the same for one recording processed on the Mac (skeleton, strokes, court, shuttle CSV); the output
holds the inputs too, for BADMINTON_TECHNIQUE_GOLDEN_DIR (not in git).
"""
from __future__ import annotations

import copy
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from badminton import technique as TQ  # noqa: E402
from badminton.court import CourtCalibration  # noqa: E402

FIX = Path(__file__).resolve().parents[1] / "ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures"

# a person facing the camera, pixels relative to the hips' middle (y down); joint -> (x, y)
BODY = {0: (0, -150), 1: (-6, -156), 2: (6, -156), 3: (-12, -152), 4: (12, -152), 5: (-40, -120), 6: (40, -120),
        7: (-55, -70), 8: (55, -70), 9: (-60, -25), 10: (60, -25), 11: (-22, 0), 12: (22, 0), 13: (-25, 60),
        14: (25, 60), 15: (-28, 120), 16: (28, 120)}


def lists(a):
    """numpy -> lists, NaN kept (json writes NaN, the Swift parser reads it)."""
    if isinstance(a, np.ndarray):
        return a.tolist()
    if isinstance(a, dict):
        return {k: lists(v) for k, v in a.items()}
    if isinstance(a, (list, tuple)):
        return [lists(v) for v in a]
    if isinstance(a, np.generic):
        return a.item()
    return a


def window(rng, fps: float, stride: int, group: str, cut_front: bool, cut_back: bool):
    """A synthetic stroke: keypoints (n, 17, 2), scores (n, 17), t (s from the hit)."""
    k0 = round(TQ.BEFORE_S * fps)
    k1 = round(TQ.AFTER_S * fps)
    f = np.arange(-k0, k1 + 1)
    f = f[f % stride == 0]
    if cut_front:
        f = f[f >= -int(rng.integers(3, k0 // 2))]
    if cut_back:
        f = f[f <= int(rng.integers(2, max(3, k1 // 2)))]
    t = f / fps
    n = len(f)
    base = np.array([BODY[j] for j in range(17)], float) * rng.uniform(0.7, 1.4)
    centre = np.array([rng.uniform(300, 1500), rng.uniform(500, 900)])
    drift = rng.normal(0, 60, 2)
    kp = np.empty((n, 17, 2))
    overhead = (group in TQ.OVERHEAD) != (rng.random() < 0.15)  # sometimes the type is wrong
    hand = 10 if rng.random() < 0.8 else 9  # racket wrist (pose label)
    elbow, shoulder = hand - 2, hand - 4
    side = 1 if hand == 10 else -1
    jump = rng.uniform(0, 30) if overhead else 0.0
    for i, s in enumerate(t):
        p = base.copy()
        p += centre + drift * s
        swing = np.clip((s + 0.6) / 0.6, 0, 1.4)  # 0 at the start of the backswing, 1 at the hit
        if overhead:
            top = np.array([side * 35, -260 - rng.uniform(0, 3)])
            back = np.array([side * 70, -160])
            w = back + (top - back) * min(swing, 1) + np.array([-side * 120 * max(0, swing - 1), 150 * max(0, swing - 1)])
        else:
            w = np.array([side * (60 + 80 * np.sin(np.pi * min(swing, 1.2))), -20 + 40 * swing])
        p[hand] = centre + drift * s + w
        p[elbow] = (p[shoulder] + p[hand]) / 2 + np.array([side * 12, 10])
        turn = np.cos(2.5 * s)
        p[5, 0] = centre[0] + drift[0] * s - 40 * turn
        p[6, 0] = centre[0] + drift[0] * s + 40 * turn
        p[15:17, 1] -= jump * np.exp(-((s + 0.02) / 0.12) ** 2)
        if not overhead:  # a lunge
            p[16] += np.array([side * 40 * swing, 0])
            p[14] += np.array([side * 25 * swing, -10 * swing])
        kp[i] = p + rng.normal(0, 1.5, (17, 2))
    sc = np.clip(rng.normal(0.85, 0.08, (n, 17)), 0, 1)
    # labels that flip: in some frames the pose model swaps every left / right pair
    flips = rng.random(n) < rng.choice([0.0, 0.1, 0.35])
    for i in np.flatnonzero(flips):
        for a in (5, 7, 9, 11, 13, 15):
            kp[i, [a, a + 1]] = kp[i, [a + 1, a]]
            sc[i, [a, a + 1]] = sc[i, [a + 1, a]]
    # frames the player was not found in, joints seen badly
    gone = rng.random(n) < rng.choice([0.0, 0.03, 0.1, 0.4])
    kp[gone] = np.nan
    sc[gone] = 0
    low = rng.random((n, 17)) < rng.choice([0.0, 0.005, 0.02, 0.1])
    sc[low] = rng.uniform(0, 0.29, low.sum())
    if rng.random() < 0.1:  # a joint never seen
        sc[:, int(rng.integers(13, 17))] = 0.1
    return np.round(kp, 2), np.round(sc, 3), t, hand


def shuttle_for(rng, kp, t, hand):
    r = rng.random()
    if r < 0.3:
        return None
    h = int(np.argmin(np.abs(t)))
    if not np.isfinite(kp[h, hand]).all():
        return np.array([np.nan, np.nan]) if r < 0.4 else None
    if r < 0.8:  # at the racket
        return kp[h, hand] + rng.normal(0, 15, 2)
    return kp[h, hand] + rng.normal(0, 400, 2)  # somewhere else (across the net, a wrong detection)


def units(seed: int = 3) -> list[dict]:
    rng = np.random.default_rng(seed)
    out = []
    for i in range(80):
        fps, stride = ((30.0, 1), (60.0, 2), (59.94, 2), (25.0, 1), (60.0, 1))[i % 5]
        group = TQ.GROUPS[int(rng.integers(len(TQ.GROUPS)))]
        kp, sc, t, hand = window(rng, fps, stride, group, rng.random() < 0.15, rng.random() < 0.15)
        shuttle = shuttle_for(rng, kp, t, hand)
        if i % 19 == 7:  # a player seen only around the hit
            kp, sc, t = kp[:4], sc[:4], t[:4]
        res = TQ.stroke_metrics(kp, sc, t, fps / stride, group, shuttle=shuttle)
        res = {k: v for k, v in res.items()}
        out.append({"name": f"u{i}", "fps": fps / stride, "group": group, "t": t, "kp": kp, "sc": sc,
                    "shuttle": shuttle, "box": TQ.player_box(kp, sc), "result": res})
    return lists(out)


def fill_cases(seed: int = 4) -> list[dict]:
    rng = np.random.default_rng(seed)
    out = []
    for n, fps in ((3, 30.0), (4, 30.0), (9, 30.0), (25, 30.0), (37, 60.0), (24, 59.94)):
        kp = rng.normal(500, 80, (n, 17, 2))
        seen = rng.random((n, 17)) > 0.3
        seen[:, 3] = False
        kp[rng.random(n) < 0.1] = np.nan
        out.append({"fps": fps, "kp": kp, "seen": seen, "out": TQ.fill_and_smooth(kp, seen, fps)})
    return lists(out)


def percentile_cases(reference: dict) -> list[dict]:
    out = []
    for g, ms in reference["groups"].items():
        for k, ref in ms.items():
            for v in (ref["p10"] - 1, ref["p10"], (ref["p25"] + ref["p50"]) / 2, ref["p50"], ref["p90"], ref["p90"] + 0.5):
                out.append({"value": v, "ref": ref, "out": TQ.percentile_of(v, ref)})
    out.append({"value": 1.0, "ref": {"p10": 2.0, "p90": 2.0}, "out": TQ.percentile_of(1.0, {"p10": 2.0, "p90": 2.0})})
    out.append({"value": 1.0, "ref": {"p50": 2.0}, "out": TQ.percentile_of(1.0, {"p50": 2.0})})
    return out


def skeleton_from(sk: dict, fps: float, frame_size) -> dict:
    data = {k: np.asarray(v) for k, v in sk.items()}
    data["valid"] = data["valid"].astype(bool)
    data["fps"] = fps
    data["frame_size"] = np.asarray(frame_size)
    return data


def run_case(name, data, calib, strokes, per_side, shuttle_px, sides=("near",), include_review=False, reference=True):
    from badminton.tracking import track_players

    ref, ref_path = TQ.load_reference("auto" if reference else "none")
    tracking = track_players(data, calib, per_side)
    fps = float(data["fps"])
    results = TQ.analyse(data, tracking, copy.deepcopy(strokes), fps, sides, include_review, ref, shuttle_px)
    doc = TQ.technique_json(results, fps, "match.mp4", {}, Path(ref_path).name if ref_path else None, ref)
    text = json.dumps(doc, ensure_ascii=False, indent=1)
    return {"name": name, "per_side": per_side, "sides": list(sides), "include_review": include_review,
            "reference": reference, "strokes": strokes, "technique": text,
            "digest": json.dumps(TQ.digest(json.loads(text)), ensure_ascii=False, indent=1)}


def match_cases() -> list[dict]:
    m = json.loads((FIX / "shuttle_match.json").read_text())
    fps = float(m["fps"])
    data = skeleton_from(m["skeleton"], fps, m["frame_size"])
    c = dict(m["calibration"])
    if isinstance(c["image_points"], list):
        c["image_points"] = {k: v for k, v in c["image_points"]}
    calib = CourtCalibration({k: tuple(v) for k, v in c["image_points"].items()}, tuple(c["frame_size"]))
    n = int(data["frame"][-1]) + 1
    shuttle_px = np.full((n, 2), np.nan)
    for f, v, x, y in m["rows"]:
        if v and 0 <= f < n:
            shuttle_px[f] = (float(x), float(y))
    base = m["strokes"]
    # the fake BST of the shuttle golden gives random types: put every group in, smashes and drops
    # for the disguise number, a few unsure ones, and a stroke of a player who is not tracked
    cycle = ["杀球", "杀球", "吊球", "杀球", "高远/平高", "放网", "挑球", "杀球", "吊球", "推扑", "抽挡", "勾对角"]
    groups = []
    for k, s in enumerate(base):
        g = dict(s)
        g["group"] = cycle[k % len(cycle)]
        g["type"] = g["group"].split("/")[0] + ("?" if k % 7 == 3 else "")
        g["needs_review"] = k % 7 == 3
        groups.append(g)
    extra = [dict(s, frame=int(s["frame"]) + d, time_s=round((int(s["frame"]) + d) / fps, 3), group=cycle[(k + i) % len(cycle)],
                  needs_review=False) for i, d in enumerate((-3, 2, 5)) for k, s in enumerate(base)]
    ghost = dict(base[0], player_id=99, group="杀球")
    lots = groups + extra + [ghost]
    lots.sort(key=lambda s: int(s["frame"]))
    no_shuttle = np.full_like(shuttle_px, np.nan)
    return [
        run_case("types", data, calib, base, 2, shuttle_px),
        run_case("groups", data, calib, groups, 2, shuttle_px),
        run_case("lots", data, calib, lots, 2, shuttle_px),
        run_case("lots_both_review", data, calib, lots, 2, shuttle_px, sides=("near", "far"), include_review=True),
        run_case("lots_no_reference", data, calib, lots, 2, no_shuttle, reference=False),
        run_case("lots_singles_tracking", data, calib, lots, 1, shuttle_px),
    ]


def real(npz, strokes_path, court, csv_path, singles: bool) -> dict:
    from badminton.bst import read_shuttle_csv
    from badminton.tracking import load_npz

    data = load_npz(npz)
    strokes = json.loads(Path(strokes_path).read_text())["strokes"]
    calib = CourtCalibration.load(court)
    if singles:
        per_side = 1
    else:
        from badminton.cli import _players_per_side

        per_side = _players_per_side(Path(npz))
    shuttle_px = read_shuttle_csv(csv_path, int(data["frame"][-1]) + 1)
    rows = []
    import csv

    with open(csv_path, newline="") as f:
        for r in csv.DictReader(f):
            v = int(float(r["Visibility"]))
            rows.append([int(r["Frame"]), v, int(float(r["X"])) if v else 0, int(float(r["Y"])) if v else 0])
    case = run_case(Path(npz).stem, data, calib, strokes, per_side, shuttle_px)
    sk = {k: lists(data[k]) for k in ("frame", "time_s", "valid", "bbox", "keypoints", "scores", "court_xy", "side")}
    return {"fps": float(data["fps"]), "frame_size": list(map(int, data["frame_size"])),
            "calibration": json.loads(Path(court).read_text()), "skeleton": sk, "rows": rows, **case}


def main(argv=None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0] not in ("fixtures", "real"):
        print(__doc__)
        return 2
    if argv[0] == "fixtures":
        reference, _ = TQ.load_reference("auto")
        res = {"reference": reference, "units": units(), "fill": fill_cases(), "percentile": percentile_cases(reference),
               "matches": match_cases()}
        Path(argv[1]).write_text(json.dumps(res, ensure_ascii=False))
    else:
        flags = {a for a in argv[1:] if a.startswith("--")}
        pos = [a for a in argv[1:] if not a.startswith("--")]
        res = real(*pos[:4], "--singles" in flags)
        Path(pos[4]).write_text(json.dumps(res, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
