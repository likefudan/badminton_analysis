"""Coach findings: what the short coach report is allowed to say.

The program decides the conclusions here, from the numbers the earlier steps
wrote (movement, positioning, strokes, technique, points). The report template
and the chat model only word them. Nothing here looks at video.

Sixteen rules (M = movement, D = doubles teamwork, S = strokes, P = points).
Each rule measures one thing for one player and says whether it is a thing to
improve (`fired`), a strength (`good`) or neither. A measurement only becomes a
finding when it passes the gates:

  sample   enough rallies / strokes / judged points behind the number;
  tracked  the player was followed for at least MIN_TRACKED_PCT of the in-play time;
  error    the difference is larger than the measuring error: zone shares are
           counted again with the zone line moved by SIGMA_K position sigmas
           against the finding, comparisons need MIN_DIFF_PCT points;
  halves   it holds in the first and in the second half of the session too
           (with HALF_SLACK); this stops most one-off results.

Tiers: A = can be stated plainly, B = worded with "可能", C = never shown.
A far-side player's A findings count as B (their positions are less exact), and so does a
finding whose error or halves gate could not be checked (old result files
without the per-rally counts, no court calibration).

Every threshold below is a first value, tuned on the user's own recordings
(docs/coach_findings.md has what they gave).
"""

from __future__ import annotations

import json
from pathlib import Path

from .court import NET_Y, WIDTH

DRILLS_PATH = Path(__file__).with_name("coach_drills.json")


def load_drills(path: str | Path | None = None) -> dict:
    """The drill library (coach_drills.json): what to practise for each finding."""
    return json.loads(Path(path or DRILLS_PATH).read_text(encoding="utf-8"))


def drills_for(rule: str, fmt: str, library: dict) -> list[str]:
    """Drill ids for a finding in a singles / doubles report: the default one first, then the others that fit."""
    first = library.get("primary", {}).get(rule, {}).get(fmt)
    rest = [d["id"] for d in library.get("drills", []) if rule in d["findings"] and fmt in d["formats"] and d["id"] != first]
    return ([first] if first else []) + rest

SCHEMA = "badminton.findings/1"

# --- gates ---------------------------------------------------------------------------
MIN_RALLIES, MIN_IN_PLAY_S = 10, 300.0  # below this: a small sample (one improvement at most, worded as B)
FLOOR_RALLIES, FLOOR_IN_PLAY_S = 4, 120.0  # below this: no findings at all
MIN_TRACKED_PCT = 90.0
SIGMA_K = 2.0
MIN_DIFF_PCT = 10.0
HALF_SLACK_PCT = 5.0  # a percentage must hold in each half within this many points of its threshold
EXAMPLE_MIN_S = 4.0  # a rally shorter than this is not used as an example
MAX_EXAMPLES = 3
TIER_WEIGHT = {"A": 1.0, "B": 0.7}
MAX_IMPROVEMENTS = 2

# --- thresholds ------------------------------------------------------------------------
M1_BACK_PCT, M1_PARTNER_DIFF, M1_GOOD_BACK_PCT = 35.0, 15.0, 25.0
M2_SIDE_PCT = 62.0
M3_FRONT_PCT, M3_OPP_DIFF, M3_GOOD_FRONT_PCT = 10.0, 10.0, 20.0  # M3_OPP_DIFF: against the partner (doubles)
M4_DROP_PCT, M4_GOOD_DROP_PCT, M4_MIN_RALLIES = 15.0, 5.0, 9
M5_LONG_PCTL, M5_DIFF_PCT, M5_MIN_LONG = 75.0, 25.0, 4
D1_TRANSITION_PCT, D1_GOOD_PCT = 35.0, 25.0
D2_CLOSE_PCT, D2_GOOD_PCT = 25.0, 5.0
D3_ZONE_PCT = 40.0
D4_SWAPS_PER_MIN, D4_BACK_PCT, D4_GOOD_SWAPS_PER_MIN = 1.0, 50.0, 2.0
D5_SHARE_PCT, D5_MIN_HITS, D5_GOOD_BAND = 65.0, 30, (45.0, 55.0)
S1_DOWN_PCT, S1_MIN, S1_GOOD_PCT = 35.0, 8, 60.0
S_MIN_STROKES = 5  # S2-S4
S_GOOD_SHARE_PCT = 70.0
S3_BAD_SHARE_PCT = 66.7  # S3 at "more than half" fired for 9 of 14 near players of the sessions checked
P_MIN_JUDGED = 10
P1_MIN_UNFORCED, P1_SHARE, P1_GOOD_RATIO, P1_MIN_WINNERS = 3, 0.5, 2.0, 3
P2_HITS, P2_LOST_PCT, P2_MIN = 3, 60.0, 6

OVERHEAD = ("杀球", "高远/平高", "吊球")
DOWNWARD = ("杀球", "吊球")
NET_GROUPS = ("放网", "勾对角", "挑球", "推扑")
COUNTED = ("high", "manual")  # points.py: calls that count
OTHER = {"near": "far", "far": "near"}
ZONE_ZH = {"front_left": "前场左侧", "front_right": "前场右侧", "mid_left": "中场左侧", "mid_right": "中场右侧",
           "back_left": "后场左侧", "back_right": "后场右侧"}
PAIR_ZONES = ("front_left", "front_right", "mid_left", "mid_right", "back_left", "back_right")  # positioning.ZONES

