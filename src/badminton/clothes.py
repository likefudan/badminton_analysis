"""What each player wears, in words a person would use: 白衣黑短裤白鞋.

For every detected person we look at four parts of the body, found from the pose keypoints:
the torso (shoulders to hips), the thighs (shorts or trousers), the shins (bare skin = short
bottoms) and the shoes (just below the ankles). The pixels of each part are put into a small
set of colour names (black, white, grey, red, ...) plus "skin"; the result per detection is a
(4 parts, NAMES + 1) histogram, saved with the skeleton data as `clothes`.

Over a whole video these histograms say who the players are (identity.py) and describe them.

Light: under a warm (yellow) hall light a light-grey shirt comes out brown or yellow. The white
court lines show how strong the cast is (white_reference), and the pixels are corrected with
it (balance_gains) before they are named. White vs grey is judged against the lines'
brightness, not a fixed level.
"""

from __future__ import annotations

from pathlib import Path

import numpy as np

NAMES = ("黑", "白", "灰", "红", "橙", "黄", "绿", "蓝", "紫", "粉", "棕")
NC = len(NAMES)
SKIN = NC  # extra histogram bin
PARTS = ("torso", "thigh", "shin", "shoe")
L_SH, R_SH, L_HIP, R_HIP, L_KN, R_KN, L_AN, R_AN = 5, 6, 11, 12, 13, 14, 15, 16
KPT_THR = 0.3
DEFAULT_WHITE = 200.0


# --- pixels to colour names ------------------------------------------------------------


def name_pixels(hsv: np.ndarray, floor: tuple | None = None, white_ref: float = DEFAULT_WHITE) -> np.ndarray:
    """(N,) colour index per HSV pixel (OpenCV ranges): 0..NC-1 a name, NC skin, -1 floor."""
    hsv = np.asarray(hsv).reshape(-1, 3)
    h, s, v = hsv[:, 0].astype(int), hsv[:, 1].astype(int), hsv[:, 2].astype(int)
    out = np.full(len(h), -1)
    dark = v < max(50, 0.25 * white_ref)
    grey = (s < 45) | ((s < 70) & (v < 90))
    out[grey & (v >= 0.78 * white_ref)] = 1
    out[grey & (v < 0.78 * white_ref)] = 2
    chrom = ~grey & ~dark
    hb = np.select([h <= 7, h <= 19, h <= 33, h <= 85, h <= 128, h <= 150, h <= 164], [3, 4, 5, 6, 7, 8, 9], 3)
    hb = np.where((hb == 4) & (v < 150), 10, hb)  # dark orange is brown
    hb = np.where((hb == 9) & (v < 140), 8, hb)  # dark pink-purple is purple
    hb = np.where((hb == 3) & (h >= 160) & (v >= 170) & (s >= 90), 9, hb)  # bright magenta-red: hot pink
    hb = np.where((hb == 3) & (s < 110) & (v > 170), 9, hb)  # pale red: pink
    out[chrom] = hb[chrom]
    dark_col = dark & (s >= 150) & (v >= 30)  # navy, maroon: dark but clearly coloured
    out[dark_col] = hb[dark_col]
    out[dark & ~dark_col] = 0
    skin = (h <= 22) & (s >= 35) & (s <= 175) & (v >= 80)
    out[skin & chrom] = SKIN
    if floor is not None:
        fh, fs, fv = floor
        dh = np.minimum(np.abs(h - fh), 180 - np.abs(h - fh))
        out[(dh < 10) & (np.abs(s - fs) < 60) & (np.abs(v - fv) < 60)] = -1
    return out


def _to_hsv(bgr: np.ndarray, gains) -> np.ndarray:
    import cv2

    px = np.asarray(bgr, np.float32).reshape(-1, 1, 3)
    if gains is not None:
        px = px * np.asarray(gains, np.float32)
    return cv2.cvtColor(np.clip(px, 0, 255).astype(np.uint8), cv2.COLOR_BGR2HSV).reshape(-1, 3)


def white_reference(frame: np.ndarray, calib) -> np.ndarray | None:
    """(3,) BGR colour of the white court lines: the brightest pixel within 4 px of points sampled
    along every line, median over the points. None when too few lines are in the picture."""
    from .court import court_lines

    H, W = frame.shape[:2]
    vals = []
    for a, b in court_lines():
        for x, y in calib.to_image(np.linspace(a, b, 25)):
            xi, yi = int(round(x)), int(round(y))
            if 4 <= xi < W - 4 and 4 <= yi < H - 4:
                patch = frame[yi - 4:yi + 5, xi - 4:xi + 5].reshape(-1, 3).astype(float)
                vals.append(patch[np.argmax(patch.sum(1))])
    return np.median(np.array(vals), 0) if len(vals) > 20 else None


