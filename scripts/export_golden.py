"""Golden reference files for the iPhone port (ios/AnalysisKit).

The Swift code must give the same results as the Python pipeline for the same input. This
script runs the Python steps and writes their inputs and outputs as JSON, which the Swift
tests read and compare step by step (with tolerances).

  python scripts/export_golden.py units OUT.json
      small cases for each building block (NMS, SimCC decode, homography, lens, region,
      HSV histogram, thumbnails, scene cuts, Savitzky-Golay, Kalman, percentiles)
  python scripts/export_golden.py synthetic OUT.json
      a synthetic doubles match (4 players, bystanders, jumps, misses, a glitch) from raw
      detections through player selection, tracking, movement and positioning
  python scripts/export_golden.py singles OUT.json
      synthetic singles rally clips: edit cuts, a far jump smash, a bystander picked while
      the player is missed
  python scripts/export_golden.py real VIDEO ANALYSIS_DIR OUT.json [--singles] [--no-appearance]
      the same steps for a real recording, starting from step 1's <video>.skeleton.npz and
      the court.json in ANALYSIS_DIR (as the Mac node leaves them); with the video available
      the torso colours and edit cuts are computed from it as `badminton movement` does.
      Big: keep it out of git (the Swift tests look for it in $BADMINTON_GOLDEN_DIR).

The units and synthetic files are small and live in ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures.
Inputs are rounded before the Python code runs, so both sides see exactly the same numbers.
"""

from __future__ import annotations

import json
import math
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from badminton import movement, positioning, tracking  # noqa: E402
from badminton.court import MARKERS, NET_Y, CourtCalibration, detection_roi  # noqa: E402
from badminton.lens import Lens  # noqa: E402
from badminton.players import PlayerSelector  # noqa: E402
from badminton.pose import PoseResult  # noqa: E402


def clean(o):
    """numpy -> plain JSON (NaN -> null)."""
    if isinstance(o, dict):
        return {str(k): clean(v) for k, v in o.items() if not str(k).startswith("_")}
    if isinstance(o, (list, tuple)):
        return [clean(v) for v in o]
    if isinstance(o, np.ndarray):
        return clean(o.tolist())
    if isinstance(o, (np.bool_, bool)):
        return bool(o)
    if isinstance(o, (np.integer,)):
        return int(o)
    if isinstance(o, (float, np.floating)):
        return None if not math.isfinite(float(o)) else float(o)
    return o


def lcg_bytes(n: int, seed: int) -> np.ndarray:
    """Pseudo-random bytes the Swift test can make too: x = (1103515245 x + 12345) mod 2^31, byte = x >> 16."""
    out = np.empty(n, np.uint8)
    x = seed
    for i in range(n):
        x = (1103515245 * x + 12345) % (1 << 31)
        out[i] = (x >> 16) & 255
    return out


class Camera:
    """Pinhole camera behind the near baseline (tests/conftest.py)."""

    def __init__(self, pos=(3.05, -3.0, 3.0), target=(3.05, 7.5, 0.0), f=1050.0, size=(1920, 1080)):
        self.size = size
        self.K = np.array([[f, 0, size[0] / 2], [0, f, size[1] / 2], [0, 0, 1]])
        c = np.asarray(pos, float)
        fwd = np.asarray(target, float) - c
        fwd /= np.linalg.norm(fwd)
        right = np.cross(fwd, [0, 0, 1.0])
        right /= np.linalg.norm(right)
        down = np.cross(fwd, right)
        self.R = np.stack([right, down, fwd])
        self.c = c

    def project(self, xyz):
        p = np.atleast_2d(np.asarray(xyz, float))
        if p.shape[1] == 2:
            p = np.hstack([p, np.zeros((len(p), 1))])
        uv = ((p - self.c) @ self.R.T) @ self.K.T
        return uv[:, :2] / uv[:, 2:3]


