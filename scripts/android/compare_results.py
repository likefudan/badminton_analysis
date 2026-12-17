"""Compares one recording's results from several runs (Android, the iPhone app, the Mac): shuttle, strokes, rallies,
points, movement. usage: python3 scripts/android/compare_results.py name=dir/stem name=dir/stem ...
(stem: the files' common prefix, e.g. ~/runs/android/results/clip)"""
import csv
import json
import math
import sys
from pathlib import Path


def load(prefix):
    p = Path(prefix).expanduser()
    def j(n):
        f = p.parent / f"{p.name}.{n}"
        return json.loads(f.read_text()) if f.exists() else None
    shuttle = {}
    f = p.parent / f"{p.name}.shuttle.csv"
    if f.exists():
        for r in csv.DictReader(f.open()):
            if r["Visibility"] == "1":
                shuttle[int(r["Frame"])] = (float(r["X"]), float(r["Y"]))
    return {"shuttle": shuttle, "strokes": j("strokes.json"), "points": j("points.json"), "movement": j("movement.json")}


def main():
    runs = {a.split("=", 1)[0]: load(a.split("=", 1)[1]) for a in sys.argv[1:]}
    names = list(runs)
    base = names[0]
    print("| | " + " | ".join(names) + " |")
    print("|---" * (len(names) + 1) + "|")
    row = lambda k, f: print(f"| {k} | " + " | ".join(f(runs[n]) for n in names) + " |")
    row("有球的帧", lambda r: str(len(r["shuttle"])))
    def same(r):
        b = runs[base]["shuttle"]
        best = None
        for off in range(-3, 4):  # the runs may number frames one apart
            both = [k for k in r["shuttle"] if k + off in b]
            near = sum(1 for k in both if math.dist(b[k + off], r["shuttle"][k]) <= 5)
            if best is None or near > best[2]:
                best = (off, len(both), near)
        off, n, near = best
        return f"{n} 帧都有，{near} 帧相差 ≤5px" + (f"（帧号差 {off}）" if off else "")
    row(f"和 {base} 比", same)
    st = lambda r: (r["strokes"] or {}).get("strokes", [])
    row("击球", lambda r: str(len(st(r))))
    def stroke_match(r):
        b = [s["frame"] for s in st(runs[base])]
        m = sum(1 for s in st(r) if any(abs(s["frame"] - x) <= 3 for x in b))
        same_type = sum(1 for s in st(r) for t in st(runs[base]) if abs(s["frame"] - t["frame"]) <= 3 and s.get("type") == t.get("type"))
        return f"{m} 拍对得上（±3 帧），{same_type} 拍类型相同"
    row(f"击球和 {base} 比", stroke_match)
    row("回合", lambda r: str(len((r["movement"] or {}).get("rallies", []))))
    row("回合起止", lambda r: " ".join(f"{a['start_s']:.1f}-{a['end_s']:.1f}" if isinstance(a, dict) else str(a) for a in (r["movement"] or {}).get("rallies", [])))
    def score(r):
        p = r["points"] or {}
        return f"{p.get('rallies_judged')}/{p.get('rallies_total')} 判出；" + str(p.get("score") or p.get("final") or "")
    row("得失分", score)
    def dist(r):
        pl = (r["movement"] or {}).get("players", [])
        return " ".join(f"{x.get('id')}:{x.get('distance_m', x.get('total_m', 0)):.0f}m" for x in pl if isinstance(x, dict))
    row("跑动距离", dist)
    for n in names:
        print(f"\n{n} 击球：" + " ".join(f"{s['frame']}{s.get('type','')}{'近' if s.get('side')=='near' else '远'}" for s in st(runs[n])))


if __name__ == "__main__":
    main()