def balance_gains(white_bgr) -> np.ndarray | None:
    """Channel gains that make the court lines neutral, only for a warm light cast (red well
    above blue); None otherwise."""
    b, g, r = np.asarray(white_bgr, float)
    if r / max(b, 1.0) < 1.15:
        return None
    return np.clip(np.mean([b, g, r]) / np.maximum([b, g, r], 1.0), 0.6, 1.6)


class Light:
    """The colour correction of one video, fixed from its first frame with court lines."""

    def __init__(self):
        self.gains = None
        self.white = DEFAULT_WHITE
        self.done = False

    def update(self, frame: np.ndarray, calib) -> None:
        if self.done or calib is None:
            return
        ref = white_reference(frame, calib)
        if ref is None:
            return
        self.gains = balance_gains(ref)
        self.white = float(np.mean(ref) if self.gains is not None else np.max(ref))
        self.done = True


# --- body parts ----------------------------------------------------------------------------


def _clip_pts(pts: np.ndarray, shape) -> np.ndarray:
    pts = np.round(pts).astype(int).reshape(-1, 2)
    H, W = shape[:2]
    ok = (pts[:, 0] >= 0) & (pts[:, 0] < W) & (pts[:, 1] >= 0) & (pts[:, 1] < H)
    return pts[ok]


def _strip(a, b, half_w, t0, t1, n=7, m=5) -> np.ndarray | None:
    """Grid of points along segment a->b (fractions t0..t1), half_w px to each side."""
    d = b - a
    L = float(np.hypot(*d))
    if L < 2:
        return None
    u = d / L
    perp = np.array([-u[1], u[0]])
    ts = np.linspace(t0, t1, n)
    ws = np.linspace(-half_w, half_w, m)
    return a[None, None] + ts[:, None, None] * d[None, None] + ws[None, :, None] * perp[None, None]


def _quad(pts, shrink=0.25, n=9) -> np.ndarray:
    """Grid inside the quadrilateral pts (lsh, rsh, rhip, lhip), shrunk towards its centre."""
    c = pts.mean(0)
    q = c + (pts - c) * (1 - shrink)
    u = np.linspace(0, 1, n)
    top = q[0][None] + u[:, None] * (q[1] - q[0])[None]
    bot = q[3][None] + u[:, None] * (q[2] - q[3])[None]
    return top[:, None] + u[None, :, None] * (bot - top)[:, None]


def part_points(kp: np.ndarray, sc: np.ndarray) -> dict:
    """Image points to look at for each part (None where the keypoints are not seen)."""
    ok = sc >= KPT_THR
    out = {p: None for p in PARTS}
    if ok[[L_SH, R_SH, L_HIP, R_HIP]].all():
        out["torso"] = _quad(kp[[L_SH, R_SH, R_HIP, L_HIP]])
    hipw = float(np.hypot(*(kp[L_HIP] - kp[R_HIP]))) if ok[[L_HIP, R_HIP]].all() else None
    legs = {"thigh": [], "shin": [], "shoe": []}
    for hip, kn, an in ((L_HIP, L_KN, L_AN), (R_HIP, R_KN, R_AN)):
        if ok[hip] and ok[kn]:
            thigh = float(np.hypot(*(kp[kn] - kp[hip])))
            w = 0.18 * (hipw if hipw else 0.5 * thigh)
            legs["thigh"].append(_strip(kp[hip], kp[kn], max(1.0, w), 0.15, 0.75))
        if ok[kn] and ok[an]:
            shin = float(np.hypot(*(kp[an] - kp[kn])))
            legs["shin"].append(_strip(kp[kn], kp[an], max(1.0, 0.08 * shin), 0.3, 0.8))
            legs["shoe"].append(_strip(kp[an], kp[an] + 0.3 * (kp[an] - kp[kn]), max(1.0, 0.09 * shin), 0.15, 0.6, 4, 5))
    for k, lst in legs.items():
        lst = [p.reshape(-1, 2) for p in lst if p is not None]
        if lst:
            out[k] = np.concatenate(lst)
    return out


def floor_points(boxes: np.ndarray) -> np.ndarray:
    """Points on the floor beside each person's feet."""
    pts = []
    for x0, y0, x1, y1 in np.asarray(boxes, float).reshape(-1, 4):
        w, y = x1 - x0, y1 - 0.02 * (y1 - y0)
        pts += [(x0 - 0.6 * w, y), (x1 + 0.6 * w, y)]
    return np.array(pts, float).reshape(-1, 2)


