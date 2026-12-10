"""Reference for AnalysisKit's Findings.swift and CoachReport.swift (findings.py, coach_report.py).

    python scripts/export_golden_coach.py fixtures ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures/coach.json
    python scripts/export_golden_coach.py real <dir with *.movement.json and their sibling files> out.json

`fixtures`: made-up singles and doubles matches (the builders of tests/test_findings.py) in which every
rule fires, is a strength, or is stopped by a gate at least once.
Each case holds the inputs and what Python makes of them: findings.json and coach.json as text
(json.dumps indent=1), and what the number check says about a few probe texts.
"""
from __future__ import annotations

import copy
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(ROOT / "tests"))

from badminton import coach_report as cr  # noqa: E402
from badminton import findings as fd  # noqa: E402

PROBES = ["看 0:07 和 12:34，下压 33.3%，一共 1200 米，做 3 组。", "第 2 局 0.09 米，10 球一组，45% 以上，8 拍。"]


def case(name, movement, positioning=None, strokes=None, points=None, technique=None, sigma=None):
    doc = fd.find(movement, positioning, strokes, points, technique, sigma, source=name)
    coach = cr.build_document(doc)
    checks = []
    for rep in coach["reports"]:
        times, values = cr.allowed_numbers(doc, rep["player_id"])
        checks.append({"player_id": rep["player_id"],
                       "bad": [cr.check_numbers(t, times, values) for t in [rep["text"], *PROBES]]})
    # the same match with levels chosen: the first player a beginner, the second advanced
    ids = [p["id"] for p in doc["players"]]
    levels = dict(zip(ids, cr.LEVELS))
    leveled = cr.build_document(doc, levels=levels)
    for rep in leveled["reports"]:
        times, values = cr.allowed_numbers(doc, rep["player_id"], level=rep.get("level"))
        assert not cr.check_numbers(rep["text"], times, values), (name, rep["name"])
    return {"levels": {str(k): v for k, v in levels.items()}, "coach_levels": json.dumps(leveled, ensure_ascii=False, indent=1),
            "name": name, "movement": movement, "positioning": positioning, "strokes": strokes, "points": points,
            "technique": technique, "sigma": {str(k): v for k, v in (sigma or {}).items()} or None,
            "findings": json.dumps(doc, ensure_ascii=False, indent=1), "coach": json.dumps(coach, ensure_ascii=False, indent=1),
            "probes": PROBES, "checks": checks}