LAYOUT = {0: (0, 1.62), 1: (-0.03, 1.66), 2: (0.03, 1.66), 3: (-0.07, 1.63), 4: (0.07, 1.63),
          5: (-0.2, 1.42), 6: (0.2, 1.42), 7: (-0.28, 1.12), 8: (0.28, 1.12), 9: (-0.3, 0.85),
          10: (0.3, 0.85), 11: (-0.13, 0.95), 12: (0.13, 0.95), 13: (-0.14, 0.5), 14: (0.14, 0.5),
          15: (-0.15, 0.07), 16: (0.15, 0.07)}


def fake_person(cam, x, y, lift=0.0, score=0.9, rng=None, noise_px=1.5):
    pts3 = np.array([(x + dx, y, lift + (z if j not in (15, 16) else 0.0)) for j, (dx, z) in LAYOUT.items()])
    kp = cam.project(pts3)
    if rng is not None:
        kp = kp + rng.normal(0, noise_px, kp.shape)
    sc = np.full(17, score) if rng is None else np.clip(score + rng.normal(0, 0.05, 17), 0, 1)
    x0, y0 = kp.min(0) - 8
    x1, y1 = kp.max(0) + 8
    return np.array([x0, y0, x1, y1]), kp, sc


def r3(a):
    return np.round(np.asarray(a, float), 3)


# --- units ------------------------------------------------------------------------------


