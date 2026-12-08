"""FineBadminton-20K labels -> training rows for the side model and the physics model of `badminton strokes`.

FineBadminton-20K (Apache-2.0, https://huggingface.co/datasets/iLearn-Lab/Finebadminton-20K) labels
every shot of 70 professional singles matches (broadcast): `start_frame`, `hitter` (top / bottom of
the picture) and `hit type` / `subtype`. Unlike DShuttleNet (CC BY-NC-SA, non-commercial) it may be
used to train models that ship in a paid app. Two uses here:

* `rallies`: one match's JSON -> <out>/<id>.rallies.json in the layout scripts/bfmd_hits.py clip reads
  (rallies, hits = label frames), plus "shots": every labelled shot with its estimated contact frame
  (start_frame + LABEL_TO_CONTACT) and `side` (near = bottom of the picture). scripts/train_side_model.py
  reads "shots" (run it with --shift 0, the frames are already contact frames).
* `features`: rally clips (cut by scripts/bfmd_hits.py clip; skeleton, shuttle track, court and frame
  map next to each) -> one CSV row per labelled shot: match, frame, side, the label and its physics
  class (PHYSICS_CLASS below) and strokes.physics_features measured on our own tracking, exactly as
  `badminton strokes` measures them, with the labelled shots (serves included) as the hit list: so the
  reply of a shot is the next labelled shot. scripts/train_stroke_physics.py --table trains on it.

    python scripts/finebadminton_physics.py rallies NNNN_updated.json -o eval/
    python scripts/finebadminton_physics.py features eval/*/*.rallies.mp4 --shuttle-suffix .shuttle_orig.csv -o fb_physics.csv

The downloaded label files are untrusted data: this only reads JSON.
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from finebadminton_strokes import LABEL_TO_CONTACT, SIDE, nearest_track  # noqa: E402

# FineBadminton hit type -> strokes.PHYSICS_CLASSES (DShuttleNet's names). Groups as in
# stroke_model.NAMES, which puts ShuttleSet's 擋小球 / 勾球 with net shots and 撲球 with pushes:
#   push shot -> push, but push shot with subtype "flat lift" -> lift (see SUBTYPE_CLASS); net kill (扑球) -> push;
#   block (挡网: a smash blocked short) and cross-court net shot -> net shot; net lift -> lift;
#   kill (every kind of smash) -> smash; drop shot (every kind) -> drop; clear (incl. attacking) -> clear.
# Left out: serves (a rule calls them at run time), "high block" (a block hit high and deep: neither a
# net shot nor clearly a lift; 79 shots) and shots with no type.
PHYSICS_CLASS = {
    "net shot": "net shot", "cross-court net shot": "net shot", "block": "net shot",
    "push shot": "push", "net kill": "push",
    "net lift": "lift",
    "drive": "drive",
    "kill": "smash",
    "drop shot": "drop",
    "clear": "clear",
}
DROP_SUBTYPES = {("block", "high block")}
# "push shot / flat lift" (3221 shots, the largest label) is a lift from the front court: measured on our
# tracking the reply is hit 5.3 m from the net after 1.25 s (plain push shots: 4.1 m, 0.93 s; high lifts
# 6.3 m, 1.8 s), and as pushes FineBadminton would have 2.6 pushes per lift where ShuttleSet has 0.6.
SUBTYPE_CLASS = {("push shot", "flat lift"): "lift"}
SNAP = 4  # frames: the contact estimate moves to the nearest hit candidate this close (label spread 0..+8)


def physics_class(hit_type: str, subtypes) -> str | None:
    """The physics class of a labelled shot, None for serves and what does not map."""
    t = (hit_type or "").strip()
    subs = [(s or "").strip() for s in (subtypes or [])]
    if any((t, s) in DROP_SUBTYPES for s in subs):
        return None
    for s in subs:
        if (t, s) in SUBTYPE_CLASS:
            return SUBTYPE_CLASS[(t, s)]
    return PHYSICS_CLASS.get(t)


def rallies_doc(label_doc: list) -> dict:
    """One FineBadminton match JSON (list of rallies) -> the rallies.json document."""
    rallies, shots = [], []
    for ri, r in enumerate(label_doc):
        rallies.append([int(r["start_frame"]), int(r["end_frame"])])
        for k, h in enumerate(r.get("hitting", [])):
            if h.get("start_frame") is None:
                continue
            fa = h.get("Foundational Actions Level") or {}
            shots.append({"frame": int(h["start_frame"]) + LABEL_TO_CONTACT, "label_frame": int(h["start_frame"]),
                          "rally": ri, "shot": k, "side": SIDE.get(fa.get("hitter")),
                          "hit_type": fa.get("hit type") or "", "subtype": fa.get("subtype") or [],
                          "physics_class": physics_class(fa.get("hit type"), fa.get("subtype"))})
    vid = Path(label_doc[0]["video"]).stem if label_doc else ""
    return {"schema": "badminton.bfmd_eval/1", "match": vid, "fps": float(label_doc[0]["fps"]) if label_doc else 0.0,
            "rallies": rallies, "hits": [s["label_frame"] for s in shots], "events": {}, "shots": shots,
            "label_to_contact_frames": LABEL_TO_CONTACT}


def cmd_rallies(a) -> int:
    out = Path(a.output)
    out.mkdir(parents=True, exist_ok=True)
    for src in a.labels:
        doc = rallies_doc(json.loads(Path(src).read_text()))
        doc["source"] = str(src)
        path = out / f"{doc['match']}.rallies.json"
        old = json.loads(path.read_text()) if path.exists() else {}
        old.update(doc)  # keep keys an earlier converter wrote (fb_shots)
        path.write_text(json.dumps(old))
        print(f"{doc['match']}：{len(doc['rallies'])} 回合，{len(doc['shots'])} 拍")
    return 0


def snap(frames: np.ndarray, cand_frames: np.ndarray, within: int = SNAP) -> np.ndarray:
    """Each frame moved to the nearest candidate frame at most `within` away (else unchanged)."""
    out = np.asarray(frames, int).copy()
    if not len(cand_frames):
        return out
    c = np.sort(np.asarray(cand_frames, int))
    for i, f in enumerate(out):
        k = int(np.searchsorted(c, f))
        best = min((c[j] for j in (k - 1, k) if 0 <= j < len(c)), key=lambda x: abs(x - f))
        if abs(best - f) <= within:
            out[i] = best
    return out


def labelled_hits(shots: list[dict], frame_map: list[int], data: dict, tracking, fps: float,
                  cand_frames: np.ndarray) -> list[dict]:
    """The labelled shots on the clip as `badminton strokes` hit dicts (frame, player_id, side) plus the label;
    shots outside the clip or with nobody tracked on their side nearby are left out."""
    to_clip = {int(f): j for j, f in enumerate(frame_map) if f >= 0}
    frames = np.asarray(data["frame"])
    keep = [s for s in shots if s.get("side") in ("near", "far") and s["frame"] in to_clip]
    clip_frames = snap(np.array([to_clip[s["frame"]] for s in keep], int), cand_frames)
    out = []
    for s, f in zip(keep, clip_frames):
        row = int(np.argmin(np.abs(frames - f)))
        pid = nearest_track(tracking.tracks, s["side"], row, max(1, round(0.5 * fps)))
        if pid is None:
            continue
        out.append({"frame": int(f), "player_id": pid, "side": s["side"], "label": s})
    out.sort(key=lambda h: h["frame"])
    return out


def clip_rows(clip: Path, shuttle_suffix: str) -> list[dict]:
    """One row per labelled shot of a rally clip: physics features on our tracking and the label."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
    from badminton import bst, hits as H, strokes as ST
    from badminton.court import CourtCalibration
    from badminton.tracking import load_npz, track_players

    base = clip.with_suffix("")
    data = load_npz(str(base) + ".skeleton.npz")
    court = CourtCalibration.load(str(base) + ".court.json")
    fps, frame_h = float(data["fps"]), float(data["frame_size"][1])
    side = json.loads(Path(str(base) + ".framemap.json").read_text())
    fmap = side["frame_map"]
    doc = json.loads(Path(side["rallies_json"]).read_text())
    if "shots" not in doc or "label_to_contact_frames" not in doc:
        raise SystemExit(f"{clip.name}：rallies.json 不是本脚本的 rallies 命令写的")
    tracking = track_players(data, court, 1)
    n = max(len(fmap), int(data["frame"][-1]) + 1)
    shuttle = H.drop_static(H.load_shuttle(str(base) + shuttle_suffix, n))
    players = H.player_signals(data, tracking, len(shuttle.xy))
    cands = H.candidates(shuttle, players, fps, frame_h, H.Options())
    hits = labelled_hits(doc["shots"], fmap, data, tracking, fps, np.array([c["frame"] for c in cands], int))

    # as strokes.classify_hits prepares them
    frames_np = np.asarray(data["frame"], int)
    row_of = np.full(n, -1)
    row_of[frames_np] = np.arange(len(frames_np))
    for h in hits:
        h["_row"] = int(row_of[min(h["frame"], n - 1)])
    by_id = {t.id: t for t in tracking.tracks}
    shuttle_px = bst.read_shuttle_csv(str(base) + shuttle_suffix, n)
    shuttle_px = np.vstack([shuttle_px, np.full((max(0, n - len(shuttle_px)), 2), np.nan)])
    upright = ST.upright_heights(data, tracking.tracks)
    rows = []
    for i, h in enumerate(hits):
        f = ST.physics_features(hits, i, fps, by_id, upright, data, shuttle_px)
        s = h["label"]
        rows.append({"match": doc["match"], "clip_frame": h["frame"], "frame": s["frame"], "side": h["side"],
                     "hit_type": s["hit_type"], "subtype": "|".join(s["subtype"]), "class": s["physics_class"] or "",
                     **{k: ("" if not np.isfinite(v) else round(float(v), 4)) for k, v in zip(ST.PHYSICS_FEATURES, f)}})
    return rows