def fixtures() -> list[dict]:
    import test_findings as t

    S = t.SIGMA
    out = []
    mv, pos = t.doubles(back=45.0, depth=5.5)
    out.append(case("后场多", mv, pos, sigma=S))
    out.append(case("没有误差", mv, pos))
    old = copy.deepcopy(mv)
    for p in old["players"]:
        del p["rally_zone_frames"]
    out.append(case("旧结果没有逐回合", old, [{k: v for k, v in r.items() if k != "rally_frames"} for r in pos], sigma=S))
    mv2, _ = t.doubles(back=45.0, depth=4.5)
    out.append(case("贴着线", mv2, pos, sigma=S))
    far = copy.deepcopy(mv)
    far.update(players=[t.player(1, "甲", "near", back=20.0, front=25.0, depth=1.0), t.player(2, "乙", "near", back=20.0, front=4.0),
                        t.player(3, "丙", "far", back=60.0, depth=6.0, front=2.0), t.player(4, "丁", "far", back=20.0, depth=1.0, front=2.0)])
    out.append(case("远端和上网", far, pos, sigma=S))
    mv3, pos3 = t.doubles(back=45.0, depth=5.5, tracked=0.8)
    out.append(case("跟踪不够", mv3, pos3, sigma=S))
    mv4, pos4 = t.doubles(back=60.0, depth=6.0)
    pos4[0] = t.pair([1, 2], ["甲", "乙"], "near", transition=45.0, close=30.0, gap=50.0, swaps=2)
    pos4[1] = t.pair([3, 4], ["丙", "丁"], "far", transition=10.0, close=2.0, swaps=30)
    out.append(case("配合", mv4, pos4, sigma=S))
    small_mv, small_pos = copy.deepcopy(mv4), copy.deepcopy(pos4)
    for part in (small_mv, *small_mv["players"], *small_pos):
        for k in ("rallies", "rally_distances_m", "rally_zone_frames", "rally_frames"):
            if k in part:
                part[k] = part[k][:6]
    small_mv["in_play_s"] = 180.0
    for p in small_mv["players"]:
        p["in_play_s"] = 180.0
    for r in small_pos:
        r["analysed_s"] = 180.0
    out.append(case("样本小", small_mv, small_pos, sigma=S))
    short = copy.deepcopy(small_mv)
    short["in_play_s"] = 100.0
    out.append(case("太短", short, small_pos, sigma=S))

    mv, pos = t.doubles()
    hits = [t.stroke(1, 10.0 + 40 * i, "高远/平高") for i in range(10)] + [t.stroke(1, 15.0, "杀球"), t.stroke(1, 300.0, "吊球")]
    hits += [t.stroke(1, 20.0 + 7 * i, "挑球") for i in range(60)] + [t.stroke(2, 20.0 + 30 * i, "挑球") for i in range(12)]
    hits += [t.stroke(1, 5.0, "高远/平高", sure=False)] * 5
    hits += [t.stroke(3, 12.0 + 40 * i, "杀球" if i % 4 else "高远/平高") for i in range(12)]
    hits += [t.stroke(3, 22.0 + 9 * i, "平抽") for i in range(20)] + [t.stroke(4, 24.0 + 9 * i, "平抽") for i in range(30)]
    tq = [t.tech(1, 20.0 + 40 * i, "高远/平高", contact_height=40 if i % 3 == 2 else 5) for i in range(9)]
    tq += [t.tech(2, 20.0 + 40 * i, "放网", stance=50, knee_deg=50) for i in range(9)]
    tq += [t.tech(2, 25.0 + 40 * i, "吊球", disguise=95) for i in range(2)]
    tq += [t.tech(2, 21.0 + 40 * i, "杀球", contact_height=80) for i in range(8)]
    tq += [t.tech(1, 22.0 + 40 * i, "挑球", stance=5 if i % 4 else 50, knee_deg=95 if i % 2 else 60) for i in range(12)]
    tq += [t.tech(1, 23.0 + 40 * i, "吊球", disguise=95 if i % 5 else 30) for i in range(10)]
    tq += [t.tech(3, 23.0 + 40 * i, "吊球", disguise=20) for i in range(10)]
    out.append(case("击球", mv, pos, {"strokes": hits}, sigma=S))
    out.append(case("动作", mv, pos, {"strokes": hits}, technique={"strokes": tq}, sigma=S))

    rs = [t.rally(i, 40.0 * i, 2, "far", 1, "near", "unforced") for i in range(8)]
    rs += [t.rally(8 + i, 40.0 * (8 + i) % 470, 9, "near", 2, "near") for i in range(4)]
    out.append(case("得失分", mv, pos, points=t.points(rs, 14), sigma=S))
    out.append(case("判出的回合太少", mv, pos, points=t.points(rs, 30), sigma=S))
    long_rs = []
    for i in range(20):  # every fourth rally is long, and the near pair loses those
        long = i % 4 == 0
        r = t.rally(i, 24.0 * i, 6, "far" if long else "near", 3 if long else 1, "far" if long else "near",
                    None if i % 2 else "forced")
        if long:
            r["end_s"] = r["start_s"] + 20.0
        long_rs.append(r)
    long_rs[5]["dead_ball"] = True
    out.append(case("长回合", mv, pos, {"strokes": hits}, points=t.points(long_rs, 20), sigma=S))

    one = [t.player(1, "球员 1", "near", back=50.0, front=5.0, left=70.0, depth=6.0, speed=1.0),
           t.player(2, "球员 2", "far", back=20.0, front=25.0, depth=1.0)]
    one[0]["rally_distances_m"] = [45.0, 44.0, 43.0, 40.0, 36.0, 33.0, 30.0, 28.0, 26.0, 24.0, 22.0, 20.0]
    one[0]["heatmap"] = t.heat("near", 6.0, x_m=1.0)
    out.append(case("单打", t.movement(one), sigma={1: S[1], 2: S[3]}))
    good = [t.player(1, "A", "near", back=20.0, front=25.0, depth=1.0), t.player(2, "B", "far", back=20.0)]
    good[0]["rally_distances_m"] = [20.0 + i for i in range(12)]
    out.append(case("单打的优点", t.movement(good), sigma={1: S[1]}))
    return out


def real(folder: Path) -> list[dict]:
    def load(p: Path):
        return json.loads(p.read_text()) if p.is_file() else None

    out = []
    for mv in sorted(folder.rglob("*.movement.json")):
        stem = mv.name.removesuffix(".movement.json")
        sib = lambda kind: load(mv.with_name(f"{stem}.{kind}.json"))  # noqa: E731
        out.append(case(f"{mv.parent.name}/{stem}", load(mv), sib("positioning"), sib("strokes"), sib("points"), sib("technique"),
                        fd.sigma_from_summary(sib("review.summary"))))
    return out


def main() -> int:
    mode = sys.argv[1]
    cases = fixtures() if mode == "fixtures" else real(Path(sys.argv[2]))
    Path(sys.argv[-1]).write_text(json.dumps({"cases": cases}, ensure_ascii=False))
    kinds: dict = {}
    for c in cases:
        for p in json.loads(c["findings"])["players"]:
            for r in p["checks"]:
                if r["shown"]:
                    kinds.setdefault(r["rule"], set()).add(r["kind"])
    print(f"{len(cases)} cases; shown: " + ", ".join(f"{k}:{'/'.join(sorted(v))}" for k, v in sorted(kinds.items())))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