# id: (finding, strength or None, category, tier, how well it can be trained, severity scale)
RULES = {
    "M1": ("回位不到位，停在后场", "打完能回到中场", "步法", "A", 1.0, 15.0),
    "M2": ("站位偏一侧", None, "步法", "A", 0.9, 15.0),
    "M3": ("上网少", "上网积极", "步法", "A", 0.9, 10.0),
    "M4": ("后半段跑不动", "体能保持到最后", "体能", "A", 0.6, 15.0),
    "M5": ("长回合吃亏", "长回合占优", "体能", "B", 0.6, 25.0),
    "D1": ("进攻时没有形成前后站位", "两人站位清楚", "配合", "A", 0.9, 15.0),
    "D2": ("两人站得太近", None, "配合", "A", 1.0, 15.0),
    "D3": ("固定有一块空当", None, "配合", "A", 0.8, 15.0),
    "D4": ("很少轮转，一人固定在后场", "轮转积极", "配合", "A", 0.9, 1.0),
    "D5": ("一个人包揽击球", "两人击球分工均衡", "配合", "B", 0.7, 15.0),
    "S1": ("后场被动回高球多，下压少", "后场下压多，主动进攻", "战术", "B", 1.0, 20.0),
    "S2": ("击球点偏低", "击球点高", "击球", "B", 1.0, 30.0),
    "S3": ("上网步子小或膝盖太直", "上网弓步到位", "姿势", "B", 0.9, 30.0),
    "S4": ("吊球容易被看出来", "吊球和杀球动作一致", "击球", "B", 0.8, 30.0),
    "P1": ("主动失误多", "制胜球多、主动失误少", "战术", "B", 0.8, 0.5),
    "P2": ("发接发三拍内丢分多", "发接发三拍内得分多", "战术", "B", 0.9, 25.0),
}
# far-side numbers that are never shown: an absolute depth on the far half is off by more than its
# sigma (every far player of the seven sessions checked stood "at the back" 45-75% of the time, the
# same people 10-25% when on the near half), so only comparisons within the far pair are used there
FAR_NEVER = ("M1_singles", "M3", "D3")


def _r1(x: float) -> float:
    return round(float(x), 1)


def _pct(a: float, b: float) -> float:
    return _r1(100.0 * a / b) if b else 0.0


# --- what the rules read -----------------------------------------------------------------


class Context:
    """The input documents, and the things several rules need from them."""

    def __init__(self, movement: dict, positioning: list | None = None, strokes: dict | None = None,
                 points: dict | None = None, technique: dict | None = None, sigma: dict | None = None):
        self.movement = movement
        self.players = movement["players"]
        self.by_id = {p["id"]: p for p in self.players}
        self.pairs = [r for r in (positioning or []) if "formation_pct" in r]
        self.points = points if points and points.get("rallies") is not None else None
        self.technique = technique
        self.sigma = {int(k): v for k, v in (sigma or {}).items() if v}
        self.library = load_drills()
        self.in_play_s = float(movement.get("in_play_s", 0.0))
        self.rallies = movement.get("rallies", [])
        self.lengths = [r["end_s"] - r["start_s"] for r in self.rallies]
        per_side = {s: sum(1 for p in self.players if p.get("side") == s) for s in ("near", "far")}
        self.doubles = per_side["near"] == 2 and per_side["far"] == 2
        self.singles = per_side["near"] == 1 and per_side["far"] == 1
        # the session in two: the first `half` rallies hold at least half of the in-play time
        self.half = 0
        total, run = sum(self.lengths), 0.0
        for i, length in enumerate(self.lengths):
            run += length
            if run >= total / 2:
                self.half = i + 1
                break
        self.half = min(max(self.half, 1), max(len(self.rallies) - 1, 1))
        self.half_time_s = self.rallies[self.half]["start_s"] if self.half < len(self.rallies) else float("inf")
        dead = [(r["start_s"], r["end_s"]) for r in (self.points or {}).get("rallies", []) if r.get("dead_ball")]
        self.hits = [s for s in (strokes or {}).get("strokes", [])
                     if s.get("player_id") is not None and not any(a <= s["time_s"] <= b for a, b in dead)]
        self.small = len(self.rallies) < MIN_RALLIES or self.in_play_s < MIN_IN_PLAY_S
        self.too_short = len(self.rallies) < FLOOR_RALLIES or self.in_play_s < FLOOR_IN_PLAY_S

    def tracked_pct(self, p: dict) -> float:
        return _pct(p.get("in_play_s", 0.0), self.in_play_s)

    def partner(self, p: dict) -> dict | None:
        mates = [q for q in self.players if q.get("side") == p.get("side") and q["id"] != p["id"]]
        return mates[0] if len(mates) == 1 else None

    def opponents(self, p: dict) -> list[dict]:
        return [q for q in self.players if q.get("side") == OTHER.get(p.get("side"))]

    def pair(self, p: dict) -> dict | None:
        return next((r for r in self.pairs if p["id"] in r.get("ids", [])), None)

    def halves(self, rows: list) -> tuple[list, list] | None:
        """Per-rally rows summed over the first and the second half (None: no such rows)."""
        if not rows or len(rows) != len(self.rallies) or len(rows) < 2:
            return None
        width = len(rows[0])
        return tuple([sum(r[k] for r in part) for k in range(width)] for part in (rows[:self.half], rows[self.half:]))

    def examples(self, score_of, n: int = MAX_EXAMPLES) -> list[float]:
        """Start times of the rallies where score_of(i) is highest (None: do not use), in time order."""
        scored = [(score_of(i), i) for i in range(len(self.rallies)) if self.lengths[i] >= EXAMPLE_MIN_S]
        scored = sorted(((s, i) for s, i in scored if s is not None and s > 0), key=lambda x: (-x[0], x[1]))[:n]
        return [_r1(self.rallies[i]["start_s"]) for i in sorted(i for _, i in scored)]


def zone_share_shifted(heatmap: dict, side: str, what: str, shift_m: float) -> float | None:
    """Share (%) of a player's in-play positions in a zone, counted from the heatmap cells with
    the zone line moved by shift_m. what: "back" (deeper than the back third's line + shift),
    "front" (nearer the net than the front third's line + shift), "left" (left of the centre
    line + shift, from the player's own view; negative shift = further left)."""
    try:
        counts, xe, ye = heatmap["counts"], heatmap["x_edges"], heatmap["y_edges"]
    except (KeyError, TypeError):
        return None
    total = inside = 0
    third = NET_Y / 3
    for j, row in enumerate(counts):
        yc = (ye[j] + ye[j + 1]) / 2
        depth = NET_Y - yc if side == "near" else yc - NET_Y
        for i, c in enumerate(row):
            if not c:
                continue
            xc = (xe[i] + xe[i + 1]) / 2
            from_left = xc if side == "near" else WIDTH - xc  # metres from the player's left sideline
            total += c
            if what == "back":
                inside += c if depth >= 2 * third + shift_m else 0
            elif what == "front":
                inside += c if depth < third + shift_m else 0
            else:
                inside += c if from_left < WIDTH / 2 + shift_m else 0
    return _pct(inside, total) if total else None


