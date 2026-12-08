"""Golden reference files for the shuttle part of the iPhone port (ios/AnalysisKit).

Like scripts/export_golden.py (the people part), this runs the Python steps and writes their
inputs and outputs as JSON for the Swift tests (ShuttleTests.swift):

  python scripts/export_golden_shuttle.py units OUT.json
      the picture shrunk for TrackNet (OpenCV area + Pillow bicubic), median background, the
      8-window average, heatmap peaks and blobs, camera from the court, polynomial fits,
      3D flight fits
  python scripts/export_golden_shuttle.py scene OUT.json
      heatmap peaks of a phone video beside the court: this court's rally, the next court's
      brighter one, a lamp, flicker -> rows_from_peaks (with the players' hands), also every
      second frame, and rows_from_candidates on blobs
  python scripts/export_golden_shuttle.py match OUT.json
      a synthetic doubles match (skeleton through player selection, shuttle track) -> hits
      (with and without small tree models), BST clips, stroke types with given BST
      probabilities and a physics model, rallies and points
  python scripts/export_golden_shuttle.py real SKELETON.npz SHUTTLE.csv COURT.json OUT.json [--singles]
      hits, clips, strokes and points of a real recording (big, keep it out of git; the Swift
      tests look for it in $BADMINTON_GOLDEN_DIR)

BST itself is not run: its probabilities are made up (seeded) and written down, so both sides
classify from the same numbers. The model runs in the app (Core ML).
"""

from __future__ import annotations

import base64
import copy
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT))

from export_golden import Camera, clean, lcg_bytes  # noqa: E402

from badminton import hits as H  # noqa: E402
from badminton import points as PT  # noqa: E402
from badminton import shuttle as S  # noqa: E402
from badminton import shuttle_path as SP  # noqa: E402
from badminton import shuttle_tracks as STK  # noqa: E402
from badminton import strokes as ST  # noqa: E402
from badminton.court import MARKERS, CourtCalibration  # noqa: E402


def b64(a: np.ndarray) -> str:
    return base64.b64encode(np.ascontiguousarray(a, np.uint8).tobytes()).decode()


