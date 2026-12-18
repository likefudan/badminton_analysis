"""Who is who over the whole video, by what the players wear (majority rules).

track_players follows people from frame to frame by position. In doubles that goes wrong when
the two partners cross or rotate between rallies, and at the start it can pick up someone at
the side of the court: on two full-length phone recordings about one sampled frame in five had
the wrong player number. This step fixes the ids afterwards, with the whole video in view:

1. Each half's players are the people seen most on it: a 2-means (1 in singles) of the clothes
   (clothes.py) of everyone standing on that half, where two people in one frame go to
   different players. Assumes the players keep their half and their clothes all video long.
2. The tracks are cut into pieces wherever a mix-up could happen (a gap, or another person on
   the same half within CLOSE_M). Each piece goes to the player whose clothes it matches
   (median over its frames); a piece that matches nobody (> NOBODY) is somebody else and is
   dropped. One player can't be in two pieces at the same time; pieces with no clothes seen
   follow the neighbouring piece of their track.
3. When a half's two players dress too much alike (< SAME_DRESS), colours can't separate them
   and that half keeps the tracker's ids; `status` says so ("same_dress").
"""

from __future__ import annotations

import warnings
from types import SimpleNamespace

import numpy as np

from .clothes import NC, describe, describe_apart

PART_W = np.array([1.0, 1.0, 0.5, 0.7])  # torso, thigh, shin, shoe
SAME_DRESS = 0.12
NOBODY = 0.45
CLOSE_M = 1.2
GAP_S = 0.5
ITERS = 15


def clothes_distance(a, b) -> np.ndarray:
    """(..., 4, NC+1) vs (..., 4, NC+1): weighted mean over the parts seen in both of the
    Bhattacharyya distance; NaN when no part is seen in both."""
    a = np.asarray(a, float)
    b = np.asarray(b, float)
    ok = np.isfinite(a).all(-1) & np.isfinite(b).all(-1)
    bc = np.where(ok, np.sqrt(np.clip(np.nan_to_num(a), 0, None) * np.clip(np.nan_to_num(b), 0, None)).sum(-1), 0.0)
    d = np.sqrt(np.clip(1 - bc, 0, 1))
    w = PART_W * ok
    sw = w.sum(-1)
    with np.errstate(invalid="ignore", divide="ignore"):
        return np.where(sw > 0, (d * w).sum(-1) / sw, np.nan)


def _mean(h: np.ndarray) -> np.ndarray:
    h = np.asarray(h, float)
    if len(h) == 0:
        return np.full((4, NC + 1), np.nan)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", RuntimeWarning)  # parts never seen stay NaN
        return np.nanmean(h, 0)


def side_samples(data: dict, clothes: np.ndarray, side: int):
    """Clothes of the people standing on one half: frames with two of them (M, 2, 4, NC+1) and
    with one (S, 4, NC+1). Torso and thighs must be seen."""
    from .court import LENGTH, WIDTH

    valid, sides, xy = data["valid"], data["side"], data["court_xy"]
    with np.errstate(invalid="ignore"):
        on = valid & (sides == side) & (xy[..., 0] >= -0.3) & (xy[..., 0] <= WIDTH + 0.3) & \
            (xy[..., 1] >= -0.3) & (xy[..., 1] <= LENGTH + 0.3)
    on &= np.isfinite(clothes[:, :, 0]).all(-1) & np.isfinite(clothes[:, :, 1]).all(-1)
    n = on.sum(1)
    pairs, singles = [], []
    for i in np.flatnonzero(n == 2):
        pairs.append(clothes[i, on[i]])
    for i in np.flatnonzero(n == 1):
        singles.append(clothes[i, on[i]][0])
    for i in np.flatnonzero(n > 2):  # more than two on a half: all count as singles
        singles.extend(clothes[i, on[i]])
    shape = (4, NC + 1)
    return (np.array(pairs, float).reshape(-1, 2, *shape), np.array(singles, float).reshape(-1, *shape))