def _spread(times: list[float], n: int = MAX_EXAMPLES) -> list[float]:
    """Up to n of the times, spread over the session."""
    times = sorted(times)
    if len(times) <= n:
        return [_r1(t) for t in times]
    return [_r1(times[round(k * (len(times) - 1) / (n - 1))]) for k in range(n)]


def _check(rule: str, value, threshold, unit: str, *, fired: bool = False, good: bool = False, excess: float = 0.0,
           numbers: dict | None = None, gates: dict | None = None, examples: list | None = None,
           target: dict | None = None, variant: str = "", never_far: bool = False, shared: bool = False) -> dict:
    return {"rule": rule, "variant": variant, "value": value, "threshold": threshold, "unit": unit,
            "fired": bool(fired), "good": bool(good), "excess": excess, "numbers": numbers or {},
            "gates": gates or {}, "examples_s": examples or [], "target": target, "never_far": never_far,
            "shared": shared}


# --- movement rules ----------------------------------------------------------------------


def rule_m1(c: Context, p: dict) -> dict | None:
    z = p.get("zones_pct") or {}
    if "back" not in z:
        return None
    back = z["back"]
    rows = p.get("rally_zone_frames")
    h = c.halves(rows)
    sg = c.sigma.get(p["id"])
    mate = c.partner(p) if c.doubles else None
    if mate is None:
        robust = zone_share_shifted(p.get("heatmap"), p["side"], "back", SIGMA_K * sg["along_m"]) if sg else None
        half_vals = [_pct(x[2], x[4]) for x in h] if h else None
        fired, good = back >= M1_BACK_PCT, back <= M1_GOOD_BACK_PCT
        gates = {"error": None if robust is None else (robust >= M1_BACK_PCT if fired else True),
                 "halves": None if half_vals is None else all(
                     (v >= M1_BACK_PCT - HALF_SLACK_PCT) if fired else (v <= M1_GOOD_BACK_PCT + HALF_SLACK_PCT)
                     for v in half_vals)}
        ex = c.examples(lambda i: _pct(rows[i][2], rows[i][4]) if rows[i][4] else None) if rows and fired else []
        return _check("M1", back, M1_BACK_PCT, "%", fired=fired, good=good, variant="singles",
                      excess=back - M1_BACK_PCT if fired else M1_GOOD_BACK_PCT - back,
                      numbers={"back_pct": back, "mid_pct": z.get("mid"), "back_pct_halves": half_vals,
                               "back_pct_if_line_moved": robust},
                      gates=gates, examples=ex, target={"back_pct_below": M1_BACK_PCT - 5.0}, never_far=True)
    mback = (mate.get("zones_pct") or {}).get("back")
    if mback is None:
        return None
    diff = _r1(back - mback)
    msg = c.sigma.get(mate["id"])
    robust = None
    if sg and msg:
        own = zone_share_shifted(p.get("heatmap"), p["side"], "back", SIGMA_K * sg["along_m"])
        other = zone_share_shifted(mate.get("heatmap"), mate["side"], "back", -SIGMA_K * msg["along_m"])
        robust = _r1(own - other) if own is not None and other is not None else None
    mh = c.halves(mate.get("rally_zone_frames"))
    half_vals = [_r1(_pct(a[2], a[4]) - _pct(b[2], b[4])) for a, b in zip(h, mh)] if h and mh else None
    fired = diff >= M1_PARTNER_DIFF
    mrows = mate.get("rally_zone_frames")
    ex = c.examples(lambda i: (_pct(rows[i][2], rows[i][4]) - _pct(mrows[i][2], mrows[i][4]))
                    if rows[i][4] and mrows[i][4] else None) if fired and rows and mrows and len(rows) == len(mrows) else []
    return _check("M1", diff, M1_PARTNER_DIFF, "个百分点", fired=fired, variant="doubles", excess=diff - M1_PARTNER_DIFF,
                  numbers={"back_pct": back, "partner_back_pct": mback, "diff_pct": diff, "partner": mate["name"],
                           "diff_pct_halves": half_vals, "diff_pct_if_lines_moved": robust},
                  gates={"error": None if robust is None else robust >= MIN_DIFF_PCT,
                         "halves": None if half_vals is None else all(v >= M1_PARTNER_DIFF - HALF_SLACK_PCT for v in half_vals)},
                  examples=ex, target={"diff_pct_below": MIN_DIFF_PCT})


def rule_m2(c: Context, p: dict) -> dict | None:
    """Singles only: in doubles each partner looks after one side, so standing on one side is the job."""
    z = p.get("zones_pct") or {}
    if not c.singles or "left" not in z:
        return None
    side = "left" if z["left"] >= z.get("right", 0.0) else "right"
    share = z[side]
    h = c.halves(p.get("rally_zone_frames"))
    half_vals = None
    if h:
        half_vals = [_pct(x[3], x[4]) if side == "left" else _pct(x[4] - x[3], x[4]) for x in h]
    sg = c.sigma.get(p["id"])
    robust = None
    if sg:
        left = zone_share_shifted(p.get("heatmap"), p["side"], "left", (-1 if side == "left" else 1) * SIGMA_K * sg["across_m"])
        robust = None if left is None else (left if side == "left" else _r1(100.0 - left))
    fired = share >= M2_SIDE_PCT
    return _check("M2", share, M2_SIDE_PCT, "%", fired=fired, excess=share - M2_SIDE_PCT,
                  numbers={"side": side, "side_pct": share, "side_pct_halves": half_vals, "side_pct_if_line_moved": robust},
                  gates={"error": None if robust is None else robust >= M2_SIDE_PCT,
                         "halves": None if half_vals is None else all(v >= M2_SIDE_PCT - HALF_SLACK_PCT for v in half_vals)},
                  target={"side_pct_below": M2_SIDE_PCT - 5.0})


