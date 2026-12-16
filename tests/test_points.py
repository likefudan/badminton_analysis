import numpy as np

from badminton import points as P
from badminton.court import MARKERS, CourtCalibration
from conftest import Camera, marker_pixels

FPS = 30.0


def _calib(camera):
    return CourtCalibration(marker_pixels(camera, list(MARKERS)), camera.size)


def _stroke(t, pid, side, group="挑球", review=False):
    return {"frame": int(round(t * FPS)), "time_s": t, "player_id": pid, "side": side, "type": group,
            "group": group, "needs_review": review}


def _hands(camera, n, bends):
    """Two players standing with a hand at 0.45 body heights; `bends`: (player index, first row,
    last row, court point where the hand touches the floor)."""
    frames = np.arange(n)
    hands = []
    for k, side in enumerate(("near", "far")):
        height = np.full(n, 0.45)
        spot = np.tile(camera.project([(3.0, 3.0 if side == "near" else 10.0, 0.8)])[0], (n, 1))
        for who, a, b, xy in bends:
            if who == k:
                height[a:b + 1] = 0.05
                spot[a:b + 1] = camera.project([xy])[0]
        hands.append({"id": k + 1, "side": side, "height": height, "spot": spot, "down": height < P.PICK_HAND_BH})
    return hands, frames


def test_split_rallies_by_pause():
    s = [_stroke(t, 1, "near") for t in (0.0, 1.0, 2.0, 6.0, 7.0)]
    assert [len(g) for g in P.split_rallies(s, FPS)] == [3, 2]


def test_judge_spot_in_out_and_no_call():
    assert P.judge_spot((3.0, 2.0), False) | {"court_xy": 0} == {"court_xy": 0, "half": "near", "outside_m": 0.0, "in": True}
    assert P.judge_spot((0.2, 10.0), True)["in"] is True        # 0.26 m outside the singles line: still in
    assert P.judge_spot((0.2, 10.0), False)["outside_m"] == 0.0  # inside for doubles
    assert P.judge_spot((3.0, 14.0), False)["in"] is None        # 0.6 m long: too close to call
    out = P.judge_spot((3.0, 15.0), False)
    assert out["in"] is False and out["half"] == "far"


def test_spot_vote():
    assert P.spot_vote(P.judge_spot((3.0, 2.0), False)) == ("far", "界内")   # lay in the near half: far won
    assert P.spot_vote(P.judge_spot((3.0, 15.0), False)) == ("far", "出界")  # out behind the far side: far won
    assert P.spot_vote(P.judge_spot((3.0, 14.0), False)) == (None, None)
    assert P.spot_vote(P.judge_spot((3.0, 30.0), False)) == (None, None)     # not this court
    assert P.spot_vote(None) == (None, None)


def test_find_pickup_first_bend_and_its_court_spot(camera):
    hands, frames = _hands(camera, 300, [(1, 100, 110, (4.0, 9.0)), (0, 200, 210, (2.0, 2.0))])
    pick = P.find_pickup(hands, frames, FPS, 60, 300, _calib(camera), False)
    assert pick["player_id"] == 2 and pick["frame"] == 100 and pick["half"] == "far" and pick["in"] is True
    assert np.allclose(pick["court_xy"], (4.0, 9.0), atol=0.05)
    assert P.find_pickup(hands, frames, FPS, 120, 190, _calib(camera), False) is None
    hands, frames = _hands(camera, 300, [(0, 100, 102, (2.0, 2.0))])  # 0.1 s: a lunge, not a pick-up
    assert P.find_pickup(hands, frames, FPS, 60, 300, _calib(camera), False) is None


def test_find_track_end_needs_a_flight_from_the_hit():
    xy = np.full((200, 2), np.nan)
    assert P.find_track_end(xy, 10, 200, FPS) is None
    xy[12:40] = np.stack([np.linspace(100, 300, 28), np.linspace(100, 400, 28)], 1)
    end = P.find_track_end(xy, 10, 200, FPS)
    assert end["frame"] == 39 and end["descending"] and end["flight_s"] == round(29 / FPS, 2)
    xy[12:40, 1] = np.linspace(400, 100, 28)
    assert not P.find_track_end(xy, 10, 200, FPS)["descending"]
    assert P.find_track_end(xy, 0, 5, FPS) is None  # nothing seen before the next rally