def prototypes(pairs: np.ndarray, singles: np.ndarray, k: int) -> np.ndarray | None:
    """(k, 4, NC+1) clothes of the k players of a half (see module doc)."""
    if k == 1:
        allh = np.concatenate([pairs.reshape(-1, 4, NC + 1), singles])
        return _mean(allh)[None] if len(allh) else None
    if not len(pairs):
        return None
    dd = clothes_distance(pairs[:, 0], pairs[:, 1])
    if not np.isfinite(dd).any():
        return None
    proto = pairs[int(np.nanargmax(dd))].copy()
    for _ in range(ITERS):
        d00 = clothes_distance(pairs[:, 0], proto[0])
        d11 = clothes_distance(pairs[:, 1], proto[1])
        d01 = clothes_distance(pairs[:, 0], proto[1])
        d10 = clothes_distance(pairs[:, 1], proto[0])
        swap = np.nan_to_num(d01 + d10, nan=9) < np.nan_to_num(d00 + d11, nan=9)
        g0 = np.where(swap[:, None, None], pairs[:, 1], pairs[:, 0])
        g1 = np.where(swap[:, None, None], pairs[:, 0], pairs[:, 1])
        if len(singles):
            s0 = np.nan_to_num(clothes_distance(singles, proto[0]), nan=9)
            s1 = np.nan_to_num(clothes_distance(singles, proto[1]), nan=9)
            g0 = np.concatenate([g0, singles[s0 <= s1]])
            g1 = np.concatenate([g1, singles[s0 > s1]])
        new = np.stack([_mean(g0) if len(g0) else proto[0], _mean(g1) if len(g1) else proto[1]])
        if np.allclose(np.nan_to_num(new), np.nan_to_num(proto), atol=1e-6):
            break
        proto = new
    return proto


def _pieces(det: np.ndarray, side: int, data: dict, time_s: np.ndarray, cuts: np.ndarray) -> list[list[int]]:
    """Frames of one track split at gaps > GAP_S, edit cuts, and where another person on the same
    half comes within CLOSE_M (the stretch of closeness is a piece of its own)."""
    seen = np.flatnonzero(det >= 0)
    if not len(seen):
        return []
    xy, valid, sides = data["court_xy"], data["valid"], data["side"]
    me = xy[seen, det[seen]]
    other = valid[seen] & (sides[seen] == side)
    other[np.arange(len(seen)), det[seen]] = False
    with np.errstate(invalid="ignore"):
        dist = np.linalg.norm(xy[seen] - me[:, None], axis=-1)
    close = (other & (dist < CLOSE_M)).any(1)
    out, cur = [], [int(seen[0])]
    for a in range(1, len(seen)):
        i, j = seen[a], seen[a - 1]
        if time_s[i] - time_s[j] > GAP_S or close[a] != close[a - 1] or cuts[j + 1:i + 1].any():
            out.append(cur)
            cur = []
        cur.append(int(i))
    out.append(cur)
    return out


def _words(proto: np.ndarray) -> list[str]:
    return list(describe_apart(proto[0], proto[1])) if len(proto) == 2 else [describe(p) for p in proto]


MIN_RUN = 3  # clothes seen this many times in a row before a piece is split there


def _frame_labels(h: np.ndarray, proto: np.ndarray) -> np.ndarray:
    """(n,) nearest player per clothes observation, -1 nobody (> NOBODY), -2 not seen."""
    d = np.stack([clothes_distance(h, p) for p in proto], 1)
    seen = np.isfinite(d).any(1)
    lab = np.where(seen, np.argmin(np.nan_to_num(d, nan=9), 1), -2)
    lab[seen & ~(np.nanmin(np.where(np.isfinite(d), d, np.inf), 1) <= NOBODY)] = -1
    return lab


def _split_by_clothes(frames: np.ndarray, det: np.ndarray, clothes: np.ndarray, proto: np.ndarray) -> list:
    """A piece where the clothes change for good (MIN_RUN observations in a row) is two people:
    split it there (e.g. a spectator picked first, then the player at the same spot)."""
    h = clothes[frames, det[frames]].astype(float)
    lab = _frame_labels(h, proto)
    obs = np.flatnonzero(lab != -2)
    if len(obs) < 2 * MIN_RUN:
        return [frames]
    runs = []  # [label, first obs, last obs]
    for o in obs:
        if runs and runs[-1][0] == lab[o]:
            runs[-1][2] = o
        else:
            runs.append([lab[o], o, o])
    counts = [int(((lab[r[1]:r[2] + 1]) == r[0]).sum()) for r in runs]
    keep = [r for r, c in zip(runs, counts) if c >= MIN_RUN]
    merged = []
    for r in keep:
        if merged and merged[-1][0] == r[0]:
            merged[-1][2] = r[2]
        else:
            merged.append(list(r))
    if len(merged) < 2:
        return [frames]
    cuts = [m[1] for m in merged[1:]]  # split where the next person's run starts
    return [frames[a:b] for a, b in zip([0] + cuts, cuts + [len(frames)]) if b > a]


def _piece(t, f: np.ndarray, clothes, proto, time_s) -> dict:
    k = len(proto)
    h = clothes[f, t.det_index[f]].astype(float)
    h = h[np.isfinite(h[:, 0]).all(-1) | np.isfinite(h[:, 1]).all(-1)]
    d = np.full(k, np.nan)
    for j in range(k):
        dj = clothes_distance(h, proto[j]) if len(h) else np.array([])
        if np.isfinite(dj).any():
            d[j] = np.nanmedian(dj)
    return {"track": t.id, "frames": f, "det": t.det_index[f], "d": d, "n": len(h),
            "t0": time_s[f[0]], "t1": time_s[f[-1]]}