def rule_m3(c: Context, p: dict) -> dict | None:
    """Rarely at the net. The first plan compared with the opponents' front share; they are always on
    the other half, and the far half's front share is too low in every session checked (2-3% against
    10-28% for the same people on the near half: at the net they are hidden behind the tape and the
    near pair and drop out of the tracking). So: the player's own share, and in doubles the partner's."""
    z = p.get("zones_pct") or {}
    if "front" not in z:
        return None
    front = z["front"]
    rows = p.get("rally_zone_frames")
    h = c.halves(rows)
    sg = c.sigma.get(p["id"])
    mate = c.partner(p) if c.doubles else None
    mfront = (mate.get("zones_pct") or {}).get("front") if mate else None
    half_vals = [_pct(x[0], x[4]) for x in h] if h else None
    shifted = lambda k: zone_share_shifted(p.get("heatmap"), p["side"], "front", k * SIGMA_K * sg["along_m"]) if sg else None  # noqa: E731
    low, high = front <= M3_FRONT_PCT, front >= M3_GOOD_FRONT_PCT
    numbers = {"front_pct": front, "front_pct_halves": half_vals}
    error = halves = None
    if mfront is None:
        fired, good = low, high
    else:
        diff = _r1(mfront - front)
        msg = c.sigma.get(mate["id"])
        robust = None
        if sg and msg:
            own, other = shifted(1), zone_share_shifted(mate.get("heatmap"), mate["side"], "front", -SIGMA_K * msg["along_m"])
            robust = _r1(other - own) if own is not None and other is not None else None
        mh = c.halves(mate.get("rally_zone_frames"))
        diff_halves = [_r1(_pct(b[0], b[4]) - _pct(a[0], a[4])) for a, b in zip(h, mh)] if h and mh else None
        fired, good = low and diff >= M3_OPP_DIFF, high
        numbers |= {"partner": mate["name"], "partner_front_pct": mfront, "diff_pct": diff, "diff_pct_halves": diff_halves,
                    "diff_pct_if_lines_moved": robust}
        if fired:
            error = None if robust is None else robust >= MIN_DIFF_PCT
            halves = None if diff_halves is None else all(v >= M3_OPP_DIFF - HALF_SLACK_PCT for v in diff_halves)
    if fired and mfront is None or good:
        moved = shifted(1 if fired else -1)
        numbers["front_pct_if_line_moved"] = moved
        error = None if moved is None else (moved <= M3_FRONT_PCT if fired else moved >= M3_GOOD_FRONT_PCT)
        halves = None if half_vals is None else all(
            (v <= M3_FRONT_PCT + HALF_SLACK_PCT) if fired else (v >= M3_GOOD_FRONT_PCT - HALF_SLACK_PCT) for v in half_vals)
    ex = c.examples(lambda i: (100.0 - _pct(rows[i][0], rows[i][4])) if rows[i][4] else None) if rows and fired else []
    return _check("M3", front, M3_FRONT_PCT, "%", fired=fired, good=good,
                  excess=(M3_FRONT_PCT - front) if fired else (front - M3_GOOD_FRONT_PCT),
                  numbers=numbers, gates={"error": error, "halves": halves} if (fired or good) else {},
                  examples=ex, target={"front_pct_above": M3_FRONT_PCT + 5.0}, never_far=True)


def rule_m4(c: Context, p: dict) -> dict | None:
    d = p.get("rally_distances_m") or []
    n = len(c.rallies)
    if len(d) != n or n < 3:
        return None
    k = n // 3
    parts = [(0, k), (k, n - k), (n - k, n)]
    speeds = []
    for a, b in parts:
        t = sum(c.lengths[a:b])
        speeds.append(round(sum(d[a:b]) / t, 2) if t > 0 else 0.0)
    first, mid, last = speeds
    if first <= 0:
        return None
    drop = _r1(100.0 * (first - last) / first)
    fired, good = drop >= M4_DROP_PCT, drop <= M4_GOOD_DROP_PCT
    # the trend must show in the middle third too: a fast start alone is not tiredness
    trend = (mid <= first and last <= mid) if fired else True
    return _check("M4", drop, M4_DROP_PCT, "%", fired=fired, good=good,
                  excess=(drop - M4_DROP_PCT) if fired else (M4_GOOD_DROP_PCT - drop),
                  numbers={"speed_first_mps": first, "speed_mid_mps": mid, "speed_last_mps": last, "drop_pct": drop,
                           "rallies_per_third": k},
                  gates={"sample": n >= M4_MIN_RALLIES, "halves": trend},
                  target={"drop_pct_below": M4_DROP_PCT - 5.0})


# --- points rules ------------------------------------------------------------------------


def _judged(c: Context) -> list[dict]:
    return [r for r in c.points["rallies"] if not r.get("dead_ball") and r.get("winner_side") and r.get("confidence") in COUNTED]


def _points_sample(c: Context) -> bool:
    total, judged = c.points.get("rallies_total", 0), c.points.get("rallies_judged", 0)
    return judged >= P_MIN_JUDGED and 2 * judged > total


def _percentile(values: list[float], q: float) -> float:
    """Linear-interpolated percentile (numpy's default)."""
    v = sorted(values)
    pos = (len(v) - 1) * q / 100.0
    lo = int(pos)
    hi = min(lo + 1, len(v) - 1)
    return v[lo] + (v[hi] - v[lo]) * (pos - lo)


def rule_m5(c: Context, p: dict) -> dict | None:
    if not c.points:
        return None
    real = [r for r in c.points["rallies"] if not r.get("dead_ball")]
    judged = _judged(c)
    if len(real) < 4 or not judged:
        return None
    cut = round(_percentile([r["end_s"] - r["start_s"] for r in real], M5_LONG_PCTL), 1)
    long_ = [r for r in judged if r["end_s"] - r["start_s"] > cut]
    short = [r for r in judged if r["end_s"] - r["start_s"] <= cut]
    if not long_ or not short:
        return None
    won = lambda rs: sum(1 for r in rs if r["winner_side"] == p["side"])  # noqa: E731
    wl, ws = _pct(won(long_), len(long_)), _pct(won(short), len(short))
    diff = _r1(wl - ws)
    fired, good = diff <= -M5_DIFF_PCT, diff >= M5_DIFF_PCT
    lost = [r["start_s"] for r in long_ if r["winner_side"] != p["side"]]
    return _check("M5", diff, -M5_DIFF_PCT, "个百分点", fired=fired, good=good, excess=abs(diff) - M5_DIFF_PCT,
                  numbers={"long_over_s": cut, "long_judged": len(long_), "long_won": won(long_), "long_win_pct": wl,
                           "short_judged": len(short), "short_won": won(short), "short_win_pct": ws, "diff_pct": diff},
                  gates={"sample": _points_sample(c) and len(long_) >= M5_MIN_LONG},
                  examples=_spread(lost) if fired else [],
                  target={"long_win_pct_above": _r1(ws - M5_DIFF_PCT + 5.0)}, shared=True)