def frame_clothes(frame: np.ndarray, boxes: np.ndarray, keypoints: np.ndarray, scores: np.ndarray,
                  light: Light) -> np.ndarray:
    """(N, 4, NC+1) float32 histograms for the N people of one frame; NaN for parts not seen."""
    n = len(boxes)
    out = np.full((n, len(PARTS), NC + 1), np.nan, np.float32)
    if n == 0:
        return out
    fp = _clip_pts(np.clip(floor_points(boxes), [0, 0], [frame.shape[1] - 1, frame.shape[0] - 1]), frame.shape)
    floor = None
    if len(fp):
        floor = tuple(int(v) for v in np.median(_to_hsv(frame[fp[:, 1], fp[:, 0]], light.gains), 0))
    for i in range(n):
        for j, pts in enumerate(part_points(np.asarray(keypoints[i], float), np.asarray(scores[i], float)).values()):
            if pts is None:
                continue
            pts = _clip_pts(pts, frame.shape)
            if len(pts) == 0:
                continue
            idx = name_pixels(_to_hsv(frame[pts[:, 1], pts[:, 0]], light.gains), floor, light.white)
            idx = idx[idx >= 0]
            if len(idx) >= 4:
                out[i, j] = np.bincount(idx, minlength=NC + 1) / len(idx)
    return out


def video_clothes(video: str | Path, data: dict, calib=None, every: int = 3) -> np.ndarray:
    """(F, P, 4, NC+1) float32 clothes for a skeleton .npz made before they were recorded:
    every `every`-th processed frame (NaN for the others)."""
    from .video import read_frames

    F, P = data["valid"].shape
    out = np.full((F, P, len(PARTS), NC + 1), np.nan, np.float32)
    want = {int(data["frame"][i]): i for i in range(0, F, every)}
    if not want:
        return out
    light = Light()
    start, stop = min(want), max(want) + 1
    for fidx, img in read_frames(video, start, stop - start):
        i = want.get(fidx)
        if i is None:
            continue
        light.update(img, calib)
        v = np.flatnonzero(data["valid"][i])
        out[i, v] = frame_clothes(img, data["bbox"][i, v], data["keypoints"][i, v], data["scores"][i, v], light)
    return out


def add_to_npz(npz_path: str | Path, video: str | Path, calib=None, every: int = 3) -> np.ndarray:
    """Compute clothes for an older skeleton .npz and save them into it."""
    from .tracking import load_npz

    data = load_npz(npz_path)
    if "clothes" in data:
        return data["clothes"]
    data["clothes"] = video_clothes(video, data, calib, every)
    tmp = Path(str(npz_path) + ".tmp.npz")
    np.savez_compressed(tmp, **data)
    tmp.replace(npz_path)
    return data["clothes"]


# --- words ---------------------------------------------------------------------------------


def _colour(h, light_grey: bool = True) -> str | None:
    if h is None or not np.isfinite(h).all() or h[:NC].sum() <= 0:
        return None
    c = np.asarray(h[:NC], float) / h[:NC].sum()
    order = np.argsort(-c, kind="stable")  # ties: the first name (the same on every machine)
    if {NAMES[order[0]], NAMES[order[1]]} == {"白", "灰"} and c[order[1]] >= 0.3:
        return "浅灰" if light_grey else "白"
    return NAMES[order[0]]


def describe(proto: np.ndarray, colours: dict | None = None) -> str:
    """Words for one player from their (4, NC+1) clothes histogram averaged over the video:
    白衣黑短裤白鞋. White and grey shown together become 浅灰 (shoes: 白). `colours` overrides
    the colour of some parts ({part index: name})."""
    proto = np.asarray(proto, float)
    top, bottom, shin, shoe = (_colour(proto[j], light_grey=j < 3) for j in range(4))
    colours = colours or {}
    top, bottom, shoe = colours.get(0, top), colours.get(1, bottom), colours.get(3, shoe)
    long_ = None
    if np.isfinite(proto[2]).all():
        skin = proto[2][NC]
        long_ = bool(skin < 0.1 or (skin < 0.35 and shin is not None and shin == _colour(proto[1])))
    words = f"{top or '?'}衣{bottom or '?'}" + ("长裤" if long_ else "短裤" if long_ is not None else "裤")
    if shoe:
        words += f"{shoe}鞋"
    return words


def describe_apart(a: np.ndarray, b: np.ndarray) -> tuple[str, str]:
    """Words for two people that come out the same with describe(): on the part (top, bottom or
    shoes) where they differ most, each gets the colour they have more of than the other."""
    wa, wb = describe(a), describe(b)
    if wa != wb:
        return wa, wb
    a, b = np.asarray(a, float), np.asarray(b, float)
    best = None
    for j in (0, 1, 3):
        if not (np.isfinite(a[j]).all() and np.isfinite(b[j]).all()):
            continue
        diff = a[j, :NC] / max(a[j, :NC].sum(), 1e-9) - b[j, :NC] / max(b[j, :NC].sum(), 1e-9)
        ca, cb = int(np.argmax(diff)), int(np.argmin(diff))
        if ca != cb and (best is None or diff[ca] - diff[cb] > best[0]):
            best = (diff[ca] - diff[cb], j, NAMES[ca], NAMES[cb])
    if best is None:
        return wa, wb
    _, j, ca, cb = best
    return describe(a, {j: ca}), describe(b, {j: cb})