def noise_image(w: int, h: int, seed: int, tile=(97, 61)) -> np.ndarray:
    """RGB picture: an LCG tile (export_golden.lcg_bytes) repeated; the Swift test builds the same."""
    tw, th = tile
    t = lcg_bytes(tw * th * 3, seed).reshape(th, tw, 3)
    return np.tile(t, (h // th + 1, w // tw + 1, 1))[:h, :w]


def gauss_heatmap(blobs, ring=None) -> np.ndarray:
    """Sum of Gaussian blobs (cx, cy, sigma, amp), quantised to 1/256 so that both sides agree exactly."""
    yy, xx = np.mgrid[0:288, 0:512].astype(np.float64)
    hm = np.zeros((288, 512))
    for cx, cy, s, a in blobs:
        hm += a * np.exp(-((xx - cx) ** 2 + (yy - cy) ** 2) / (2 * s * s))
    if ring is not None:  # a ring with a blob in its hole
        cx, cy, r0, r1, a = ring
        d = np.hypot(xx - cx, yy - cy)
        hm[(d >= r0) & (d <= r1)] = a
        hm[d <= r0 / 3] = a
    return (np.round(hm * 256) / 256).astype(np.float32)


# --- units ----------------------------------------------------------------------------------


def units() -> dict:
    import cv2
    from PIL import Image

    out: dict = {}
    img = noise_image(640, 360, 11)
    out["resize"] = {
        "bicubic_640x360_to_160x90": b64(np.asarray(Image.fromarray(img).resize((160, 90), Image.BICUBIC))),
        "bicubic_640x360_to_700x300": b64(np.asarray(Image.fromarray(img).resize((700, 300), Image.BICUBIC))),
        "area3_300x180": b64(cv2.resize(img[:180, :300], (100, 60), interpolation=cv2.INTER_AREA)),
        "area2_300x180": b64(cv2.resize(img[:180, :300], (150, 90), interpolation=cv2.INTER_AREA)),
    }
    # the whole step on bigger pictures (whole-factor area first): row sums of the 512x288 result
    full = {}
    for w, h, seed in ((1920, 1080, 3), (2100, 1200, 4), (3100, 1750, 5), (3840, 2160, 6)):
        rgb = noise_image(w, h, seed)
        res = S._resize(np.ascontiguousarray(rgb[..., ::-1]), "pil")  # takes BGR, gives RGB
        full[f"{w}x{h}"] = {"seed": seed, "row_sums": res.astype(np.int64).sum(axis=(1, 2)), "first_row": b64(res[0])}
    crop = noise_image(1920, 1080, 7)
    res = S._resize(np.ascontiguousarray(crop[..., ::-1]), "pil", (480, 270, 1440, 810))
    full["crop_1920x1080_7"] = {"rect": [480, 270, 1440, 810], "row_sums": res.astype(np.int64).sum(axis=(1, 2))}
    out["model_input"] = full

    imgs5 = [noise_image(7, 5, 20 + k, tile=(7, 5)) for k in range(5)]
    imgs4 = imgs5[:4]
    out["median"] = {"odd": b64(np.median(np.stack(imgs5), axis=0).astype(np.uint8)),
                     "even": b64(np.median(np.stack(imgs4), axis=0).astype(np.uint8)),
                     "frames_1000": list(range(0, 1000, max(1, 1000 // S.MEDIAN_SAMPLES))),
                     "frames_70000": list(range(0, 70000, max(1, 70000 // S.MEDIAN_SAMPLES)))}

    rng = np.random.default_rng(3)
    wins = [np.round(rng.random((8, 6)) * 1024).astype(np.float32) / 1024 for _ in range(12)]
    ens = S._WindowEnsemble(8)
    merged = [ens.push(w_) for w_ in wins] + ens.flush()
    out["ensemble"] = {"windows": [w_.tolist() for w_ in wins], "merged": [np.asarray(m, float).tolist() for m in merged],
                       "weights": S.ensemble_weight(8)}

    maps = [
        {"blobs": [(100, 50, 2.0, 0.9), (300, 200, 3.0, 0.6), (305, 205, 2.0, 0.45), (50, 250, 1.5, 0.2), (480, 20, 6, 0.08)]},
        {"blobs": [(10, 10, 4.0, 0.7), (11, 280, 2.5, 0.35), (256, 144, 8.0, 0.31), (400, 100, 1.0, 1.0), (402, 103, 1.0, 1.0)]},
        {"blobs": [(200, 150, 3.0, 0.5)], "ring": (100, 100, 12.0, 15.0, 0.75)},
        {"blobs": [(x, y, 1.2, 0.05 + 0.1 * k) for k, (x, y) in enumerate([(30, 30), (33, 31), (80, 90), (82, 93), (300, 10),
                                                                              (310, 12), (500, 280), (505, 270), (5, 140)])]},
    ]
    for m in maps:
        hm = gauss_heatmap(m["blobs"], m.get("ring"))
        m["weak_peaks"] = S.weak_peaks(hm)
        m["candidates"] = S.blob_candidates(hm)
        m["max"] = float(hm.max())
    out["heatmaps"] = maps

    cam, calib, size = scene_camera()
    from badminton.camera import camera_from_calibration

    c = camera_from_calibration(calib)
    pts = np.array([[1.0, 2.0, 0.0], [3.0, 10.0, 4.0], [-5.0, 6.0, 2.0], [6.1, 13.4, 0.0]])
    out["camera"] = {"calibration": calib_json(calib), "f": c.focal_px, "R": c.R, "t": c.t, "center": c.center,
                     "points": pts, "project": c.project(pts), "depth": c.depth(pts),
                     "judges_courts": STK.judges_courts(calib)}
    lens_calib = CourtCalibration({n: tuple(p) for n, p in calib.image_points.items()}, size, lens=_lens(0.06, -0.01))
    lc = camera_from_calibration(lens_calib)
    out["camera_lens"] = {"calibration": calib_json(lens_calib), "f": lc.focal_px, "R": lc.R, "t": lc.t,
                          "points": pts, "project": lc.project(pts)}
    dist = SP.CourtDistance(calib)
    probes = [((900.0, 300.0), (0.0, 3000.0)), ((1200.0, 500.0), (40.0, 900.0)), ((400.0, 200.0), (0.0, 50.0)), ((900.0, 300.0), (0.0, -500.0))]
    out["court_distance"] = [{"xy": xy, "acc": acc, "airspace": dist.airspace(np.array(xy)),
                              "from_gravity": dist.from_gravity(np.array(xy), np.array(acc))} for xy, acc in probes]
    floor = SP.floor_test(calib)
    fl = [(900.0, 900.0), (900.0, 100.0), (100.0, 1000.0), (1800.0, 400.0)]
    out["floor"] = {"xy": fl, "on_floor": [floor(np.array(p)) for p in fl]}
    mask = SP.airspace_mask(calib)
    probe = [(x, y) for x in range(0, 1920, 37) for y in range(0, 1080, 41)]
    out["airspace"] = {"xy": probe, "inside": [bool(mask[y, x]) for x, y in probe]}

    rng = np.random.default_rng(4)
    fits = []
    for deg, n in ((1, 2), (1, 5), (2, 3), (2, 6), (2, 11)):
        x = np.sort(rng.uniform(-10, 300, n)).round(3)
        y = (rng.normal(0, 50, n) + 0.01 * x**2).round(3)
        fits.append({"x": x, "y": y, "deg": deg, "coef": np.polyfit(x, y, deg), "at": float(x.mean() + 7),
                     "val": float(np.polyval(np.polyfit(x, y, deg), x.mean() + 7))})
    out["polyfit"] = fits

    fps = 30.0
    ours = cam.project(flight([3.0, 2.0, 2.4], [0.5, 11.0, 9.0], 1.0, fps))
    theirs = cam.project(flight([-8.0, 2.0, 2.4], [0.5, 11.0, 9.0], 1.0, fps))
    lob = cam.project(flight([2.0, 12.0, 1.0], [0.3, -8.0, 11.0], 1.2, fps))[::2]
    tracks = [np.c_[np.arange(len(p)) * (2 if k == 2 else 1), np.zeros(len(p)), np.round(p, 3), np.ones(len(p))]
              for k, p in enumerate((ours, theirs, lob))]
    out["flight_fit"] = {"fps": fps, "tracks": tracks, "fits": STK.FlightFit(calib, fps).fit(tracks)}
    return out


def _lens(k1, k2):
    from badminton.lens import Lens

    return Lens(k1, k2)


def calib_json(calib) -> dict:
    d = {"image_points": [[n, list(map(float, v))] for n, v in calib.image_points.items()], "frame_size": list(calib.frame_size)}
    if calib.lens is not None:
        d["lens"] = [calib.lens.k1, calib.lens.k2]
    return d


# --- the scene beside the court -------------------------------------------------------------


def scene_camera():
    """A low camera beside the court, like the phone clips (tests/test_shuttle_tracks._scene)."""
    w, h = 1920, 1080
    cam = Camera(pos=(8.5, -1.5, 1.9), target=(2.0, 8.0, 1.5), f=900.0, size=(w, h))
    names = ["near_left_corner", "near_right_corner", "far_left_corner", "far_right_corner",
             "near_short_service_left", "far_short_service_right"]
    px = cam.project(np.array([MARKERS[n] for n in names]))
    calib = CourtCalibration({n: tuple(map(float, np.round(p, 3))) for n, p in zip(names, px)}, (w, h))
    return cam, calib, (w, h)


def flight(p0, v0, seconds: float, fps: float = 30.0) -> np.ndarray:
    """3D points of a shuttle with gravity and drag (tests/test_shuttle_path._flight)."""
    g, k = 9.81, 9.81 / 6.8 ** 2
    p, v, out, dt = np.array(p0, float), np.array(v0, float), [], 1.0 / fps / 20
    for i in range(int(seconds * fps) * 20):
        if i % 20 == 0:
            out.append(p.copy())
        v = v + dt * (np.array([0, 0, -g]) - k * np.linalg.norm(v) * v)
        p = p + dt * v
    return np.array(out)


def scene() -> dict:
    fps = 30.0
    cam, calib, size = scene_camera()
    w, h = size
    rng = np.random.default_rng(12)
    n = 330
    flights = [  # (first frame, 3D start, velocity, seconds, peak)
        (5, [3.0, 2.0, 2.4], [0.5, 11.0, 9.0], 1.5, 0.7),      # our clear
        (52, [3.3, 11.5, 2.2], [-0.4, -9.0, 4.0], 1.0, 0.6),   # the reply
        (85, [2.8, 3.0, 2.0], [0.2, 10.0, 1.0], 0.8, 0.45),    # a drive, weak peaks
        (5, [-8.0, 2.0, 2.4], [0.5, 11.0, 9.0], 1.5, 0.9),     # the next court, brighter
        (150, [-8.0, 12.0, 2.4], [0.5, -11.0, 9.0], 1.5, 0.9),  # only the next court plays
        (230, [3.1, 1.5, 1.0], [0.0, 6.0, 6.0], 1.2, 0.8),     # our serve after the wait
    ]
    peaks = [[] for _ in range(n)]
    for f0, p0, v0, sec, pk in flights:
        px = cam.project(flight(p0, v0, sec, fps))
        for i, (x, y) in enumerate(px):
            f = f0 + i
            if 0 <= x < w and 0 <= y < h and f < n and rng.random() > 0.05:
                x, y = np.array([x, y]) + rng.normal(0, 0.7, 2)
                peaks[f].append((x * 512 / w, y * 288 / h, float(np.clip(pk + rng.normal(0, 0.05), 0.06, 1))))
    for f in range(n):
        peaks[f].append((400.0, 30.0, 0.85))  # a lamp
        if rng.random() < 0.3:
            peaks[f].append((float(rng.uniform(0, 512)), float(rng.uniform(0, 288)), float(rng.uniform(0.05, 0.6))))
    for f in range(170, 190):  # a shuttle lying on the floor next to the court
        peaks[f].append((430.0 + 0.1 * (f - 170), 250.0, 0.65))
    weak = []
    for p in peaks:
        a = np.round(np.array(sorted(p, key=lambda r: -r[2]), float).reshape(-1, 3), 3)
        weak.append(a[:S.WEAK_PEAKS])
    # this court's players' hands: near the start of our flights
    K = 4
    wr = np.full((n, K, 2), np.nan)
    bh = np.full((n, K), 380.0)
    for k, (f0, p0) in enumerate(((5, [3.0, 2.0, 2.4]), (52, [3.3, 11.5, 2.2]), (85, [2.8, 3.0, 2.0]), (230, [3.1, 1.5, 1.0]))):
        wr[:, k] = cam.project([p0])[0] + [10.0, 15.0]
    wr[100:140, 2] = np.nan  # not seen for a while
    hands = (wr, bh)
    out = {"fps": fps, "frame_size": [w, h], "calibration": calib_json(calib), "weak": weak,
           "hands": {"wrists": wr, "body_h": bh}}
    for step, key in ((1, "peaks"), (2, "peaks_step2")):
        d: dict = {}
        sub = weak[::step]
        meas = [True] * (n if step == 1 else len(sub))
        rows = STK.rows_from_peaks(sub, size, calib, measured=meas, fps=fps, frame_step=step, n_frames=n,
                                   debug=d, hands=hands if step == 1 else None)
        out[key] = {"step": step, "rows": rows, "measured": meas,
                    "tracks": [t[:, :2].astype(int).tolist() for t in d["tracks"]], "weights": d["weights"]}
    cands = [np.c_[c, np.full((len(c), 2), 9.0)] if len(c) else np.zeros((0, 5)) for c in weak]
    meas = [True] * n
    out["candidates"] = {"rows": SP.rows_from_candidates(cands, size, calib, measured=meas, fps=fps), "measured": meas,
                         "rows_no_calib": SP.rows_from_candidates(cands, size, None, fps=fps)}
    return out


# --- a synthetic doubles match --------------------------------------------------------------

LAYOUT = {0: (0, 1.62), 1: (-0.03, 1.66), 2: (0.03, 1.66), 3: (-0.07, 1.63), 4: (0.07, 1.63),
          5: (-0.2, 1.42), 6: (0.2, 1.42), 7: (-0.28, 1.12), 8: (0.28, 1.12), 9: (-0.3, 0.85),
          10: (0.3, 0.85), 11: (-0.13, 0.95), 12: (0.13, 0.95), 13: (-0.14, 0.5), 14: (0.14, 0.5),
          15: (-0.15, 0.07), 16: (0.15, 0.07)}


def person(cam, x, y, rng, wrist=None, score=0.9):
    """bbox, keypoints, scores of someone standing at (x, y); `wrist` = 3D point of the right wrist."""
    pts3 = np.array([(x + dx, y, z if j not in (15, 16) else 0.0) for j, (dx, z) in LAYOUT.items()])
    if wrist is not None:
        pts3[10] = wrist
        pts3[8] = (pts3[6] + pts3[10]) / 2
    kp = cam.project(pts3) + rng.normal(0, 1.0, (17, 2))
    sc = np.clip(score + rng.normal(0, 0.04, 17), 0, 1)
    x0, y0 = kp.min(0) - 8
    x1, y1 = kp.max(0) + 8
    return np.array([x0, y0, x1, y1]), kp, sc


def match_scene(fps: float = 30.0, seconds: float = 26.0, seed: int = 21):
    """Doubles behind the near baseline: two rallies with a pick-up after each, a pass back."""
    from badminton.players import PlayerSelector
    from badminton.pipeline import _record
    from badminton.pose import PoseResult

    rng = np.random.default_rng(seed)
    cam = Camera(pos=(3.05, -3.0, 3.2), size=(1920, 1080), f=1000.0)
    names = ["near_left_corner", "near_right_corner", "far_right_corner", "far_left_corner",
             "near_short_service_left", "near_short_service_right"]
    calib = CourtCalibration({n: tuple(map(float, np.round(cam.project([MARKERS[n]])[0], 3))) for n in names}, cam.size)
    F = int(seconds * fps)
    t = np.arange(F) / fps
    home = {0: (1.7, 2.6), 1: (4.4, 3.4), 2: (1.8, 10.6), 3: (4.3, 9.8)}  # 0, 1 near; 2, 3 far
    pos = {k: np.c_[np.full(F, x), np.full(F, y)] + 0.25 * np.c_[np.sin(1.3 * t + k), np.cos(0.9 * t + 2 * k)]
           for k, (x, y) in home.items()}
    # (time, hitter, height of the contact) per rally; then where the last shot lands
    rallies = [
        ([(1.0, 1, 1.0), (1.9, 2, 2.3), (2.9, 0, 1.2), (3.6, 3, 2.4), (4.5, 1, 2.2), (5.2, 2, 1.0), (6.1, 0, 2.5)], (4.0, 12.0)),
        ([(11.0, 3, 1.0), (12.2, 0, 2.3), (13.1, 2, 2.2), (13.8, 1, 0.9), (14.9, 3, 2.4), (15.5, 0, 1.4)], (3.0, 8.0)),
        ([(19.5, 1, 1.0), (20.5, 2, 2.0)], None),  # passed back, caught: no pick-up
    ]
    contact = {}
    for hits, _ in rallies:
        for (th, who, z) in hits:
            i = int(round(th * fps))
            x, y = pos[who][i]
            contact[i] = (who, np.array([x + 0.3, y + (0.3 if who < 2 else -0.3), z]))
    shuttle = np.full((F, 2), np.nan)
    pick = {}  # frame -> (player, 3D hand)
    for hits, land in rallies:
        idx = [int(round(th * fps)) for th, _, _ in hits]
        for a, b in zip(idx, idx[1:] + [None]):
            pa = contact[a][1]
            if b is None:
                if land is None:
                    continue  # caught
                b = a + int(0.9 * fps)
                pb = np.array([*land, 0.0])
            else:
                pb = contact[b][1]
            T = (b - a) / fps
            v = (pb - pa) / T - 0.5 * np.array([0, 0, -9.81]) * T
            for f in range(a, b + 1):
                s = (f - a) / fps
                shuttle[f] = cam.project([pa + v * s + 0.5 * np.array([0, 0, -9.81]) * s * s])[0]
        if land is not None:
            f0 = idx[-1] + int(2.0 * fps)
            who = 2 if land[1] > 6.7 else 0
            for f in range(f0, f0 + int(0.6 * fps)):
                pick[f] = (who, np.array([land[0], land[1], 0.05]))
    shuttle += rng.normal(0, 0.8, shuttle.shape)
    for f in rng.choice(F, 25, replace=False):
        shuttle[f] = np.nan  # missed frames
    shuttle[700:720] = (1500.0, 120.0)  # a static phantom (the model's "nothing found" point)
    frames = []
    for i in range(F):
        people = []
        for k in range(4):
            wrist = None
            for j in range(i - 5, i + 4):  # a swing: the wrist reaches the contact point at the hit
                if j in contact and contact[j][0] == k:
                    c3 = contact[j][1]
                    rest = np.array([pos[k][i][0] + 0.3, pos[k][i][1], 0.85])
                    a = 1 - abs(i - j) / 5.0
                    wrist = rest + a * (c3 - rest)
            if i in pick and pick[i][0] == k:
                wrist = pick[i][1]
            people.append(person(cam, *pos[k][i], rng, wrist))
        people.append(person(cam, 3.0, -2.4, rng, score=0.8))  # waiting behind our baseline
        order = rng.permutation(len(people))
        people = [people[o] for o in order]
        # coarse numbers keep the fixture small; Python and Swift both read these same values
        frames.append(PoseResult(np.round([p[0] for p in people], 1), np.round([p[1] for p in people], 1),
                                 np.round([p[2] for p in people], 2)))
    select = PlayerSelector(calib, 2)
    keep = select.box_filter()
    rec = {k: [] for k in ("frame", "valid", "bbox", "keypoints", "scores", "court_xy", "side")}
    for i, pose in enumerate(frames):
        mask = np.asarray(keep(pose.bboxes), bool)
        _record(rec, i, select(pose.select(np.flatnonzero(mask)), i / fps), 4)
    data = {k: np.asarray(v) for k, v in rec.items()}
    data["time_s"] = data["frame"] / fps
    data["fps"] = fps
    data["frame_size"] = np.array(cam.size)
    rows = []
    for f in range(F):
        if np.isfinite(shuttle[f, 0]):
            rows.append((f, 1, int(round(shuttle[f, 0])), int(round(shuttle[f, 1]))))
        else:
            rows.append((f, 0, 0, 0))
    measured = [r[1] == 1 and f % 9 != 4 for f, r in enumerate(rows)]
    return data, calib, rows, measured


def stump(feature, thr, left, right, classes, features):
    """One tree of one split per class (like tests/test_hits._stump), as the JSON the models are saved in."""
    k = len(left)  # one logit for a binary model
    trees = []
    for j in range(k):
        trees.append({"feature": [features.index(feature), 0, 0], "threshold": [thr, 0, 0], "left": [1, 0, 0],
                      "right": [2, 0, 0], "value": [0.0, left[j], right[j]], "missing_left": [1, 0, 0], "leaf": [0, 1, 1]})
    return {"features": list(features), "classes": list(classes), "baseline": [0.0] * k if k > 1 else [0.0],
            "trees": [trees, [dict(t, value=[0.0, 0.5 * t["value"][1], -0.3 * t["value"][2]]) for t in trees]]}


def models():
    hit = stump("height_bh", 0.25, [-1.0, 2.0, 0.0], [1.0, -1.0, 0.0], H.CLASSES, H.FEATURES)
    side_doc = stump("along_out", 0.0, [-1.5], [1.5], ["near", "far"], H.SIDE_FEATURES)
    phys = stump("from_net_m", 2.5, [2.0, 1.0, 0.5, 0.0, -1.0, 0.0, -2.0], [-2.0, -0.5, 0.5, 0.0, 1.0, 0.5, 2.0],
                 ST.PHYSICS_CLASSES, ST.PHYSICS_FEATURES)
    return hit, side_doc, phys


def run_all(data, calib, rows, measured, per_side: int, use_models: bool, seed: int, with_physics: bool) -> dict:
    from badminton.tracking import track_players

    fps = float(data["fps"])
    frame_h, frame_w = float(data["frame_size"][1]), float(data["frame_size"][0])
    n = int(data["frame"][-1]) + 1
    xy = np.full((max(n, len(rows)), 2), np.nan)
    src = np.full(len(xy), "", dtype=object)
    for (f, v, x, y), m in zip(rows, measured):
        if v:
            xy[f] = (x, y)
            src[f] = "measured" if m else "interpolated"
    shuttle = H.drop_static(H.ShuttleTrack(xy, src))
    tracking = track_players(data, calib, per_side)
    players = H.player_signals(data, tracking, len(shuttle.xy))
    hit_doc, side_doc, phys_doc = models()
    out = {}
    variants = [("plain", H.Options())]
    if use_models:
        variants.append(("models", H.Options(model=H.HitClassifier(hit_doc),
                                             side_model=H.HitClassifier(side_doc, H.SIDE_FEATURES))))
        variants.append(("models_full", H.Options(classifier="full", model=H.HitClassifier(hit_doc),
                                                  side_model=H.HitClassifier(side_doc, H.SIDE_FEATURES))))
    hits = None
    for name, opts in variants:
        found = H.drop_lone_hits(H.detect_hits(shuttle, players, fps, frame_h, opts, frame_w, axis=H.court_axis(calib)), fps)
        found = H.refine_frames(found, shuttle, fps)
        out["hits_" + name] = H.hits_json(found, fps)["hits"]
        if hits is None:
            hits = found
    out["candidates"] = H.candidates(shuttle, players, fps, frame_h, H.Options())
    out["candidate_features"] = H.candidate_features(out["candidates"], shuttle, players, fps, frame_h, frame_w)
    out["side_features"] = H.side_features(out["candidates"], shuttle, players, fps, frame_h, H.court_axis(calib))
    out["signals"] = [{"id": p.id, "side": p.side, "body_h": p.body_h, "measured": p.measured} for p in players]

    rng = np.random.default_rng(seed)
    captured = {}

    def fake_bst(clips, _models):
        captured["clips"] = clips
        logits = rng.normal(0, 2.0, (len(clips), ST.N_CLASSES_FULL))
        p = np.exp(logits - logits.max(1, keepdims=True))
        p = np.round(p / p.sum(1, keepdims=True), 6)
        p /= p.sum(1, keepdims=True)
        captured["probs"] = p
        return p

    keep = ST.bst_probs
    ST.bst_probs = fake_bst
    try:
        hit_in = [{"frame": h["frame"], "player_id": h.get("player_id"), "side": h.get("side")} for h in hits]
        shuttle_px = np.where(np.isfinite(xy), xy, np.nan)
        phys = H.HitClassifier(phys_doc, ST.PHYSICS_FEATURES) if with_physics else None
        results = ST.classify_hits(data, tracking, hit_in, shuttle_px[:n], calib, [], fps, None, phys)
    finally:
        ST.bst_probs = keep
    out["bst_probs"] = captured.get("probs", np.zeros((0, ST.N_CLASSES_FULL)))
    out["clips"] = [{"pose": c.pose, "shuttle": c.shuttle, "pos": c.pos, "length": c.length, "ok_share": c.ok_share}
                    for c in captured.get("clips", [])]
    out["strokes"] = ST.strokes_json(results, fps)["strokes"]
    rallies = PT.judge_rallies(results, shuttle_px[:n], calib, fps, per_side == 1, data, tracking)
    out["points"] = PT.points_json(results, copy.deepcopy(rallies), fps, singles=per_side == 1)
    labels = [{"frame": results[-1]["frame"] + 3, "winner": "near", "note": ""}] if results else []
    if len(rallies) > 1:
        labels.append({"frame": rallies[0]["last_hit"]["frame"], "winner": "none", "note": ""})
    PT.apply_labels(rallies, labels, fps)
    out["labels"] = labels
    out["points_labelled"] = PT.points_json(results, rallies, fps, singles=per_side == 1)
    out["physics_model"] = phys_doc if with_physics else None
    out["hit_model"], out["side_model"] = hit_doc, side_doc
    return out


def skeleton_json(data) -> dict:
    return {k: data[k] for k in ("frame", "time_s", "valid", "bbox", "keypoints", "scores", "court_xy", "side")}


def match() -> dict:
    data, calib, rows, measured = match_scene()
    res = {"fps": float(data["fps"]), "frame_size": list(map(int, data["frame_size"])), "calibration": calib_json(calib),
           "players_per_side": 2, "skeleton": skeleton_json(data), "rows": rows, "measured": measured,
           **run_all(data, calib, rows, measured, 2, True, 5, True)}
    # the BST clips are most of the file: keep the first few, the count says how many there were
    res["clip_count"] = len(res["clips"])
    res["clips"] = res["clips"][:4]
    return res


def real(npz: str, csv_path: str, court: str, singles: bool) -> dict:
    import csv

    from badminton.tracking import load_npz

    data = load_npz(npz)
    calib = CourtCalibration.load(court)
    rows, measured = [], []
    with open(csv_path, newline="") as f:
        for r in csv.DictReader(f):
            v = int(float(r["Visibility"]))
            rows.append((int(r["Frame"]), v, int(float(r["X"])) if v else 0, int(float(r["Y"])) if v else 0))
            measured.append((r.get("Source") or "measured") == "measured")
    if singles:
        per_side = 1
    else:
        per_side = int(max(1, np.round(np.nanmax(data["valid"].sum(1)) / 2))) if len(data["valid"]) else 1
        per_side = min(per_side, 2)
    return {"fps": float(data["fps"]), "frame_size": list(map(int, data["frame_size"])),
            "calibration": json.loads(Path(court).read_text()), "players_per_side": per_side,
            "skeleton": skeleton_json(data), "rows": rows, "measured": measured,
            **run_all(data, calib, rows, measured, per_side, False, 7, per_side == 2)}


def main(argv=None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0] not in ("units", "scene", "match", "real"):
        print(__doc__)
        return 2
    kind = argv.pop(0)
    if kind == "units":
        res, out = units(), argv[0]
    elif kind == "scene":
        res, out = scene(), argv[0]
    elif kind == "match":
        res, out = match(), argv[0]
    else:
        flags = {a for a in argv if a.startswith("--")}
        pos = [a for a in argv if not a.startswith("--")]
        res, out = real(pos[0], pos[1], pos[2], "--singles" in flags), pos[3]
    Path(out).write_text(json.dumps(clean(res), ensure_ascii=False, separators=(",", ":")))
    print(f"已写入 {out}（{Path(out).stat().st_size / 1e6:.2f} MB）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