def rule_p1(c: Context, p: dict) -> dict | None:
    if not c.points:
        return None
    row = next((q for q in c.points.get("players", []) if q["id"] == p["id"]), None)
    if row is None:
        return None
    unforced, winners = row.get("unforced_errors", 0), row.get("winners", 0)
    lost = c.points["sides"][OTHER[p["side"]]]["points"] if p.get("side") in OTHER else 0
    fired = unforced >= P1_MIN_UNFORCED and unforced >= P1_SHARE * lost
    good = winners >= P1_MIN_WINNERS and winners >= P1_GOOD_RATIO * unforced
    mine = [r for r in _judged(c) if r.get("ending") == "error" and (r.get("error") or {}).get("kind") == "unforced"
            and r["last_hit"]["player_id"] == p["id"]]
    kinds: dict = {}
    for r in mine:
        if not r["last_hit"].get("needs_review"):
            kinds[r["last_hit"]["group"]] = kinds.get(r["last_hit"]["group"], 0) + 1
    top = max(sorted(kinds), key=lambda k: kinds[k]) if kinds else None
    focus = top if top and kinds[top] >= 2 and 2 * kinds[top] >= unforced else None
    halves = [sum(1 for r in mine if r["end_s"] < c.half_time_s), sum(1 for r in mine if r["end_s"] >= c.half_time_s)]
    share = round(unforced / lost, 2) if lost else 0.0
    return _check("P1", unforced, P1_MIN_UNFORCED, "次", fired=fired, good=good,
                  excess=(share - P1_SHARE) if fired else 0.0,
                  numbers={"unforced_errors": unforced, "forced_errors": row.get("forced_errors", 0), "winners": winners,
                           "side_points_lost": lost, "share_of_lost": share, "focus_group": focus,
                           "focus_count": kinds.get(focus, 0) if focus else 0, "unforced_halves": halves,
                           "rallies_judged": c.points.get("rallies_judged", 0), "rallies_total": c.points.get("rallies_total", 0)},
                  gates={"sample": _points_sample(c), "halves": all(v >= 1 for v in halves) if fired else True},
                  examples=_spread([r["end_s"] for r in mine]) if fired else [],
                  target={"unforced_errors_below": max(unforced - 2, 1)})


def rule_p2(c: Context, p: dict) -> dict | None:
    if not c.points:
        return None
    short = [r for r in _judged(c) if r.get("hits", 0) <= P2_HITS]
    if not short:
        return None
    lost = [r for r in short if r["winner_side"] != p["side"]]
    lost_pct = _pct(len(lost), len(short))
    fired, good = lost_pct >= P2_LOST_PCT, 100.0 - lost_pct >= P2_LOST_PCT
    halves = [[sum(1 for r in rs if (r["end_s"] < c.half_time_s) == first) for rs in (lost, short)] for first in (True, False)]
    ok = all(n >= 2 and ((_pct(a, n) >= P2_LOST_PCT - 2 * HALF_SLACK_PCT) if fired else
                         (100.0 - _pct(a, n) >= P2_LOST_PCT - 2 * HALF_SLACK_PCT)) for a, n in halves)
    return _check("P2", lost_pct, P2_LOST_PCT, "%", fired=fired, good=good, excess=abs(lost_pct - 50.0) - (P2_LOST_PCT - 50.0),
                  numbers={"short_rallies": len(short), "short_lost": len(lost), "short_won": len(short) - len(lost),
                           "short_lost_pct": lost_pct,
                           "max_hits": P2_HITS, "lost_of_short_halves": halves},
                  gates={"sample": _points_sample(c) and len(short) >= P2_MIN, "halves": ok if (fired or good) else True},
                  examples=_spread([r["start_s"] for r in lost]) if fired else [],
                  target={"short_lost_pct_below": P2_LOST_PCT - 10.0}, shared=True)


# --- doubles rules -----------------------------------------------------------------------


def _pair_tracked(c: Context, rep: dict) -> float:
    return _pct(rep.get("analysed_s", 0.0), c.in_play_s)


def rule_d1(c: Context, p: dict) -> dict | None:
    rep = c.pair(p)
    if rep is None:
        return None
    trans = rep["formation_pct"]["transition"]
    rows = rep.get("rally_frames")
    h = c.halves(rows)
    half_vals = [_pct(x[0] - x[1] - x[2], x[0]) for x in h] if h else None
    fired, good = trans >= D1_TRANSITION_PCT, trans <= D1_GOOD_PCT
    ex = c.examples(lambda i: _pct(rows[i][0] - rows[i][1] - rows[i][2], rows[i][0]) if rows[i][0] else None) if rows and fired else []
    return _check("D1", trans, D1_TRANSITION_PCT, "%", fired=fired, good=good,
                  excess=(trans - D1_TRANSITION_PCT) if fired else (D1_GOOD_PCT - trans),
                  numbers={"transition_pct": trans, "front_back_pct": rep["formation_pct"]["front_back"],
                           "side_by_side_pct": rep["formation_pct"]["side_by_side"], "transition_pct_halves": half_vals,
                           "pair_seen_pct": _pair_tracked(c, rep)},
                  gates={"halves": None if half_vals is None else all(
                      (v >= D1_TRANSITION_PCT - HALF_SLACK_PCT) if fired else (v <= D1_GOOD_PCT + HALF_SLACK_PCT) for v in half_vals)},
                  examples=ex, target={"transition_pct_below": D1_TRANSITION_PCT - 5.0}, shared=True)


def rule_d2(c: Context, p: dict) -> dict | None:
    rep = c.pair(p)
    if rep is None:
        return None
    close = rep["spacing_m"]["too_close_pct"]
    rows = rep.get("rally_frames")
    h = c.halves(rows)
    half_vals = [_pct(x[3], x[0]) for x in h] if h else None
    zones = rep["open_court"]["biggest_gap_zone_pct"]
    gap = max(PAIR_ZONES, key=lambda k: zones.get(k, 0.0))
    fired, good = close >= D2_CLOSE_PCT, close <= D2_GOOD_PCT
    ex = c.examples(lambda i: _pct(rows[i][3], rows[i][0]) if rows[i][0] else None) if rows and fired else []
    return _check("D2", close, D2_CLOSE_PCT, "%", fired=fired, good=good,
                  excess=(close - D2_CLOSE_PCT) if fired else (D2_GOOD_PCT - close),
                  numbers={"too_close_pct": close, "close_m": 1.5, "mean_spacing_m": rep["spacing_m"]["mean"],
                           "gap_zone": gap, "too_close_pct_halves": half_vals},
                  gates={"halves": None if half_vals is None else all(
                      (v >= D2_CLOSE_PCT - HALF_SLACK_PCT) if fired else (v <= D2_GOOD_PCT + HALF_SLACK_PCT) for v in half_vals)},
                  examples=ex, target={"too_close_pct_below": D2_CLOSE_PCT - 5.0}, shared=True)