def test_error_kind():
    slow = [_stroke(0.0, 2, "far", "高远/平高"), _stroke(1.2, 1, "near")]
    assert P.error_kind(slow, FPS) == "unforced"
    assert P.error_kind([_stroke(0.0, 2, "far", "杀球"), _stroke(1.2, 1, "near")], FPS) == "forced"
    assert P.error_kind([_stroke(0.0, 2, "far", "杀球", review=True), _stroke(1.2, 1, "near")], FPS) == "unforced"
    assert P.error_kind([_stroke(0.0, 2, "far"), _stroke(0.4, 1, "near")], FPS) == "forced"
    assert P.error_kind([_stroke(0.0, 1, "near")], FPS) == "unforced"


class _Scene:
    """judge_rallies with the skeleton replaced by ready-made hand heights."""

    def __init__(self, camera, n, bends, monkeypatch):
        self.calib = _calib(camera)
        hands, frames = _hands(camera, n, bends)
        monkeypatch.setattr(P, "hand_heights", lambda data, tracking: hands)
        self.data = {"frame": frames}
        self.xy = np.full((n, 2), np.nan)

    def judge(self, strokes, singles=False):
        if np.isfinite(self.xy).any():  # a shuttle track: it is also seen flying between the hits
            a, b = np.array([500.0, 300.0]), np.array([900.0, 600.0])
            for s, t in zip(strokes, strokes[1:]):
                if t["frame"] - s["frame"] <= 1.5 * FPS:
                    f = np.arange(s["frame"], t["frame"])
                    self.xy[f] = a + (b - a) * ((f - f[0]) / len(f))[:, None]
        return P.judge_rallies(strokes, self.xy, self.calib, FPS, singles, self.data, object())


def test_rallies_winner_error_and_dead_ball(camera, monkeypatch):
    strokes = (
        # rally 1: near's lift is the last hit, the shuttle is picked up in the near half: near's error (net)
        [_stroke(0.0, 2, "far", "发球"), _stroke(1.0, 1, "near"), _stroke(2.0, 2, "far", "高远/平高"), _stroke(3.2, 1, "near")]
        # the shuttle knocked back and caught: two hits, nobody bends
        + [_stroke(9.0, 1, "near", "高远/平高"), _stroke(10.0, 2, "far", "抽挡")]
        # rally 2: far's smash is the last hit, picked up in the near half: far's winner
        + [_stroke(15.0, 1, "near", "发球"), _stroke(16.0, 2, "far", "挑球"), _stroke(17.0, 1, "near"), _stroke(18.0, 2, "far", "杀球")]
        # rally 3: near hits last, the shuttle lies 1.6 m behind the far baseline: near's error (out)
        + [_stroke(25.0, 2, "far", "发球"), _stroke(26.0, 1, "near"), _stroke(27.0, 2, "far"), _stroke(28.0, 1, "near", "高远/平高")]
        # rally 4: nobody seen picking it up, no track: not called
        + [_stroke(35.0, 1, "near", "发球"), _stroke(36.0, 2, "far"), _stroke(37.0, 1, "near")]
    )
    bends = [(0, 150, 160, (3.0, 5.5)), (0, 600, 610, (2.0, 1.0)), (1, 900, 910, (3.0, 15.0))]
    rallies = _Scene(camera, 1300, bends, monkeypatch).judge(strokes)
    assert [r["n"] for r in rallies] == [1, 0, 2, 3, 4] and [r["dead_ball"] for r in rallies] == [False, True, False, False, False]
    r1, _, r2, r3, r4 = rallies
    assert (r1["winner_side"], r1["ending"], r1["error"]) == ("far", "error", {"kind": "unforced", "how": "没过网"})
    assert (r2["winner_side"], r2["ending"], r2["confidence"]) == ("far", "winner", "high")
    assert (r3["winner_side"], r3["ending"], r3["error"]) == ("far", "error", {"kind": "unforced", "how": "出界"})
    assert r4["winner_side"] is None and r4["ending"] is None

    doc = P.points_json(strokes, rallies, FPS, names={"1": "小王"})
    assert (doc["rallies_total"], doc["rallies_judged"], doc["dead_ball_runs"]) == (4, 3, 1)
    assert doc["sides"]["far"] == {"points": 3, "winners": 1, "opponent_errors": 2, "opponent_unforced_errors": 2}
    near, far = doc["players"]
    assert near["name"] == "小王" and near["hits"] == 8 and (near["errors"], near["unforced_errors"]) == (2, 2)
    assert near["errors_by_type"] == {"挑球": 1, "高远/平高": 1}
    assert far["winners"] == 1 and far["winners_by_type"] == {"杀球": 1} and far["hits"] == 7  # the knock-back is not counted
    assert far["strokes"]["发球"] == 2
    lines = P.summary_lines(doc)
    assert "4 个回合" in lines[0] and "小王" in "".join(lines)
    text = "\n".join(P.digest_text(P.digest(doc)))
    assert "回合 2" in text and "制胜球" in text and "主动失误（出界）" in text and "回合 4" not in text


