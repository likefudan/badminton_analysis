import copy
import json

from badminton import findings as fd
from badminton.cli import main
from badminton.court import NET_Y

RALLIES = 12
RALLY_S = 30.0
FRAMES = 300  # in-play frames with a position, per rally


def heat(side: str, depth_m: float, x_m: float = 3.0, n: int = RALLIES * FRAMES) -> dict:
    """All positions in one cell, depth_m from the net."""
    xe = [round(-1 + 0.25 * i, 3) for i in range(33)]
    y0 = -1.0 if side == "near" else NET_Y
    ye = [round(y0 + 0.25 * i, 3) for i in range(32)]
    y = NET_Y - depth_m if side == "near" else NET_Y + depth_m
    counts = [[0] * 32 for _ in range(31)]
    counts[int((y - y0) / 0.25)][int((x_m + 1) / 0.25)] = n
    return {"x_edges": xe, "y_edges": ye, "counts": counts}


def player(pid, name, side, back, front=10.0, left=50.0, depth=3.0, tracked=1.0, speed=1.0):
    mid = 100.0 - back - front
    row = [round(FRAMES * front / 100), round(FRAMES * mid / 100), round(FRAMES * back / 100), round(FRAMES * left / 100), FRAMES]
    return {"id": pid, "name": name, "side": side, "in_play_s": RALLIES * RALLY_S * tracked,
            "zones_pct": {"front": front, "mid": mid, "back": back, "left": left, "right": 100.0 - left},
            "rally_distances_m": [RALLY_S * speed] * RALLIES, "rally_zone_frames": [list(row) for _ in range(RALLIES)],
            "heatmap": heat(side, depth)}


def movement(players):
    return {"duration_s": RALLIES * 40.0, "in_play_s": RALLIES * RALLY_S,
            "rallies": [{"start_s": 40.0 * i, "end_s": 40.0 * i + RALLY_S} for i in range(RALLIES)], "players": players}


def pair(ids, names, side, transition=20.0, close=3.0, gap=30.0, swaps=10):
    fb = sbs = (100.0 - transition) / 2
    rest = (100.0 - gap) / 5  # the biggest hole is front left `gap`% of the time, the other zones share the rest
    row = [FRAMES, round(FRAMES * fb / 100), round(FRAMES * sbs / 100), round(FRAMES * close / 100),
           round(FRAMES * gap / 100)] + [round(FRAMES * rest / 100)] * 5
    zones = dict.fromkeys(fd.PAIR_ZONES, rest) | {"front_left": gap}
    return {"ids": ids, "names": names, "side": side, "analysed_s": RALLIES * RALLY_S,
            "formation_pct": {"front_back": fb, "side_by_side": sbs, "transition": transition},
            "rotations": {"front_back_swaps": swaps, "left_right_swaps": 0, "per_minute": 0.0,
                          "front_back_swap_times_s": [40.0 * (i % RALLIES) + 5 for i in range(swaps)], "left_right_swap_times_s": []},
            "spacing_m": {"mean": 2.5, "too_close_pct": close},
            "open_court": {"biggest_gap_zone_pct": zones}, "rally_frames": [list(row) for _ in range(RALLIES)]}


def doubles(**near_a):
    ps = [player(1, "甲", "near", **({"back": 20.0, "depth": 3.0} | near_a)), player(2, "乙", "near", back=20.0),
          player(3, "丙", "far", back=20.0), player(4, "丁", "far", back=20.0)]
    return movement(ps), [pair([1, 2], ["甲", "乙"], "near"), pair([3, 4], ["丙", "丁"], "far")]


SIGMA = {1: {"along_m": 0.09, "across_m": 0.03}, 2: {"along_m": 0.09, "across_m": 0.03},
         3: {"along_m": 0.42, "across_m": 0.07}, 4: {"along_m": 0.42, "across_m": 0.07}}


def check(doc, pid, rule):
    p = next(p for p in doc["players"] if p["id"] == pid)
    return next((r for r in p["checks"] if r["rule"] == rule), None)