def rule_d3(c: Context, p: dict) -> dict | None:
    rep = c.pair(p)
    if rep is None:
        return None
    zones = rep["open_court"]["biggest_gap_zone_pct"]
    gap = max(PAIR_ZONES, key=lambda k: zones.get(k, 0.0))
    share = zones.get(gap, 0.0)
    k = 4 + PAIR_ZONES.index(gap)
    rows = rep.get("rally_frames")
    h = c.halves(rows)
    half_vals = [_pct(x[k], x[0]) for x in h] if h else None
    fired = share >= D3_ZONE_PCT
    ex = c.examples(lambda i: _pct(rows[i][k], rows[i][0]) if rows[i][0] else None) if rows and fired else []
    return _check("D3", share, D3_ZONE_PCT, "%", fired=fired, excess=share - D3_ZONE_PCT,
                  numbers={"gap_zone": gap, "gap_zone_pct": share, "gap_zone_pct_halves": half_vals},
                  gates={"halves": None if half_vals is None else all(v >= D3_ZONE_PCT - HALF_SLACK_PCT for v in half_vals)},
                  examples=ex, target={"gap_zone_pct_below": D3_ZONE_PCT - 10.0}, never_far=True, shared=True)


def rule_d4(c: Context, p: dict) -> dict | None:
    rep = c.pair(p)
    mate = c.partner(p)
    if rep is None or mate is None:
        return None
    minutes = rep.get("analysed_s", 0.0) / 60.0
    if minutes <= 0:
        return None
    swaps = rep["rotations"]["front_back_swaps"]
    rate = round(swaps / minutes, 2)
    backs = {q["name"]: (q.get("zones_pct") or {}).get("back", 0.0) for q in (p, mate)}
    stuck = max(backs, key=lambda k: backs[k])
    fired = rate < D4_SWAPS_PER_MIN and backs[stuck] >= D4_BACK_PCT
    good = rate >= D4_GOOD_SWAPS_PER_MIN
    times = rep["rotations"].get("front_back_swap_times_s", [])
    halves = [sum(1 for t in times if t < c.half_time_s), sum(1 for t in times if t >= c.half_time_s)]
    half_min = minutes / 2
    rates = [round(n / half_min, 2) for n in halves]
    ok = all((r < D4_SWAPS_PER_MIN * 1.5) if fired else (r >= D4_GOOD_SWAPS_PER_MIN * 0.5) for r in rates)
    return _check("D4", rate, D4_SWAPS_PER_MIN, "次/分钟", fired=fired, good=good,
                  excess=(D4_SWAPS_PER_MIN - rate) if fired else (rate - D4_GOOD_SWAPS_PER_MIN),
                  numbers={"front_back_swaps": swaps, "swaps_per_min": rate, "back_player": stuck,
                           "back_player_back_pct": backs[stuck], "swaps_per_min_halves": rates},
                  gates={"halves": ok if (fired or good) else True},
                  target={"swaps_per_min_above": D4_SWAPS_PER_MIN}, shared=True)


def rule_d5(c: Context, p: dict) -> dict | None:
    mate = c.partner(p)
    if mate is None or not c.hits:
        return None
    mine = [s for s in c.hits if s["player_id"] == p["id"]]
    theirs = [s for s in c.hits if s["player_id"] == mate["id"]]
    total = len(mine) + len(theirs)
    if not total:
        return None
    share = _pct(len(mine), total)
    top = max(share, _r1(100.0 - share))
    fired = top >= D5_SHARE_PCT
    good = D5_GOOD_BAND[0] <= share <= D5_GOOD_BAND[1]
    halves = []
    for first in (True, False):
        a = sum(1 for s in mine if (s["time_s"] < c.half_time_s) == first)
        b = sum(1 for s in theirs if (s["time_s"] < c.half_time_s) == first)
        halves.append(_pct(a, a + b))
    leader = p["name"] if share >= 50.0 else mate["name"]
    lead_halves = halves if share >= 50.0 else [_r1(100.0 - v) for v in halves]
    return _check("D5", top, D5_SHARE_PCT, "%", fired=fired, good=good,
                  excess=(top - D5_SHARE_PCT) if fired else 0.0,
                  numbers={"hits": len(mine), "partner_hits": len(theirs), "share_pct": share, "leader": leader,
                           "leader_share_pct": top, "leader_share_pct_halves": lead_halves},
                  gates={"sample": total >= D5_MIN_HITS,
                         "halves": all(v >= D5_SHARE_PCT - HALF_SLACK_PCT for v in lead_halves) if fired else True},
                  target={"leader_share_pct_below": D5_SHARE_PCT - 5.0}, shared=True)


# --- stroke rules ------------------------------------------------------------------------


def rule_s1(c: Context, p: dict) -> dict | None:
    sure = [s for s in c.hits if s["player_id"] == p["id"] and not s.get("needs_review") and s.get("group") in OVERHEAD]
    if not sure:
        return None
    down = [s for s in sure if s["group"] in DOWNWARD]
    share = _pct(len(down), len(sure))
    fired, good = share <= S1_DOWN_PCT, share >= S1_GOOD_PCT
    halves = []
    for first in (True, False):
        part = [s for s in sure if (s["time_s"] < c.half_time_s) == first]
        halves.append([sum(1 for s in part if s["group"] in DOWNWARD), len(part)])
    ok = all(n >= 2 and ((_pct(a, n) <= S1_DOWN_PCT + 2 * HALF_SLACK_PCT) if fired else
                         (_pct(a, n) >= S1_GOOD_PCT - 2 * HALF_SLACK_PCT)) for a, n in halves)
    lifted = [s["time_s"] for s in sure if s["group"] not in DOWNWARD]
    return _check("S1", share, S1_DOWN_PCT, "%", fired=fired, good=good,
                  excess=(S1_DOWN_PCT - share) if fired else (share - S1_GOOD_PCT),
                  numbers={"overhead": len(sure), "downward": len(down), "smashes": sum(1 for s in sure if s["group"] == "杀球"),
                           "drops": sum(1 for s in sure if s["group"] == "吊球"), "clears": len(sure) - len(down),
                           "downward_pct": share, "downward_of_overhead_halves": halves},
                  gates={"sample": len(sure) >= S1_MIN, "halves": ok if (fired or good) else True},
                  examples=_spread(lifted) if fired else [], target={"downward_pct_above": S1_DOWN_PCT + 10.0})