def test_track_end_alone_is_a_guess_and_not_counted(camera, monkeypatch):
    strokes = [_stroke(0.0, 2, "far", "发球"), _stroke(1.0, 1, "near"), _stroke(2.0, 2, "far", "吊球")]
    scene = _Scene(camera, 400, [], monkeypatch)
    a, b = camera.project([(3.0, 9.0, 2.0)])[0], camera.project([(3.0, 4.0, 0.0)])[0]
    scene.xy[62:90] = np.linspace(a, b, 28)
    (r,) = scene.judge(strokes)
    assert (r["winner_side"], r["confidence"], r["ending"]) == ("far", "low", "winner")
    doc = P.points_json(strokes, [r], FPS)
    assert doc["rallies_judged"] == 0 and doc["rallies_guessed"] == 1 and doc["sides"]["far"]["points"] == 0
    assert doc["players"][1]["winners"] == 0
    assert P.digest(doc)["rallies"][0]["winner_side"] is None


def test_shuttle_out_in_the_last_hitters_own_half_is_doubtful(camera, monkeypatch):
    # far "hit last" yet the shuttle lies behind far's own baseline: a later hit by near was missed
    strokes = [_stroke(0.0, 1, "near", "发球"), _stroke(1.0, 2, "far"), _stroke(2.0, 1, "near"), _stroke(3.0, 2, "far")]
    (r,) = _Scene(camera, 400, [(1, 150, 160, (3.0, 15.0))], monkeypatch).judge(strokes)
    assert r["winner_side"] == "far" and r["confidence"] == "low"


def test_labels_override_the_program_and_count(camera, monkeypatch, tmp_path):
    strokes = (
        [_stroke(0.0, 2, "far", "发球"), _stroke(1.0, 1, "near"), _stroke(2.0, 2, "far", "高远/平高"), _stroke(3.2, 1, "near")]
        + [_stroke(9.0, 1, "near", "高远/平高"), _stroke(10.0, 2, "far", "抽挡")]
        + [_stroke(15.0, 1, "near", "发球"), _stroke(16.0, 2, "far", "挑球"), _stroke(17.0, 1, "near"), _stroke(18.0, 2, "far", "杀球")]
    )
    rallies = _Scene(camera, 700, [(0, 150, 160, (3.0, 5.5))], monkeypatch).judge(strokes)
    assert [r["n"] for r in rallies] == [1, 0, 2] and rallies[2]["winner_side"] is None
    path = tmp_path / "v.points.labels.csv"
    # frames as the page showed them, one or two frames off after a re-run; 9999 matches nothing
    path.write_text("frame,winner,note\n301,far,\n541,near,接得好\n96,none,\n9999,far,\n")
    labels = P.load_labels(path)
    assert P.apply_labels(rallies, labels, FPS) == 3
    r1, knock, r2 = rallies
    assert r1["dead_ball"] and r1["n"] == 0 and r1["confidence"] == "manual" and r1["program"]["winner_side"] == "far"
    # a person says the two-hit run was a rally, won by far's last shot
    assert (knock["n"], knock["winner_side"], knock["ending"], knock["confidence"]) == (1, "far", "winner", "manual")
    # and that near won the one the program could not call: far's smash was the error
    assert (r2["n"], r2["winner_side"], r2["ending"]) == (2, "near", "error")
    assert r2["error"] == {"kind": "unforced", "how": None}
    doc = P.points_json(strokes, rallies, FPS)
    assert (doc["rallies_total"], doc["rallies_judged"], doc["rallies_labelled"]) == (2, 2, 3)
    assert doc["sides"]["far"]["points"] == 1 and doc["sides"]["near"]["points"] == 1
    far = doc["players"][1]
    assert far["winners"] == 1 and far["errors"] == 1 and far["errors_by_type"] == {"杀球": 1}
    text = "\n".join(P.digest_text(P.digest(doc)))
    assert "3 个是球友在结果页上自己标的" in text and "近端得分（人标的）" in text