def assign(tracking, data: dict, clothes: np.ndarray, players_per_side: int):
    """New det_index arrays per player ({(side, n): (F,) det or -1}) and a report per half."""
    time_s = np.asarray(data["time_s"], float)
    F = len(time_s)
    cuts = np.zeros(F, bool) if tracking.cuts is None else np.asarray(tracking.cuts, bool)
    out, report = {}, {}
    for side in (0, 1):
        k = players_per_side
        mine = sorted((t for t in tracking.tracks if t.side == side), key=lambda t: t.id)
        pairs, singles = side_samples(data, clothes, side)
        proto = prototypes(pairs, singles, k)
        sep = float(clothes_distance(proto[0], proto[1])) if proto is not None and k == 2 else None
        rep = {"players": [], "separation": None if sep is None or not np.isfinite(sep) else round(sep, 3)}
        report["near" if side == 0 else "far"] = rep
        if proto is None or (sep is not None and not (sep >= SAME_DRESS)):
            rep["status"] = "same_dress" if proto is not None else "no_clothes"
            for n, t in enumerate(mine):
                out[(side, n)] = t.det_index.copy()
            if proto is not None:
                rep["players"] = _words(proto)
            continue
        rep["status"] = "ok"
        rep["players"] = _words(proto)
        pcs = []
        for t in mine:
            for frames in _pieces(t.det_index, side, data, time_s, cuts):
                for f in _split_by_clothes(np.array(frames), t.det_index, clothes, proto):
                    pcs.append(_piece(t, f, clothes, proto, time_s))

        def margin(p):
            d = p["d"]
            return float(np.nanmax(d) - np.nanmin(d)) if np.isfinite(d).sum() >= 2 else 0.0

        busy = {j: [] for j in range(k)}

        def free(j, p):
            return all(p["t1"] < a or p["t0"] > b for a, b in busy[j])

        evidence = [p for p in pcs if np.isfinite(p["d"]).any()]
        evidence.sort(key=lambda p: (-margin(p), -p["n"], p["t0"]))
        dropped = 0
        for p in evidence:
            if np.nanmin(p["d"]) > NOBODY:
                dropped += len(p["frames"])
                continue
            for j in np.argsort(np.nan_to_num(p["d"], nan=9), kind="stable"):
                if not (p["d"][j] <= NOBODY):
                    break
                if free(j, p):
                    busy[j].append((p["t0"], p["t1"]))
                    p["who"] = int(j)
                    break
        for p in sorted((p for p in pcs if not np.isfinite(p["d"]).any()), key=lambda p: p["t0"]):
            nb = [q for q in pcs if q["track"] == p["track"] and "who" in q]
            if not nb:
                continue
            near = min(nb, key=lambda q: min(abs(q["t0"] - p["t1"]), abs(p["t0"] - q["t1"])))
            if free(near["who"], p):
                busy[near["who"]].append((p["t0"], p["t1"]))
                p["who"] = near["who"]
        for j in range(k):
            det = np.full(F, -1)
            for p in pcs:
                if p.get("who") == j:
                    det[p["frames"]] = p["det"]
            out[(side, j)] = det
        rep["dropped_frames"] = int(dropped)
        rep["unassigned_frames"] = int(sum(len(p["frames"]) for p in pcs if "who" not in p) - dropped)
    return out, report


def relabel(tracking, data: dict, clothes: np.ndarray, calib, players_per_side: int):
    """`tracking` with its players' ids fixed by clothes (see module doc); `.identity` holds the
    report and each track's `description` the words for its clothes."""
    from .tracking import Tracking, _finish

    dets, report = assign(tracking, data, clothes, players_per_side)
    cuts = np.zeros(len(data["time_s"]), bool) if tracking.cuts is None else tracking.cuts
    out = Tracking(tracking.time_s, tracking.frame, cuts=tracking.cuts)
    for (side, n), det in dets.items():
        if not (det >= 0).any():
            continue
        t = _finish(SimpleNamespace(det=det, side=side), data, calib, cuts)
        rep = report["near" if side == 0 else "far"]
        t.description = rep["players"][n] if n < len(rep["players"]) else ""
        if rep["status"] != "ok" or not t.description:
            h = clothes[det >= 0, det[det >= 0]].astype(float)
            t.description = describe(_mean(h)) if len(h) else ""
        out.tracks.append(t)
    out.tracks.sort(key=lambda t: (t.side, np.nanmean(t.xy[:, 0]) if np.isfinite(t.xy).any() else 0))
    for n, t in enumerate(out.tracks, 1):
        t.id = n
    out.identity = report
    return out
