"""Golden reference for the iPhone port of clothes.py and identity.py (ios/AnalysisKit
Clothes.swift, Identity.swift).

  python scripts/export_golden_identity.py fixtures OUT.json

Writes:
  * pixels: colour names of pseudo-random pixels (export_golden.lcg_bytes) with and without the
    warm-light gains, a floor colour and the white reference;
  * pictures: people drawn on a rendered court (plain light, warm light, no court calibration):
    the white reference of the lines, the gains, and every person's clothes and words;
  * words / apart / distance: describe, describe_apart and clothes_distance on random clothes;
  * matches: the synthetic doubles match of export_golden.synthetic (the Swift test makes its
    skeleton from synthetic.json) with clothes for everyone in the picture, tracked with them:
    the tracks, their words and the report per half. One match has a far pair dressed alike.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(ROOT / "scripts"))

from export_golden import (
    Camera,
    clean,
    fake_person,
    lcg_bytes,
    r3,
    render_court,
    rle,
    synthetic_match,
)

from badminton import clothes as C
from badminton import identity as I
from badminton import tracking
from badminton.court import MARKERS, CourtCalibration

BLACK, WHITE, GREY, RED, ORANGE, YELLOW, GREEN, BLUE, PURPLE, PINK, BROWN, SKIN = range(12)


def pixels() -> dict:
    n = 6000
    bgr = lcg_bytes(3 * n, 77).reshape(n, 3)
    cases = []
    for gains, floor, white in ((None, None, 200.0), ([0.9, 1.0, 1.25], (40, 120, 140), 231.5),
                                (None, (60, 100, 150), 160.0), ([1.3, 1.1, 0.7], None, 250.0)):
        hsv = C._to_hsv(bgr, None if gains is None else np.array(gains))
        cases.append({"gains": gains, "floor": floor, "white": white, "hsv": hsv.ravel(),
                      "names": C.name_pixels(hsv, floor, white)})
    return {"n": n, "seed": 77, "cases": cases}


# BGR colours to draw clothes with
COL = {"white": (240, 240, 240), "black": (25, 25, 25), "red": (40, 40, 200), "blue": (170, 70, 20),
       "skin": (120, 160, 215), "grey": (150, 150, 150), "navy": (95, 30, 10), "lightgrey": (205, 205, 205),
       "yellow": (30, 210, 230)}


def draw_person(img, kp, top, bottom, shin, shoe):
    import cv2

    k = np.asarray(kp)
    cv2.fillConvexPoly(img, np.round(k[[5, 6, 12, 11]]).astype(np.int32), COL[top])
    hipw = float(np.hypot(*(k[11] - k[12])))
    for hip, kn, an in ((11, 13, 15), (12, 14, 16)):
        th = max(2, int(0.5 * hipw))
        cv2.line(img, tuple(np.round(k[hip]).astype(int)), tuple(np.round(k[kn]).astype(int)), COL[bottom], th)
        cv2.line(img, tuple(np.round(k[kn]).astype(int)), tuple(np.round(k[an]).astype(int)), COL[shin], max(2, int(0.35 * hipw)))
        tip = k[an] + 0.35 * (k[an] - k[kn])
        cv2.line(img, tuple(np.round(k[an]).astype(int)), tuple(np.round(tip).astype(int)), COL[shoe], max(2, int(0.4 * hipw)))


def pictures() -> list:
    cam = Camera()
    marker_px = {n: tuple(map(float, r3(cam.project([MARKERS[n]])[0]))) for n in
                 ["near_left_corner", "near_right_corner", "far_right_corner", "far_left_corner",
                  "near_short_service_left", "near_short_service_right"]}
    calib = CourtCalibration(marker_px, cam.size)
    people = [((1.6, 2.2), ("red", "blue", "skin", "white")), ((4.4, 3.4), ("white", "black", "black", "black")),
              ((2.0, 10.5), ("lightgrey", "lightgrey", "skin", "white")), ((4.2, 9.8), ("navy", "black", "skin", "yellow"))]
    rng = np.random.default_rng(3)
    base = render_court(cam)
    boxes, kps, scs = [], [], []
    for (x, y), dress in people:
        box, kp, sc = fake_person(cam, x, y, rng=rng, noise_px=0.5)
        box, kp, sc = r3(box), r3(kp), r3(sc)
        sc[3] = 0.1  # an ear not seen: nothing needs it
        draw_person(base, kp, *dress)
        boxes.append(box), kps.append(kp), scs.append(sc)
    warm = np.clip(base.astype(float) * [0.8, 1.0, 1.3], 0, 255).astype(np.uint8)
    out = []
    for name, img, cal in (("plain", base, calib), ("warm", warm, calib), ("no_court", base, None)):
        light = C.Light()
        light.update(img, cal)
        h = C.frame_clothes(img, np.array(boxes), np.array(kps), np.array(scs), light)
        out.append({"name": name, "image": rle(img), "width": img.shape[1], "height": img.shape[0],
                    "calibration": None if cal is None else {"image_points": [[n, list(v)] for n, v in marker_px.items()],
                                                             "frame_size": list(cam.size)},
                    "boxes": boxes, "keypoints": kps, "scores": scs,
                    "white_ref": None if cal is None else C.white_reference(img, cal),
                    "gains": light.gains, "light_white": light.white,
                    "clothes": h.reshape(len(h), -1), "words": [C.describe(x) for x in h]})
    return out


def random_clothes(rng, n: int) -> np.ndarray:
    """(n, 4, 12) clothes like the real ones: a few colours per part, short float32 values, parts unseen."""
    out = np.zeros((n, 4, 12))
    for i in range(n):
        for j in range(4):
            k = rng.integers(1, 4)
            idx = rng.choice(12, k, replace=False)
            if rng.random() < 0.25:  # white and grey together (浅灰 or 白)
                idx = np.array([WHITE, GREY])
            w = rng.dirichlet(np.ones(len(idx)))
            out[i, j, idx] = w
            if rng.random() < 0.1:
                out[i, j] = np.nan
    return np.round(out * 256) / 256


def words_and_distances():
    rng = np.random.default_rng(11)
    protos = random_clothes(rng, 300)
    words = [{"proto": p.ravel(), "describe": C.describe(p)} for p in protos]
    apart = []
    for k in range(150):
        a = protos[k]
        b = a.copy() if k % 2 == 0 else protos[k + 150]
        b = np.where(np.isfinite(b), np.clip(b + np.round(rng.normal(0, 0.05, b.shape) * 256) / 256, 0, None), b)
        apart.append({"a": a.ravel(), "b": b.ravel(), "words": list(C.describe_apart(a, b))})
    dist = []
    for k in range(300):
        a, b = protos[k], protos[(7 * k + 3) % 300]
        dist.append({"a": a.ravel(), "b": b.ravel(), "d": float(I.clothes_distance(a, b))})
    return words, apart, dist


def hist(parts) -> np.ndarray:
    h = np.zeros((4, 12))
    for j, p in enumerate(parts):
        for k, w in p.items():
            h[j, k] = w
    return h / h.sum(1, keepdims=True)


DRESS = {
    "a": hist([{WHITE: .9, GREY: .1}, {BLACK: .85, WHITE: .15}, {SKIN: .7, WHITE: .3}, {WHITE: .8, GREY: .2}]),
    "b": hist([{RED: .85, SKIN: .15}, {BLUE: .9, BLACK: .1}, {SKIN: .8, BLACK: .2}, {BLACK: .7, WHITE: .3}]),
    "c": hist([{WHITE: .55, GREY: .45}, {BLACK: .9, GREY: .1}, {BLACK: .95, SKIN: .05}, {GREY: .7, WHITE: .3}]),
    "d": hist([{BLUE: .8, BLACK: .2}, {BLUE: .6, BLACK: .4}, {SKIN: .85, BLUE: .15}, {WHITE: .9, GREY: .1}]),
    "waiting": hist([{YELLOW: .9, WHITE: .1}, {GREEN: .8, BLACK: .2}, {SKIN: 1}, {BROWN: 1}]),
    "next_court": hist([{PURPLE: .9, BLACK: .1}, {PURPLE: .7, BLACK: .3}, {SKIN: .9, BLACK: .1}, {BLACK: 1}]),
    "ghost": hist([{BROWN: 1}, {BROWN: 1}, {BROWN: 1}, {BROWN: 1}]),
    "glitch": hist([{ORANGE: .8, WHITE: .2}, {GREY: .9, BLACK: .1}, {SKIN: 1}, {PINK: 1}]),
}
SAME_FAR = {**DRESS, "c": hist([{BLACK: .8, GREY: .2}, {BLACK: .9, GREY: .1}, {BLACK: .9, SKIN: .1}, {WHITE: .6, BLACK: .4}]),
            "d": hist([{BLACK: .75, GREY: .25}, {BLACK: .9, GREY: .1}, {BLACK: .85, SKIN: .15}, {WHITE: .55, BLACK: .45}])}


def match_clothes(m, dress: dict, seed: int, swap_after: float | None = None) -> np.ndarray:
    """(F, P, 4, 12) float32: each person's dress (the nearest of everyone in the picture), noisy,
    in steps of 1/256, parts and whole people unseen at times. `swap_after`: from then on the near
    partners have changed places (where a was is now b, and the other way round) while the
    positions go on as before, as when partners rotate between rallies."""
    rng = np.random.default_rng(seed)
    data = m.data
    F, P = data["valid"].shape
    out = np.full((F, P, 4, 12), np.nan, np.float32)
    names = list(m.who)
    for i in range(F):
        for p in np.flatnonzero(data["valid"][i]):
            xy = data["court_xy"][i, p]
            d = [np.hypot(*(xy - m.who[n][i])) if np.isfinite(m.who[n][i]).all() else np.inf for n in names]
            who = names[int(np.argmin(d))]
            if swap_after is not None and data["time_s"][i] >= swap_after and who in ("a", "b"):
                who = "b" if who == "a" else "a"
            h = dress[who] + rng.normal(0, 0.03, (4, 12))
            h = np.clip(h, 0, None)
            h = np.round(h / h.sum(1, keepdims=True) * 256) / 256
            seen = rng.random(4) > [0.08, 0.1, 0.15, 0.2]
            if rng.random() < 0.05:
                seen[:] = False
            h[~seen] = np.nan
            out[i, p] = h
    return out


def matches() -> list:
    m = synthetic_match()
    out = []
    for name, dress, seed, swap, feats in (("dressed_apart", DRESS, 21, None, m.feats), ("far_alike", SAME_FAR, 22, None, m.feats),
                                           ("partners_swap", DRESS, 23, 10.0, None)):
        cl = match_clothes(m, dress, seed, swap)
        plain = tracking.track_players(m.data, m.calib, 2, feats, use_clothes=False)
        tr = tracking.track_players(m.data, m.calib, 2, feats, clothes=cl)
        out.append({"name": name, "features": feats is not None, "clothes": cl.reshape(cl.shape[0], cl.shape[1], -1),
                    "identity": tr.identity, "cuts": tr.cuts,
                    "position_only": [t.det_index for t in plain.tracks],
                    "tracks": [{"id": t.id, "side": t.side, "det_index": t.det_index, "description": t.description,
                                "xy": t.xy, "seen": t.seen, "airborne": t.airborne} for t in tr.tracks]})
    return out


def fixtures() -> dict:
    words, apart, dist = words_and_distances()
    return {"pixels": pixels(), "pictures": pictures(), "words": words, "apart": apart, "distance": dist,
            "matches": matches()}


def main(argv=None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if len(argv) != 2 or argv[0] != "fixtures":
        print(__doc__)
        return 2
    res = fixtures()
    Path(argv[1]).write_text(json.dumps(clean(res), ensure_ascii=False, separators=(",", ":")))
    print(f"已写入 {argv[1]}（{Path(argv[1]).stat().st_size / 1e6:.2f} MB）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