def test_a_let_stays_a_rally_out_of_the_score(camera, monkeypatch, tmp_path):
    strokes = (
        [_stroke(0.0, 2, "far", "发球"), _stroke(1.0, 1, "near"), _stroke(2.0, 2, "far", "高远/平高"), _stroke(3.2, 1, "near")]
        + [_stroke(9.0, 1, "near", "高远/平高"), _stroke(10.0, 2, "far", "抽挡")]
        + [_stroke(15.0, 1, "near", "发球"), _stroke(16.0, 2, "far", "挑球"), _stroke(17.0, 1, "near"), _stroke(18.0, 2, "far", "杀球")]
    )
    rallies = _Scene(camera, 700, [(0, 150, 160, (3.0, 5.5))], monkeypatch).judge(strokes)
    path = tmp_path / "v.points.labels.csv"
    path.write_text("frame,winner,note\n96,let,\n541,near,\n")
    assert P.apply_labels(rallies, P.load_labels(path), FPS) == 2
    let = rallies[0]
    # 无效回合: a rally with its number and its hits, but no one won it
    assert (let["dead_ball"], let["n"], let["winner_side"], let["ending"], let["let"]) == (False, 1, None, None, True)
    doc = P.points_json(strokes, rallies, FPS)
    assert (doc["rallies_total"], doc["rallies_judged"], doc["let_rallies"]) == (2, 2, 1)
    assert doc["sides"]["far"]["points"] == 0 and doc["sides"]["near"]["points"] == 1
    assert sum(p["hits"] for p in doc["players"]) == 8  # the let's four hits and the rally's four; not the knock's two
    assert "1 个是无效回合" in P.summary_lines(doc)[0]
    d = P.digest(doc)
    assert d["let_rallies"] == 1 and d["rallies"][0]["let"] and "1 个是球友标的无效回合" in P.digest_text(d)[0]
    # taken back to near: no longer a let
    P.apply_labels(rallies, [{"frame": 96, "winner": "near", "note": ""}], FPS)
    assert "let" not in rallies[0] and "let_rallies" not in P.points_json(strokes, rallies, FPS)


def test_unsure_strokes_are_counted_apart_by_their_likeliest_group():
    strokes = [_stroke(0.0, 1, "near", "发球"), _stroke(1.0, 2, "far", "吊球", review=True),
               _stroke(2.0, 1, "near", "挑球"), _stroke(3.0, 2, "far", "吊球", review=True)]
    rally = {"start_s": 0.0, "end_s": 3.0, "dead_ball": False, "confidence": "high", "ending": "winner",
             "winner_side": "far", "error": None,
             "last_hit": {"player_id": 2, "side": "far", "type": "吊球", "group": "吊球", "needs_review": True}}
    far = P.player_table(strokes, [rally])[1]
    assert far["strokes"] == {} and far["strokes_guess"] == {"吊球": 2} and far["hits_unsure"] == 2
    assert far["winners_by_type"] == {"吊球?": 1}
    doc = P.points_json(strokes, [rally], FPS)
    assert any("猜是：吊球 2" in line for line in P.summary_lines(doc))