def units() -> dict:
    from badminton.detector import nms, person_boxes
    from badminton.movement import kalman_smooth, savgol_coeffs, smooth_track
    from badminton.region import Region

    rng = np.random.default_rng(1)
    out: dict = {}

    # detector tail: boxes in model-input pixels, a few overlapping clusters
    centres = rng.uniform(50, 590, (6, 2))
    boxes, scores = [], []
    for c in centres:
        for _ in range(8):
            w, h = rng.uniform(30, 120, 2)
            cx, cy = c + rng.normal(0, 6, 2)
            boxes.append([cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2])
            scores.append(rng.uniform(0, 1))
    boxes, scores = r3(boxes), r3(scores)
    scores[3] = scores[5]  # a tie
    out["detector"] = {"boxes": boxes, "scores": scores, "ratio": 640 / 3840,
                       "nms_065": nms(boxes, scores, 0.65), "person_boxes": person_boxes(boxes, scores, 640 / 3840)}

    # SimCC decode with rtmlib's postprocess (float32 maps, as Core ML returns them)
    from rtmlib.tools.pose_estimation.post_processings import get_simcc_maximum
    from rtmlib.tools.pose_estimation.pre_processings import bbox_xyxy2cs, get_warp_matrix, top_down_affine

    # multiples of 1/64: exact in float16 and float32, short in JSON
    sx = (np.round(rng.normal(0, 1, (1, 17, 384)) * 64) / 64).astype(np.float32)
    sy = (np.round(rng.normal(0, 1, (1, 17, 512)) * 64) / 64).astype(np.float32)
    sx[0, 4] = -5  # a keypoint with no positive response: locs = -1
    sy[0, 4] = -5
    box = np.array([1510.25, 300.5, 1702.75, 790.0])
    center, scale = bbox_xyxy2cs(box, padding=1.25)
    _, scale2 = top_down_affine((192, 256), scale, center, np.zeros((8, 8, 3), np.uint8))
    warp = get_warp_matrix(center, scale2, 0, output_size=(192, 256))
    locs, vals = get_simcc_maximum(sx, sy)
    kp = locs / 2.0
    kp = kp / (192, 256) * scale2 + center - scale2 / 2
    out["simcc"] = {"simcc_x": sx[0].ravel().tolist(), "simcc_y": sy[0].ravel().tolist(), "box": box,
                    "center": center, "scale": scale2, "warp": warp, "keypoints": kp[0], "scores": vals[0]}

    # homography + lens: noisy clicks on a 4K frame through a barrel lens
    cam = Camera(size=(3840, 2160), f=2100.0)
    lens = Lens(0.06, -0.01)
    names = list(MARKERS)
    pts = cam.project([MARKERS[n] for n in names])
    pts = lens.distort(pts, (3840, 2160)) + rng.normal(0, 1.0, pts.shape)
    image_points = {n: tuple(map(float, r3(p))) for n, p in zip(names, pts)}
    calib = CourtCalibration(image_points, (3840, 2160), lens)
    probe = r3(rng.uniform([0, 0], [3840, 2160], (20, 2)))
    court_probe = r3(rng.uniform([-1, -2], [7.1, 15.4], (20, 2)))
    plain = CourtCalibration(dict(list(image_points.items())[:6]), (3840, 2160))
    out["calibration"] = {
        "image_points": [[n, list(p)] for n, p in image_points.items()], "frame_size": [3840, 2160],
        "lens": [0.06, -0.01], "H": calib.H, "reprojection_error_px": calib.reprojection_error_px,
        "probe_image": probe, "to_court": calib.to_court(probe), "probe_court": court_probe,
        "to_image": calib.to_image(court_probe), "roi": list(detection_roi(calib)),
        "plain_points": 6, "plain_H": plain.H, "plain_to_court": plain.to_court(probe), "plain_roi": list(detection_roi(plain)),
        "undistort": lens.undistort(probe, (3840, 2160)), "distort": lens.distort(probe, (3840, 2160)),
    }

    # analysis region
    region = Region.from_dict({"keep": [[[0.1, 0.2], [0.9, 0.15], [0.95, 0.95], [0.05, 0.9]]],
                               "drop": [[[0.4, 0.4], [0.6, 0.4], [0.5, 0.7]]]})
    uv = r3(rng.uniform(0, 1, (200, 2)))
    out["region"] = {"region": region.to_dict(), "uv": uv, "inside": region.contains(uv[:, 0], uv[:, 1])}

    # colour: HSV of every 8th colour cube corner, a torso histogram and thumbnails of LCG images
    import cv2

    cube = np.array([(b, g, r) for b in range(0, 256, 17) for g in range(0, 256, 51) for r in range(0, 256, 17)], np.uint8)
    hsv = cv2.cvtColor(cube[None], cv2.COLOR_BGR2HSV)[0]
    img = lcg_bytes(160 * 120 * 3, 7).reshape(120, 160, 3)
    img[30:90, 50:110] = (img[30:90, 50:110] // 4) + np.array([150, 40, 20], np.uint8)  # a blue-ish shirt
    kpts = np.full((17, 2), np.nan)
    kpts[[5, 6, 11, 12]] = [(55.3, 32.2), (104.8, 31.9), (60.1, 85.7), (99.4, 86.2)]
    sc = np.zeros(17)
    sc[[5, 6, 11, 12]] = 0.9
    box = tracking._torso_box(kpts, sc, img.shape)
    x0, y0, x1, y1 = box
    hsv_img = cv2.cvtColor(img, cv2.COLOR_BGR2HSV)
    h = cv2.calcHist([hsv_img[y0:y1, x0:x1]], [0, 1], None, [16, 8], [0, 180, 0, 256]).ravel()
    big = lcg_bytes(256 * 144 * 3, 11).reshape(144, 256, 3)
    odd = lcg_bytes(200 * 100 * 3, 13).reshape(100, 200, 3)
    thumb = lambda im: cv2.resize(cv2.cvtColor(im, cv2.COLOR_BGR2GRAY), (64, 36), interpolation=cv2.INTER_AREA)
    thumbs = np.round(rng.uniform(90, 110, (12, 36, 64))).astype(np.float32)
    thumbs[7] += 80  # an edit cut
    out["colour"] = {"cube_bgr": cube, "cube_hsv": hsv, "image_seed": 7, "image_size": [160, 120],
                     "shirt": [50, 30, 110, 90], "torso_keypoints": kpts, "torso_scores": sc, "torso_box": list(box),
                     "hist": (h / max(h.sum(), 1e-6)).astype(np.float32),
                     "thumb_big": thumb(big), "thumb_odd": thumb(odd),
                     "thumbs": thumbs, "scene_cuts": tracking.scene_cuts(thumbs)}

    # smoothing
    t = np.arange(60) / 30
    xy = np.stack([1 + 2 * t + 0.1 * np.sin(9 * t), 3 + 0.5 * t ** 2], 1) + rng.normal(0, 0.05, (60, 2))
    xy[20:23] = np.nan
    xy = r3(xy)
    cov = np.tile(np.array([[0.004, 0.001], [0.001, 0.02]]), (60, 1, 1))
    cov[40:44] = np.nan
    sg = smooth_track(xy, t)
    km = kalman_smooth(xy, t, cov)
    vals = r3(rng.normal(0, 1, 37))
    out["smoothing"] = {"t": t, "xy": xy, "cov": cov, "savgol_pos": sg[0], "savgol_vel": sg[1],
                        "kalman_pos": km[0], "kalman_vel": km[1], "coeffs_15_2_0": savgol_coeffs(15, 2, 0),
                        "coeffs_15_2_1": savgol_coeffs(15, 2, 1),
                        "values": vals, "percentiles": {str(q): float(np.percentile(vals, q)) for q in (0, 10, 33.3, 50, 80, 90, 100)}}

    # the pixels in front of the models: rtmlib's letterbox resize and pose crop (no rng: added last)
    import base64

    from rtmlib.tools.pose_estimation.pre_processings import bbox_xyxy2cs

    b64 = lambda a: base64.b64encode(np.ascontiguousarray(a, np.uint8).tobytes()).decode()
    src = lcg_bytes(400 * 230 * 3, 17).reshape(230, 400, 3)
    resize = []
    for roi, size in (((0, 0, 400, 230), (160, 92)), ((13, 7, 391, 223), (160, 91)), ((0, 0, 400, 230), (200, 115)),
                      ((0, 0, 399, 228), (133, 76))):
        x0, y0, x1, y1 = roi
        resize.append({"roi": list(roi), "size": list(size),
                       "bgr": b64(cv2.resize(src[y0:y1, x0:x1], size, interpolation=cv2.INTER_LINEAR))})
    warps = []
    for box in ((150.5, 40.25, 230.75, 200.5), (330.0, 120.0, 420.0, 260.0), (-12.0, -5.5, 60.0, 90.0)):
        center, scale = bbox_xyxy2cs(np.array(box), padding=1.25)
        crop, scale2 = top_down_affine((96, 128), scale, center, src)
        warps.append({"box": list(box), "center": center, "scale": scale2, "bgr": b64(crop)})
    out["image_ops"] = {"seed": 17, "size": [400, 230], "resize": resize, "warp_size": [96, 128], "warp": warps}
    return out


# --- a whole synthetic match ---------------------------------------------------------------


def path(keys, t):
    kt, kx, ky = np.array(keys, float).T
    return np.stack([np.interp(t, kt, kx), np.interp(t, kt, ky)], 1)


def synthetic(seconds: float = 20.0, fps: float = 15.0) -> dict:
    """Doubles rally - pause - rally, with everything step 1 sees in practice: shuffled order,
    a waiting player behind the baseline, someone on the next court, misses, a jump smash,
    a low-confidence ghost and a short identity glitch."""
    rng = np.random.default_rng(5)
    cam = Camera()
    names6 = ["near_left_corner", "near_right_corner", "far_right_corner", "far_left_corner",
              "near_short_service_left", "near_short_service_right"]
    marker_px = {n: tuple(map(float, r3(cam.project([MARKERS[n]])[0] + rng.normal(0, 0.7, 2)))) for n in names6}
    calib = CourtCalibration(marker_px, cam.size)
    F = int(seconds * fps)
    t = np.arange(F) / fps
    wob = 0.4 * np.stack([np.sin(6.3 * t), np.cos(4.7 * t)], 1)
    pause = (t > 8.5) & (t < 12.0)  # dead time: everyone walks slowly
    wob[pause] *= 0.05
    a = path([(0, 3.05, 5.2), (3, 3.05, 5.4), (3.6, 3.2, 1.8), (8, 3.2, 1.6), (12, 1.6, 3.0), (16, 1.5, 3.0), (16.6, 4.5, 3.2), (20, 4.6, 3.1)], t) + wob
    b = path([(0, 3.1, 1.6), (3, 3.1, 1.6), (3.6, 2.9, 5.1), (8, 2.9, 5.3), (12, 4.6, 3.0), (16, 4.6, 3.0), (16.6, 1.6, 2.8), (20, 1.5, 2.8)], t) - wob
    c = path([(0, 1.5, 10.0), (20, 1.7, 10.4)], t) + wob[::-1]
    d = path([(0, 4.6, 10.2), (20, 4.4, 9.6)], t) - 0.8 * wob
    lift = np.zeros(F)
    jump = (t >= 5.0) & (t <= 5.5)
    lift[jump] = 0.6 * np.sin(np.pi * (t[jump] - 5.0) / 0.5)  # player a jump smash
    frames = []
    for i in range(F):
        people = []
        if not (6.0 <= t[i] < 6.4):  # a missed a for a while
            people.append((*a[i], lift[i], 0.9))
        people.append((*b[i], 0.0, 0.9))
        if not (13.0 <= t[i] < 14.5):  # far player c missed long (track breaks)
            people.append((*c[i], 0.0, 0.85))
        people.append((*d[i], 0.0, 0.85))
        people.append((3.0 + 0.05 * np.sin(t[i]), -2.6, 0.0, 0.8))  # waiting player behind our baseline
        people.append((8.2, 4.0 + 0.3 * np.sin(t[i]), 0.0, 0.8))  # next court
        if i % 23 == 5:
            people.append((5.5, 8.0, 0.0, 0.2))  # low-confidence ghost
        if 17.2 <= t[i] < 17.4:
            people[0] = (5.9, 0.2, 0.0, 0.9)  # glitch: someone else picked in a's place
        rng.shuffle(people)
        dets = [fake_person(cam, x, y, lift=l, score=s, rng=rng) for x, y, l, s in people]
        frames.append(PoseResult(r3([d_[0] for d_ in dets]).reshape(-1, 4), r3([d_[1] for d_ in dets]).reshape(-1, 17, 2),
                                 r3([d_[2] for d_ in dets]).reshape(-1, 17)))

    # step 1: player selection, recorded like pipeline._record
    select = PlayerSelector(calib, 2)
    keep = select.box_filter()
    P = 4
    rec = {k: [] for k in ("frame", "valid", "bbox", "keypoints", "scores", "court_xy", "side")}
    kept_by_filter = []
    from badminton.pipeline import _record

    for i, pose in enumerate(frames):
        mask = np.asarray(keep(pose.bboxes), bool) if len(pose) else np.zeros(0, bool)
        kept_by_filter.append(mask)
        players = select(pose.select(np.flatnonzero(mask)), (2 * i) / (2 * fps))
        _record(rec, 2 * i, players, P)
    data = {k: np.asarray(v) for k, v in rec.items()}
    data["time_s"] = data["frame"] / (2 * fps)

    # appearance: one colour per player (float32 histograms), unknown at times
    colours = {}
    D = 8  # the tracker takes any length; the real ones are 16 x 8 = 128
    feats = np.full((F, P, D), np.nan, np.float32)
    truth = [a, b, c, d]
    for i in range(F):
        for p in np.flatnonzero(data["valid"][i]):
            k = int(np.argmin([np.hypot(*(data["court_xy"][i, p] - tr_[i])) for tr_ in truth]))
            if (i + p) % 11 == 0:
                continue  # torso not visible
            base = colours.setdefault(k, rng.dirichlet(np.ones(D)))
            hist = np.clip(base + rng.normal(0, 0.01, D), 0, None)
            feats[i, p] = np.round(hist / hist.sum() * 256) / 256  # exact in float32, short in JSON
    return {"calibration": {"image_points": [[n, list(v)] for n, v in marker_px.items()], "frame_size": list(cam.size)},
            "fps": 2 * fps, "raw": [{"bboxes": p.bboxes, "keypoints": p.keypoints, "scores": p.scores} for p in frames],
            "box_filter": kept_by_filter, **run_steps(data, calib, 2, feats, None, keep_pose=False)}


def singles_edit(seconds: float = 24.0, fps: float = 15.0) -> dict:
    """Singles, recorded as rally clips: edit cuts where everyone jumps to a new place (the
    tracker must take the players up again), a far jump smash that lifts the feet off the
    court, the waiting player behind our baseline picked while ours is missed, and a
    one-frame identity glitch. No torso colours."""
    rng = np.random.default_rng(9)
    cam = Camera(pos=(3.05, -2.5, 2.6))
    names = ["near_left_corner", "near_right_corner", "far_right_corner", "far_left_corner",
             "net_left", "net_right", "near_short_service_center", "far_short_service_center"]
    marker_px = {n: tuple(map(float, r3(cam.project([MARKERS[n]])[0] + rng.normal(0, 0.6, 2)))) for n in names}
    calib = CourtCalibration(marker_px, cam.size)
    F = int(seconds * fps)
    t = np.arange(F) / fps
    wob = 0.5 * np.stack([np.sin(5.1 * t), np.cos(3.7 * t)], 1)
    near = path([(0, 2.0, 2.0), (7.9, 4.0, 1.5), (8.0, 1.0, 4.5), (16, 3.0, 3.0), (16.1, 5.0, 0.8), (24, 2.0, 2.2)], t) + wob
    far = path([(0, 3.0, 11.0), (7.9, 2.0, 12.0), (8.0, 5.0, 9.0), (16, 3.5, 11.5), (16.1, 1.0, 12.6), (24, 3.0, 11.0)], t) - wob
    near[(t >= 19.0) & (t < 19.3)] += (1.5, 0.0)  # pose glitch: there and back -> an island
    near[t >= 21.5] += (1.5, 0.0)  # a step that is too fast and stays -> speed outliers
    lift = np.zeros(F)
    j = (t >= 12.0) & (t <= 12.6)
    lift[j] = 0.9 * np.sin(np.pi * (t[j] - 12.0) / 0.6)
    frames = []
    for i in range(F):
        people = []
        if not (4.0 <= t[i] < 5.0):
            people.append((*near[i], 0.0, 0.9))
        people.append((*far[i], lift[i], 0.85))
        people.append((2.5 + 0.02 * np.sin(3 * t[i]), -1.6, 0.0, 0.85))  # waiting behind the near baseline
        if abs(t[i] - 20.0) < 0.5 / fps:
            people[-1] = (5.8, 6.0, 0.0, 0.95)  # one frame: someone at the net post instead
        rng.shuffle(people)
        dets = [fake_person(cam, x, y, lift=l, score=s, rng=rng) for x, y, l, s in people]
        frames.append(PoseResult(r3([d_[0] for d_ in dets]).reshape(-1, 4), r3([d_[1] for d_ in dets]).reshape(-1, 17, 2),
                                 r3([d_[2] for d_ in dets]).reshape(-1, 17)))
    select = PlayerSelector(calib, 1)
    keep = select.box_filter()
    from badminton.pipeline import _record

    rec = {k: [] for k in ("frame", "valid", "bbox", "keypoints", "scores", "court_xy", "side")}
    kept_by_filter = []
    for i, pose in enumerate(frames):
        mask = np.asarray(keep(pose.bboxes), bool) if len(pose) else np.zeros(0, bool)
        kept_by_filter.append(mask)
        _record(rec, 2 * i, select(pose.select(np.flatnonzero(mask)), (2 * i) / (2 * fps)), 4)
    data = {k: np.asarray(v) for k, v in rec.items()}
    data["time_s"] = data["frame"] / (2 * fps)
    cuts = np.zeros(F, bool)
    cuts[int(16.1 * fps)] = True  # this cut is known (as from --cuts); the one at 8 s must be found
    # one shirt colour per player, known only after 10 s: then the shirt vouches for jumps
    # too fast to be run, and the glitch rules behind the tracker have to remove them
    shirts = {0: np.array([0.5, 0.25, 0.125, 0.125]), 1: np.array([0.125, 0.125, 0.25, 0.5])}
    feats = np.full((F, 4, 4), np.nan, np.float32)
    for i in np.flatnonzero(t >= 10.0):
        for p in np.flatnonzero(data["valid"][i]):
            feats[i, p] = shirts[int(data["side"][i, p])]
    return {"calibration": {"image_points": [[n, list(v)] for n, v in marker_px.items()], "frame_size": list(cam.size)},
            "fps": 2 * fps, "players_per_side_select": 1,
            "raw": [{"bboxes": p.bboxes, "keypoints": p.keypoints, "scores": p.scores} for p in frames],
            "box_filter": kept_by_filter, **run_steps(data, calib, 1, feats, cuts, keep_pose=False)}


def run_steps(data: dict, calib, per_side: int, feats, cuts, keep_pose: bool = True) -> dict:
    tr = tracking.track_players(data, calib, per_side, feats, cuts=cuts)
    res = movement.analyse(tr)
    reps = positioning.analyse_pairs(tr, res["_in_play"])
    return {
        # without keep_pose the keypoints are left out: the Swift test makes them from "raw" itself
        "skeleton": {k: data[k] for k in ("frame", "time_s", "valid", "bbox", "keypoints", "scores", "court_xy", "side")
                     if keep_pose or k not in ("keypoints", "scores")},
        "players_per_side": per_side,
        "features": None if feats is None else feats,
        "cuts_in": None if cuts is None else cuts,
        "tracking": {"cuts": tr.cuts, "tracks": [
            {"id": t.id, "side": t.side, "raw_xy": t.raw_xy, "xy": t.xy, "seen": t.seen, "airborne": t.airborne,
             "det_index": t.det_index, "meas_cov": t.meas_cov} for t in tr.tracks]},
        "movement": movement.json_ready(res), "in_play": res["_in_play"],
        "smoothed": [{"pos": p, "vel": v} for p, v in res["_smoothed"]],
        "positioning": [positioning.json_ready(r) for r in reps],
        "positioning_summary": [positioning.summary_lines(r) for r in reps],
    }


def real(video: str, analysis_dir: str, singles: bool, appearance: bool) -> dict:
    from badminton.cli import main  # noqa: F401  (same package state as the CLI)

    video_p = Path(video)
    d = Path(analysis_dir)
    npz = next(iter(d.glob("*.skeleton.npz")))
    data = tracking.load_npz(npz)
    court = video_p.with_suffix(".court.json")
    if not court.exists():
        court = next(iter(list(d.glob("*.court.json")) + list(video_p.parent.glob("*.court.json"))))
    calib = CourtCalibration.load(court)
    if singles:
        per_side = 1
    else:
        counts = [max(((data["side"][i] == s) & data["valid"][i]).sum() for s in (0, 1)) for i in range(len(data["valid"]))]
        per_side = min(2, max(1, int(np.percentile(counts, 90)) if counts else 2))
    feats, cuts = (None, None)
    if appearance and video_p.exists():
        feats, cuts = tracking.video_features(video_p, data)
    out = {"calibration": json.loads(court.read_text()), "fps": float(np.asarray(data["fps"])),
           "frame_size": np.asarray(data["frame_size"]).tolist(), **run_steps(data, calib, per_side, feats, cuts)}
    names = d / f"{video_p.stem}.players.json"
    if names.exists():
        out["names"] = json.loads(names.read_text())
    return out


def main(argv=None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0] not in ("units", "synthetic", "singles", "real"):
        print(__doc__)
        return 2
    kind = argv.pop(0)
    if kind == "units":
        res, out = units(), argv[0]
    elif kind == "synthetic":
        res, out = synthetic(), argv[0]
    elif kind == "singles":
        res, out = singles_edit(), argv[0]
    else:
        flags = {a for a in argv if a.startswith("--")}
        pos = [a for a in argv if not a.startswith("--")]
        res, out = real(pos[0], pos[1], "--singles" in flags, "--no-appearance" not in flags), pos[2]
    Path(out).write_text(json.dumps(clean(res), ensure_ascii=False, separators=(",", ":")))
    print(f"已写入 {out}（{Path(out).stat().st_size / 1e6:.2f} MB）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