def _technique(c: Context, p: dict, groups: tuple) -> list[dict]:
    if not c.technique:
        return []
    return [s for s in c.technique.get("strokes", []) if s.get("player_id") == p["id"] and s.get("ok")
            and not s.get("type_needs_review") and s.get("group") in groups]


def _share_rule(c: Context, rule: str, strokes: list[dict], bad, fine, numbers: dict, target: dict,
                bad_share_pct: float = 50.0) -> dict | None:
    """S2-S4: more than half (bad_share_pct) of at least S_MIN_STROKES strokes are `bad` (improve), or
    S_GOOD_SHARE_PCT of them are `fine` (strength)."""
    if not strokes:
        return None
    n = len(strokes)
    nb, nf = sum(1 for s in strokes if bad(s)), sum(1 for s in strokes if fine(s))
    share = _pct(nb, n)
    fired = share > bad_share_pct if bad_share_pct == 50.0 else share >= bad_share_pct
    good = _pct(nf, n) >= S_GOOD_SHARE_PCT
    halves = []
    for first in (True, False):
        part = [s for s in strokes if (s["time_s"] < c.half_time_s) == first]
        halves.append([sum(1 for s in part if (bad(s) if fired else fine(s))), len(part)])
    ok = all(k >= 2 and 5 * a >= 2 * k for a, k in halves)  # at least 40% in each half
    return _check(rule, share, bad_share_pct, "%", fired=fired, good=good and not fired,
                  excess=(share - bad_share_pct) if fired else (_pct(nf, n) - S_GOOD_SHARE_PCT),
                  numbers={"strokes": n, "outside": nb, "outside_pct": share, "fine": nf, "fine_pct": _pct(nf, n),
                           "of_strokes_halves": halves} | numbers,
                  gates={"sample": n >= S_MIN_STROKES, "halves": ok if (fired or good) else True},
                  examples=_spread([s["time_s"] for s in strokes if bad(s)]) if fired else [], target=target)


def _pctl(s: dict, key: str):
    return (s.get("percentiles") or {}).get(key)