def _moving(n, spans):
    m = np.zeros(n, bool)
    for a, b in spans:
        m[int(a * FPS):int(b * FPS)] = True
    return m


def test_hits_before_the_serve_are_not_part_of_the_rally():
    # the shuttle knocked back (0.0, 1.2: nothing moving after), then a serve by a player standing still and a rally
    strokes = [_stroke(0.0, 1, "near"), _stroke(1.2, 2, "far"),
               _stroke(2.6, 2, "far", "发球"), _stroke(3.8, 1, "near"), _stroke(5.0, 2, "far"), _stroke(7.4, 1, "near")]
    moving = _moving(400, [(0.0, 1.1), (2.6, 9.0)])
    speeds = [1.5, 1.0, 0.1, 1.2, 1.4, 1.1]
    runs = P.split_play(strokes, FPS, moving, speeds)
    assert [len(r["hits"]) for r in runs] == [2, 4]
    assert [(r["rally"], r["seen"]) for r in runs] == [(False, False), (True, True)]
    # one run by the pauses alone: this is what put the knock-back into the rally
    assert [len(g) for g in P.split_rallies(strokes, FPS)] == [6]


def test_a_run_without_a_serve_needs_three_hits():
    two = [_stroke(0.0, 1, "near"), _stroke(0.8, 2, "far")]
    three = two + [_stroke(1.6, 1, "near")]
    moving = _moving(100, [])
    assert [r["rally"] for r in P.split_play(two, FPS, moving, [1.0, 1.0])] == [False]
    assert [r["rally"] for r in P.split_play(two, FPS, moving, [0.2, 1.0])] == [True]
    assert [r["rally"] for r in P.split_play(three, FPS, moving, [1.0, 1.0, 1.0])] == [True]
    same_side = [_stroke(0.0, 1, "near"), _stroke(0.8, 1, "near"), _stroke(1.6, 1, "near")]
    assert [r["rally"] for r in P.split_play(same_side, FPS, moving, [0.2, 1.0, 1.0])] == [False]


def test_shuttle_moving_and_where_the_rally_ends():
    xy = np.full((300, 2), np.nan)
    xy[30:90] = np.stack([np.linspace(100, 1300, 60), np.linspace(200, 500, 60)], 1)  # flying
    xy[90:200] = xy[89]  # lying on the floor
    m = P.shuttle_moving(xy, FPS, 1080)
    assert m[40:85].all() and not m[100:].any() and not m[:20].any()
    assert 2.9 <= P.rally_end(45, None, m, FPS) <= 3.2  # last hit at 1.5 s, the shuttle stops at about 3 s
    assert P.rally_end(45, 80, m, FPS) == round(80 / FPS - P.END_GUARD_S, 3)  # never into the next hit
    assert P.rally_end(150, None, m, FPS) == round(150 / FPS + P.DEAD_AFTER_S, 3)  # nothing moving: just after the hit


def test_rally_starts_and_ends_come_from_the_shuttle(camera, monkeypatch):
    strokes = [_stroke(1.0, 1, "near"), _stroke(2.0, 2, "far"), _stroke(3.0, 1, "near"),
               _stroke(10.0, 2, "far"), _stroke(11.0, 1, "near")]
    scene = _Scene(camera, 400, [], monkeypatch)
    scene.xy[30] = (500.0, 300.0)
    scene.xy[270:300] = np.linspace((500.0, 300.0), (900.0, 600.0), 30)
    rallies = scene.judge(strokes)
    assert [(r["hits"], r["dead_ball"], r["serve_seen"]) for r in rallies] == [(3, False, False), (2, False, False)]
    first, second = rallies
    assert first["start_s"] == 1.0 - P.START_LEAD_S and first["end_s"] >= 3.0
    assert second["start_s"] == round(270 / FPS - P.START_LEAD_S, 3)  # the shuttle is seen from frame 270, the hit is at 300
    P.check_rallies([{"start_s": r["start_s"], "end_s": r["end_s"]} for r in rallies])