def cmd_features(a) -> int:
    from badminton.strokes import PHYSICS_FEATURES

    fields = ["match", "clip_frame", "frame", "side", "hit_type", "subtype", "class", *PHYSICS_FEATURES]
    with open(a.output, "w", newline="") as out:
        w = csv.DictWriter(out, fields)
        w.writeheader()
        for clip in a.clips:
            rows = clip_rows(Path(clip), a.shuttle_suffix)
            w.writerows(rows)
            out.flush()
            have = sum(all(r[k] != "" for k in PHYSICS_FEATURES) for r in rows)
            print(f"{Path(clip).name}：{len(rows)} 拍，有类别 {sum(bool(r['class']) for r in rows)}，五个特征都有 {have}", flush=True)
    return 0


def main(argv=None) -> int:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("rallies", help="标注 JSON -> <编号>.rallies.json（含 shots）")
    r.add_argument("labels", nargs="+", help="FineBadminton 的 NNNN_updated.json")
    r.add_argument("-o", "--output", required=True, help="输出文件夹")
    f = sub.add_parser("features", help="回合片段 -> 每拍一行的物理特征 CSV")
    f.add_argument("clips", nargs="+", help="<编号>.rallies.mp4（旁边要有 skeleton、球轨迹、标定、framemap）")
    f.add_argument("--shuttle-suffix", default=".shuttle.csv")
    f.add_argument("-o", "--output", required=True)
    a = ap.parse_args(argv)
    return cmd_rallies(a) if a.cmd == "rallies" else cmd_features(a)


if __name__ == "__main__":
    raise SystemExit(main())