def rule_s2(c: Context, p: dict) -> dict | None:
    strokes = [s for s in _technique(c, p, OVERHEAD) if _pctl(s, "contact_height") is not None]
    heights = sorted(s["metrics"]["contact_height"] for s in strokes if s.get("metrics", {}).get("contact_height") is not None)
    median = round(heights[len(heights) // 2], 2) if heights else None
    return _share_rule(c, "S2", strokes, lambda s: _pctl(s, "contact_height") < 10, lambda s: _pctl(s, "contact_height") >= 50,
                       {"median_contact_height_torso": median}, {"outside_pct_below": 30.0})


def rule_s3(c: Context, p: dict) -> dict | None:
    strokes = [s for s in _technique(c, p, NET_GROUPS) if _pctl(s, "stance") is not None and _pctl(s, "knee_deg") is not None]
    narrow = sum(1 for s in strokes if _pctl(s, "stance") < 10)
    straight = sum(1 for s in strokes if _pctl(s, "knee_deg") > 90)
    return _share_rule(c, "S3", strokes, lambda s: _pctl(s, "stance") < 10 or _pctl(s, "knee_deg") > 90,
                       lambda s: 10 <= _pctl(s, "stance") and _pctl(s, "knee_deg") <= 90,
                       {"narrow_stance": narrow, "straight_knee": straight}, {"outside_pct_below": 50.0}, S3_BAD_SHARE_PCT)


def rule_s4(c: Context, p: dict) -> dict | None:
    strokes = [s for s in _technique(c, p, ("吊球",)) if _pctl(s, "disguise") is not None]
    return _share_rule(c, "S4", strokes, lambda s: _pctl(s, "disguise") > 90, lambda s: _pctl(s, "disguise") <= 50,
                       {}, {"outside_pct_below": 30.0})


RULE_FUNCS = {"M1": rule_m1, "M2": rule_m2, "M3": rule_m3, "M4": rule_m4, "M5": rule_m5,
              "D1": rule_d1, "D2": rule_d2, "D3": rule_d3, "D4": rule_d4, "D5": rule_d5,
              "S1": rule_s1, "S2": rule_s2, "S3": rule_s3, "S4": rule_s4, "P1": rule_p1, "P2": rule_p2}
PAIR_RULES = ("D1", "D2", "D3", "D4", "D5")


# --- from measurements to findings -------------------------------------------------------------


def _settle(c: Context, p: dict, chk: dict) -> dict:
    """Tier, gates and score of one measurement."""
    rule = chk["rule"]
    title, strength, category, tier, trainable, scale = RULES[rule]
    far = p.get("side") == "far"
    gates = dict(chk["gates"])
    gates.setdefault("sample", True)
    if rule in PAIR_RULES and rule != "D5":
        mate = c.partner(p)
        gates["tracked"] = min(c.tracked_pct(p), c.tracked_pct(mate) if mate else 0.0) >= MIN_TRACKED_PCT
    elif rule in ("M1", "M2", "M3", "M4"):
        gates["tracked"] = c.tracked_pct(p) >= MIN_TRACKED_PCT
    notes = []
    if far and chk["never_far"]:
        tier = "C"
        notes.append("far_absolute_position")
    elif far and tier == "A":
        tier = "B"
        notes.append("far_side")
    unchecked = [k for k in ("error", "halves") if k in gates and gates[k] is None]
    if tier == "A" and unchecked:
        tier = "B"
        notes.append("unchecked:" + "+".join(unchecked))
    if tier == "A" and c.small:
        tier = "B"
        notes.append("small_sample")
    failed = [k for k, v in gates.items() if v is False]
    kind = "improve" if chk["fired"] else "strength" if chk["good"] and strength else None
    shown = kind is not None and tier in TIER_WEIGHT and not failed and not c.too_short
    severity = round(1.0 + min(1.0, max(0.0, chk["excess"]) / scale), 2)
    return {"rule": rule, "variant": chk["variant"], "kind": kind,
            "title": (title if kind != "strength" else strength), "category": category, "tier": tier,
            "player_id": p["id"], "shared_with_partner": chk["shared"],
            "value": chk["value"], "threshold": chk["threshold"], "unit": chk["unit"],
            "numbers": chk["numbers"], "examples_s": chk["examples_s"],
            "target": chk["target"] if kind == "improve" else None,
            "gates": gates, "failed_gates": failed, "notes": notes, "shown": shown,
            "severity": severity, "score": round(severity * TIER_WEIGHT.get(tier, 0.0) * trainable, 3),
            "drills": drills_for(rule, "双打" if c.doubles else "单打", c.library) if kind == "improve" else []}


def _pick(rows: list[dict], kind: str, limit: int) -> list[dict]:
    """The best `limit` shown rows of a kind, one per category at most."""
    out, seen = [], set()
    for r in sorted((r for r in rows if r["shown"] and r["kind"] == kind), key=lambda r: (-r["score"], r["rule"])):
        if r["category"] in seen:
            continue
        seen.add(r["category"])
        out.append(r)
        if len(out) == limit:
            break
    return out


def find(movement: dict, positioning: list | None = None, strokes: dict | None = None, points: dict | None = None,
         technique: dict | None = None, sigma: dict | None = None, source: str = "") -> dict:
    """All measurements and the chosen findings for every player.

    sigma: {player id: {"along_m", "across_m"}} (review.position_sigma at the player's mean position).
    """
    c = Context(movement, positioning, strokes, points, technique, sigma)
    players = []
    for p in c.players:
        rows = []
        for rule, fn in RULE_FUNCS.items():
            chk = fn(c, p)
            if chk is not None:
                rows.append(_settle(c, p, chk))
        improvements = _pick(rows, "improve", 1 if c.small else MAX_IMPROVEMENTS)
        taken = {r["category"] for r in improvements}
        # the strength comes from another category than the improvements when there is one
        strength = next(iter(_pick([r for r in rows if r["category"] not in taken], "strength", 1)
                             or _pick(rows, "strength", 1)), None)
        players.append({"id": p["id"], "name": p["name"], "side": p.get("side", ""),
                        "tracked_pct": c.tracked_pct(p), "position_sigma": c.sigma.get(p["id"]),
                        "strength": strength["rule"] if strength else None,
                        "improvements": [r["rule"] for r in improvements],
                        "checks": rows})
    return {"schema": SCHEMA, "source": source,
            "match": {"minutes": round(float(movement.get("duration_s") or 0.0) / 60), "format": "双打" if c.doubles else "单打" if c.singles else f"{len(c.players)} 人",
                      "duration_s": movement.get("duration_s"), "in_play_s": c.in_play_s, "rallies": len(c.rallies),
                      "small_sample": c.small, "too_short": c.too_short, "half_time_s": None if c.half_time_s == float("inf") else c.half_time_s,
                      "has": {"positioning": bool(c.pairs), "strokes": bool(c.hits), "points": bool(c.points),
                              "technique": bool(technique), "sigma": bool(c.sigma),
                              "per_rally": all("rally_zone_frames" in p for p in c.players)}},
            "players": players}


def sigma_from_summary(summary: dict | None) -> dict:
    """{player id: position sigma} from a review summary JSON (review.build_summary)."""
    return {p["id"]: p["position_sigma"] for p in (summary or {}).get("players", []) if p.get("position_sigma")}


# --- reading the result (for tuning the thresholds) -------------------------------------------


def _mmss(t: float) -> str:
    return f"{int(t // 60)}:{int(t % 60):02d}"


GATE_ZH = {"sample": "样本不够", "tracked": "跟踪不到 90%", "error": "差别不大于误差", "halves": "前后两半不一致"}
NOTE_ZH = {"far_absolute_position": "远端的前后绝对位置有系统偏差", "far_side": "远端降一档", "small_sample": "样本小降一档"}


def text_lines(doc: dict, all_checks: bool = True) -> list[str]:
    m = doc["match"]
    lines = [f"【{doc.get('source') or '未命名'}】{m['format']}，{m['rallies']} 个回合，回合内 {m['in_play_s']:.0f} 秒"
             + ("；样本小" if m["small_sample"] else "") + ("；太短，不出发现" if m["too_short"] else "")]
    for p in doc["players"]:
        by_rule = {r["rule"]: r for r in p["checks"]}
        lines.append(f"- {p['name']}（{'近端' if p['side'] == 'near' else '远端'}，跟踪 {p['tracked_pct']:g}%）")
        lines.append("    优点：" + (_one(by_rule[p["strength"]]) if p["strength"] else "无"))
        for k, rule in enumerate(p["improvements"], 1):
            lines.append(f"    改进 {k}：" + _one(by_rule[rule]))
        if not p["improvements"]:
            lines.append("    改进：无（没有过门槛的发现）")
        if all_checks:
            for r in p["checks"]:
                if r["rule"] in p["improvements"] or r["rule"] == p["strength"]:
                    continue
                state = ("触发但没选上" if r["shown"] and r["kind"] == "improve" else "优点候选" if r["shown"] else
                         "触发，被挡：" if r["kind"] == "improve" else "好，被挡：" if r["kind"] == "strength" else "没触发")
                why = ""
                if r["kind"] and not r["shown"]:
                    why = "、".join([GATE_ZH[g] for g in r["failed_gates"]] + ([f"{r['tier']} 档"] if r["tier"] == "C" else [])
                                   + [NOTE_ZH.get(n, "") for n in r["notes"] if n in ("far_absolute_position",)])
                lines.append(f"      · {r['rule']} {state}{why}：{r['value']:g}{r['unit']}（门槛 {r['threshold']:g}）")
    return lines


def _one(r: dict) -> str:
    ex = ("，例子 " + "、".join(_mmss(t) for t in r["examples_s"])) if r["examples_s"] else ""
    nums = "，".join(f"{k}={v}" for k, v in r["numbers"].items() if not isinstance(v, (list, dict)) and v is not None)
    return f"{r['rule']} {r['title']}［{r['tier']} 档，分 {r['score']:g}］{nums}{ex}"