def _tidy(strokes, speeds, moving):
    xy = np.full((len(moving), 2), np.nan)
    runs = P.tidy_runs(P.split_play(strokes, FPS, moving, speeds), FPS, moving, xy)
    return [(len(r["hits"]), r["rally"]) for r in runs]


def test_the_last_hits_cut_off_a_rally_join_it():
    # a rally, the shuttle still for a moment (the track lost it), then two more hits
    rally = [_stroke(t, 1 + i % 2, ("near", "far")[i % 2]) for i, t in enumerate((1.0, 1.8, 2.6))]
    tail = [_stroke(4.6, 2, "far"), _stroke(5.4, 1, "near")]
    moving = _moving(400, [(1.0, 3.2), (4.0, 6.0)])
    assert _tidy(rally + tail, [0.2, 1, 1, 1, 1], moving) == [(5, True)]
    late = [_stroke(5.6, 2, "far"), _stroke(6.4, 1, "near")]  # starts 2.4 s after the rally ended: its own run
    assert _tidy(rally + late, [0.2, 1, 1, 1, 1], _moving(400, [(1.0, 3.2), (5.0, 7.0)])) == [(3, True), (2, False)]


def test_a_rally_cut_in_two_is_one():
    a = [_stroke(t, 1 + i % 2, ("near", "far")[i % 2]) for i, t in enumerate((0.2, 1.0, 1.8, 2.6))]
    b = [_stroke(t, 1 + i % 2, ("near", "far")[i % 2]) for i, t in enumerate((4.0, 4.8, 5.6, 6.4))]
    moving = _moving(400, [(0.2, 3.2), (3.95, 7.0)])  # too little moving between 2.6 and 4.0 to link them
    assert _tidy(a + b, [0.2, 1, 1, 1, 1, 1, 1, 1], moving) == [(8, True)]
    # the second starts with a serve: two rallies
    assert _tidy(a + b, [0.2, 1, 1, 1, 0.2, 1, 1, 1], moving) == [(4, True), (4, True)]


def test_the_shuttle_hit_over_to_the_server_is_no_rally():
    feed = [_stroke(t, 1 + i % 2, ("near", "far")[i % 2]) for i, t in enumerate((1.0, 1.8, 2.6))]
    serve = [_stroke(t, 1 + i % 2, ("near", "far")[i % 2]) for i, t in enumerate((6.0, 6.8, 7.6, 8.4))]
    moving = _moving(400, [(1.0, 3.0), (5.8, 9.0)])
    assert _tidy(feed + serve, [0.2, 1, 1, 0.2, 1, 1, 1], moving) == [(3, False), (4, True)]
    later = [dict(s, frame=s["frame"] + 150, time_s=s["time_s"] + 5.0) for s in serve]  # 5 s more: a short rally of its own
    assert _tidy(feed + later, [0.2, 1, 1, 0.2, 1, 1, 1], _moving(400, [(1.0, 3.0), (10.8, 14.0)])) == [(3, True), (4, True)]


def test_rally_start_goes_back_to_where_the_shuttle_is_first_seen():
    xy = np.full((300, 2), np.nan)
    xy[130:150] = 5.0
    xy[156:200] = 5.0  # a short hole: the same flight
    assert P.rally_start(190, 0, xy, FPS) == round(130 / FPS - P.START_LEAD_S, 3)
    assert P.rally_start(190, 140, xy, FPS) == round(140 / FPS, 3)  # never before the run before ended
    assert P.rally_start(190, 0, np.full((300, 2), np.nan), FPS) == round(190 / FPS - P.START_LEAD_S, 3)
    xy[130:150] = np.nan
    xy[120:140] = 5.0  # a hole longer than SEEN_HOLE_S: another flight
    assert P.rally_start(190, 0, xy, FPS) == round(156 / FPS - P.START_LEAD_S, 3)
    xy[:] = 5.0  # seen all along: at most START_BACK_S back
    assert P.rally_start(190, 0, xy, FPS) == round((190 - 75) / FPS - P.START_LEAD_S, 3)