def test_zone_share_moves_with_the_line():
    h = heat("near", 4.6)  # just behind the back third's line (4.47 m)
    assert fd.zone_share_shifted(h, "near", "back", 0.0) == 100.0
    assert fd.zone_share_shifted(h, "near", "back", 0.5) == 0.0
    assert fd.zone_share_shifted(heat("far", 1.0), "far", "front", 0.0) == 100.0
    assert fd.zone_share_shifted(heat("near", 3.0, x_m=1.0), "near", "left", 0.0) == 100.0
    assert fd.zone_share_shifted(heat("far", 3.0, x_m=1.0), "far", "left", 0.0) == 0.0  # the far player's left is x > centre


def test_back_court_finding_needs_error_and_halves():
    mv, pos = doubles(back=45.0, depth=5.5)
    doc = fd.find(mv, pos, sigma=SIGMA)
    r = check(doc, 1, "M1")
    assert r["kind"] == "improve" and r["shown"] and r["tier"] == "A" and r["numbers"]["diff_pct"] == 25.0
    assert r["target"] == {"diff_pct_below": 10.0} and len(r["examples_s"]) == 3
    assert doc["players"][0]["improvements"] == ["M1"]
    assert check(doc, 2, "M1")["kind"] is None  # the partner is not told off for the same thing

    # standing just behind the line: moving the line by two sigmas takes the difference away
    mv2, _ = doubles(back=45.0, depth=4.5)
    r = check(fd.find(mv2, pos, sigma=SIGMA), 1, "M1")
    assert r["failed_gates"] == ["error"] and not r["shown"]

    # only in the first half of the session
    mv3 = copy.deepcopy(mv)
    for row in mv3["players"][0]["rally_zone_frames"][RALLIES // 2:]:
        row[1], row[2] = row[1] + row[2] - 60, 60
    r = check(fd.find(mv3, pos, sigma=SIGMA), 1, "M1")
    assert "halves" in r["failed_gates"] and not r["shown"]


def test_unchecked_gates_and_far_side_lower_the_tier():
    mv, pos = doubles(back=45.0, depth=5.5)
    assert check(fd.find(mv, pos), 1, "M1")["tier"] == "B"  # no sigma: the error gate was not checked
    old = copy.deepcopy(mv)
    for p in old["players"]:
        del p["rally_zone_frames"]
    r = check(fd.find(old, pos, sigma=SIGMA), 1, "M1")
    assert r["tier"] == "B" and r["shown"] and "unchecked:halves" in r["notes"]
    # the same on the far half: B, and an absolute far-side depth is never shown
    mv.update(players=[player(1, "甲", "near", back=20.0), player(2, "乙", "near", back=20.0),
                       player(3, "丙", "far", back=60.0, depth=6.0, front=2.0), player(4, "丁", "far", back=20.0, depth=1.0, front=2.0)])
    doc = fd.find(mv, pos, sigma=SIGMA)
    assert check(doc, 3, "M1")["tier"] == "B" and check(doc, 3, "M1")["shown"]
    m3 = check(doc, 3, "M3")
    assert m3["tier"] == "C" and not m3["shown"]
    assert check(doc, 3, "D3")["tier"] == "C"


def test_tracking_gate_and_sample_size():
    mv, pos = doubles(back=45.0, depth=5.5, tracked=0.8)
    r = check(fd.find(mv, pos, sigma=SIGMA), 1, "M1")
    assert r["failed_gates"] == ["tracked"]
    mv, pos = doubles(back=45.0, depth=5.5)
    pos[0] = pair([1, 2], ["甲", "乙"], "near", close=40.0)
    assert fd.find(mv, pos, sigma=SIGMA)["players"][0]["improvements"] == ["D2", "M1"]
    for doc_part in (mv, *mv["players"], *pos):  # 6 rallies of 30 s: a small sample
        for k in ("rallies", "rally_distances_m", "rally_zone_frames", "rally_frames"):
            if k in doc_part:
                doc_part[k] = doc_part[k][:6]
    mv["in_play_s"] = 180.0
    for p in mv["players"]:
        p["in_play_s"] = 180.0
    for r in pos:
        r["analysed_s"] = 180.0
    doc = fd.find(mv, pos, sigma=SIGMA)
    assert doc["match"]["small_sample"] and len(doc["players"][0]["improvements"]) == 1
    assert check(doc, 1, "D2")["tier"] == "B"
    mv["in_play_s"] = 100.0
    doc = fd.find(mv, pos, sigma=SIGMA)
    assert doc["match"]["too_short"] and not doc["players"][0]["improvements"] and doc["players"][0]["strength"] is None


def test_pair_findings_go_to_both_partners_one_per_category():
    mv, pos = doubles()
    pos[0] = pair([1, 2], ["甲", "乙"], "near", transition=45.0, close=30.0)
    doc = fd.find(mv, pos, sigma=SIGMA)
    for p in doc["players"][:2]:
        assert len(p["improvements"]) == 1 and p["improvements"][0] in ("D1", "D2")  # both are 配合: only the worse one
    assert check(doc, 1, "D1")["shown"] and check(doc, 1, "D2")["shown"]
    assert doc["players"][2]["improvements"] == []


def stroke(pid, t, group, sure=True):
    return {"player_id": pid, "time_s": t, "group": group, "needs_review": not sure}


def test_overhead_strokes_and_hit_share():
    mv, pos = doubles()
    hits = [stroke(1, 10.0 + 40 * i, "高远/平高") for i in range(10)] + [stroke(1, 15.0, "杀球"), stroke(1, 300.0, "吊球")]
    hits += [stroke(1, 20.0 + 7 * i, "挑球") for i in range(60)] + [stroke(2, 20.0 + 30 * i, "挑球") for i in range(12)]
    hits += [stroke(1, 5.0, "高远/平高", sure=False)] * 5
    doc = fd.find(mv, pos, {"strokes": hits}, sigma=SIGMA)
    s1 = check(doc, 1, "S1")
    assert s1["shown"] and s1["tier"] == "B" and s1["numbers"]["overhead"] == 12 and s1["numbers"]["downward_pct"] == 16.7
    d5 = check(doc, 1, "D5")
    assert d5["shown"] and d5["numbers"]["leader"] == "甲" and check(doc, 2, "D5")["numbers"]["leader"] == "甲"
    assert check(doc, 2, "S1") is None
    few = fd.find(mv, pos, {"strokes": hits[:5]}, sigma=SIGMA)
    assert "sample" in check(few, 1, "S1")["failed_gates"]


def tech(pid, t, group, **pct):
    return {"player_id": pid, "time_s": t, "group": group, "ok": True, "type_needs_review": False,
            "metrics": {"contact_height": 0.3}, "percentiles": pct}


def test_technique_rules():
    mv, pos = doubles()
    strokes = [tech(1, 20.0 + 40 * i, "高远/平高", contact_height=40 if i % 3 == 2 else 5) for i in range(9)]
    strokes += [tech(2, 20.0 + 40 * i, "放网", stance=50, knee_deg=50) for i in range(9)]
    strokes += [tech(2, 25.0 + 40 * i, "吊球", disguise=95) for i in range(2)]
    doc = fd.find(mv, pos, technique={"strokes": strokes}, sigma=SIGMA)
    s2 = check(doc, 1, "S2")
    assert s2["shown"] and s2["kind"] == "improve" and s2["numbers"]["outside"] == 6 and len(s2["examples_s"]) == 3
    s3 = check(doc, 2, "S3")
    assert s3["kind"] == "strength" and s3["shown"]
    assert "sample" in check(doc, 2, "S4")["failed_gates"]


def rally(n, t, hits, winner, last_pid, last_side, kind=None, group="挑球"):
    return {"n": n, "start_s": t, "end_s": t + 8.0, "hits": hits, "dead_ball": False, "winner_side": winner, "confidence": "high",
            "ending": "error" if kind else "winner", "error": {"kind": kind, "how": ""} if kind else None,
            "last_hit": {"player_id": last_pid, "side": last_side, "group": group, "needs_review": False}}


def points(rallies, total):
    sides = {s: {"points": sum(1 for r in rallies if r["winner_side"] == s)} for s in ("near", "far")}
    players = []
    for pid, side in ((1, "near"), (2, "near"), (3, "far"), (4, "far")):
        mine = [r for r in rallies if r["last_hit"]["player_id"] == pid]
        players.append({"id": pid, "side": side, "winners": sum(1 for r in mine if r["ending"] == "winner"),
                        "unforced_errors": sum(1 for r in mine if r["error"] and r["error"]["kind"] == "unforced"),
                        "forced_errors": sum(1 for r in mine if r["error"] and r["error"]["kind"] == "forced")})
    return {"rallies_total": total, "rallies_judged": len(rallies), "sides": sides, "players": players, "rallies": rallies}


def test_points_rules_need_most_rallies_judged():
    mv, pos = doubles()
    rs = [rally(i, 40.0 * i, 2, "far", 1, "near", "unforced") for i in range(8)]
    rs += [rally(8 + i, 40.0 * (8 + i) % 470, 9, "near", 2, "near") for i in range(4)]
    doc = fd.find(mv, pos, points=points(rs, 14), sigma=SIGMA)
    p1 = check(doc, 1, "P1")
    assert p1["shown"] and p1["numbers"]["unforced_errors"] == 8 and p1["numbers"]["focus_group"] == "挑球"
    p2 = check(doc, 1, "P2")
    assert p2["shown"] and p2["numbers"]["short_lost_pct"] == 100.0 and check(doc, 3, "P2")["kind"] == "strength"
    assert doc["players"][0]["improvements"] == ["P2"]  # P1 and P2 are both 战术
    doc = fd.find(mv, pos, points=points(rs, 30), sigma=SIGMA)  # 12 of 30 judged: not enough
    assert check(doc, 1, "P1")["failed_gates"] == ["sample"] and not check(doc, 1, "P2")["shown"]


def test_cli_writes_findings(tmp_path, capsys):
    mv, pos = doubles(back=45.0, depth=5.5)
    (tmp_path / "a.movement.json").write_text(json.dumps(mv))
    (tmp_path / "a.positioning.json").write_text(json.dumps(pos))
    (tmp_path / "a.review.summary.json").write_text(json.dumps(
        {"players": [{"id": k, "position_sigma": v} for k, v in SIGMA.items()]}))
    assert main(["findings", str(tmp_path / "a.movement.json")]) == 0
    doc = json.loads((tmp_path / "a.findings.json").read_text())
    assert doc["schema"] == fd.SCHEMA and doc["players"][0]["improvements"] == ["M1"]
    assert "M1 回位不到位" in capsys.readouterr().out


def test_drill_library_covers_every_finding():
    lib = fd.load_drills()
    by_id = {d["id"]: d for d in lib["drills"]}
    assert len(by_id) == len(lib["drills"]) >= 40
    for d in lib["drills"]:
        assert 1 <= len(d["steps"]) <= 3 and 1 <= len(d["cues"]) <= 2, d["id"]
        assert d["name"] and d["volume"] and d["standard"] and d["people"] and d["equipment"], d["id"]
        assert set(d["findings"]) <= set(fd.RULES) and d["findings"], d["id"]
        assert set(d["formats"]) <= {"单打", "双打"} and set(d["source"]) <= set(lib["sources"]), d["id"]
    for rule in fd.RULES:
        formats = ["双打"] if rule in fd.PAIR_RULES else ["单打"] if rule == "M2" else ["单打", "双打"]
        assert sorted(lib["primary"][rule]) == sorted(formats), rule
        for fmt in formats:
            ids = fd.drills_for(rule, fmt, lib)
            assert ids and ids[0] == lib["primary"][rule][fmt], (rule, fmt)
            assert all(rule in by_id[i]["findings"] and fmt in by_id[i]["formats"] for i in ids), (rule, fmt)


def test_improvements_carry_drills():
    mv, pos = doubles(back=45.0, depth=5.5)
    doc = fd.find(mv, pos, sigma=SIGMA)
    assert check(doc, 1, "M1")["drills"][0] == "F07" and check(doc, 2, "M1")["drills"] == []
