"""The short coach report: one per player, built from the findings.

findings.py decides what may be said; this file only words it. Three layers:

  build_report()      one player's findings + drills -> the five blocks, from fixed sentences (no model)
  check_numbers()     every number in a report must come from the findings, the drill or the match facts
  build_prompt()      the short prompt that asks a chat model to make the template text read naturally;
                      its answer goes through check_numbers() and the template report is the fallback

The template report passes the check by construction (tests keep it so). The same findings and the
same drill library are used on the phone and on the web site, so the two never disagree.
"""

from __future__ import annotations

import re

from .findings import ZONE_ZH, load_drills, load_texts

SCHEMA = "badminton.coach_report/1"
MAX_TOKENS = 1500
MAX_NOTES = 2
SIDE_HALF_ZH = {"left": "左", "right": "右"}

BLOCKS = ("一句总结", "做得好的", "最该改的", "下次目标", "数据说明")


def _g(v) -> str:
    return f"{v:g}" if isinstance(v, (int, float)) else str(v)


def mmss(t: float) -> str:
    return f"{int(t // 60)}:{int(t % 60):02d}"


# --- the sentences ---------------------------------------------------------------------
# coach_texts.json, per rule: what was seen (the B wording puts "可能" in), why it matters, the target.
# {…} are keys of the finding's numbers; the few computed ones are added in _fields().

_T = load_texts()
SAW = {tuple(k.split("/")): v for k, v in _T["saw"].items()}
WHY, TARGET, GOOD = _T["why"], _T["target"], _T["good"]
MAYBE = tuple(tuple(x) for x in _T["maybe"])


def _fields(r: dict) -> dict:
    n = dict(r["numbers"])
    if "gap_zone" in n:
        n["gap_zone_zh"] = ZONE_ZH.get(n["gap_zone"], n["gap_zone"])
    if "side" in n:
        n["side_zh"] = SIDE_HALF_ZH.get(n["side"], n["side"])
    return {k: _g(v) for k, v in n.items() if not isinstance(v, (list, dict)) and v is not None}


def _sentence(r: dict) -> str:
    """What was seen, worded for the finding's tier."""
    if r["kind"] == "strength":
        tpl = GOOD[r["rule"]]
    else:
        tpl = SAW.get((r["rule"], r["variant"])) or SAW[(r["rule"], "")]
    stroke_rule = r["rule"][0] == "S"
    if stroke_rule:  # stroke types are the model's: always "可能"
        for a, b in MAYBE:
            if a in tpl:
                tpl = tpl.replace(a, b, 1)
                break
    text = tpl.format(**_fields(r))
    if r["tier"] == "B" and not stroke_rule:
        text = "按程序量到的数，" + text[:-1] + "，这一条把握不算大。"
    return text


LEVELS = ("入门", "熟练")  # a player's level, when they chose one; without it the drills read as written


def drill_text(d: dict, level: str | None = None, library: dict | None = None) -> str:
    steps = "，".join(s.rstrip("。") for s in d["steps"])
    text = f"练「{d['name']}」（{d['people']}）：{steps}。{d['volume']}；要点是{d['cues'][0]}。"
    lv = ((library or {}).get("levels") or {}).get(d["id"]) if level in LEVELS else None
    if lv:
        text += ("刚开始先这样做：" + lv["easier"]) if level == "入门" else ("想加难度就这样做：" + lv["harder"])
    return text


def pick_drill(ids: list, level: str | None, library: dict) -> dict | None:
    """The drill a finding gets: the first one; for a beginner the first one that is not marked as not for beginners."""
    drills = {d["id"]: d for d in library["drills"]}
    if level == "入门":
        ok = [i for i in ids if (library.get("levels") or {}).get(i, {}).get("beginner") is not False]
        ids = ok or ids
    return drills.get(ids[0]) if ids else None


def _target(r: dict) -> str:
    (key, v), = r["target"].items()
    return TARGET[key].format(v=_g(v))


def _notes(doc: dict, p: dict, used: list[dict]) -> list[str]:
    """Only what bears on the findings shown: two at most."""
    out = []
    if any(r["rule"][0] in "SP" or r["rule"] in ("M5", "D5") for r in used):
        out.append("击球类型、击球人和动作数字是程序认的，可能有错。")
    if p["side"] == "far" and used:
        out.append("你在远离手机的半场，位置误差比近端大，位置类的结论只作参考。")
    sg = p.get("position_sigma")
    if sg and p["side"] != "far" and any(r["rule"] in ("M1", "M2", "M3") or r["rule"][0] == "D" for r in used):
        out.append(f"站位由脚的位置换算，前后方向误差约 {_g(sg['along_m'])} 米。")
    if doc["match"]["small_sample"]:
        out.append("样本小，结论只代表这一段。")
    return out[:MAX_NOTES]


def build_report(doc: dict, player_id: int, library: dict | None = None, level: str | None = None) -> dict:
    """One player's report as blocks (and as text, see render()). level: 入门 / 熟练 when the player chose one."""
    library = library or load_drills()
    level = level if level in LEVELS else None
    m = doc["match"]
    p = next(q for q in doc["players"] if q["id"] == player_id)
    by_rule = {r["rule"]: r for r in p["checks"]}
    strength = by_rule.get(p["strength"])
    improvements = [by_rule[k] for k in p["improvements"]]
    if improvements:
        head = "最该练的是：" + "、".join(r["title"] for r in improvements)
    elif strength:
        head = f"{strength['title']}，这次没有足够可靠的改进点"
    else:
        head = "这段录像没有足够可靠的发现"
    summary = f"这段约 {m['minutes']} 分钟的{m['format']}切出 {m['rallies']} 个回合，{head}。"
    items = []
    for r in improvements:
        drill = pick_drill(r["drills"], level, library)
        items.append({"rule": r["rule"], "title": r["title"], "tier": r["tier"], "saw": _sentence(r),
                      "examples": [mmss(t) for t in r["examples_s"]], "why": WHY[r["rule"]],
                      "drill_id": drill["id"] if drill else None, "drill": drill_text(drill, level, library) if drill else "",
                      "target": _target(r)})
    hint = ""
    if not improvements and not m["too_short"]:
        hint = ("换到靠近手机的半场录一段，位置和动作的数字才可靠。" if p["side"] == "far" else
                "在结果页上标出每个回合谁赢，得失分类的发现才会出现；多录几场也有帮助。")
    elif m["too_short"]:
        hint = "录像太短。录满一局（十分钟左右）再分析。"
    used = improvements + ([strength] if strength else [])
    rep = {"player_id": p["id"], "name": p["name"], "side": p["side"], "summary": summary,
           "strength": {"rule": strength["rule"], "title": strength["title"], "tier": strength["tier"],
                        "text": _sentence(strength)} if strength else None,
           "improvements": items, "hint": hint, "notes": _notes(doc, p, used)}
    if level:
        rep["level"] = level
    rep["text"] = render(rep)
    return rep


def render(rep: dict) -> str:
    """The report as Markdown: five fixed blocks, empty ones left out."""
    lines = [rep["summary"], ""]
    if rep["strength"]:
        lines += [f"**做得好的**　{rep['strength']['text']}", ""]
    for k, it in enumerate(rep["improvements"], 1):
        n = f" {k}" if len(rep["improvements"]) > 1 else ""
        ex = f"例子：{'、'.join(it['examples'])}。" if it["examples"] else ""
        lines += [f"**最该改的{n}：{it['title']}**　{it['saw']}{ex}{it['why']}{it['drill']}", ""]
    if rep["improvements"]:
        lines += ["**下次目标**　" + "；".join(it["target"] for it in rep["improvements"]) + "。", ""]
    if rep["hint"]:
        lines += [rep["hint"], ""]
    if rep["notes"]:
        lines += ["数据说明：" + "".join(rep["notes"])]
    return "\n".join(lines).strip() + "\n"


def build_reports(doc: dict, library: dict | None = None, levels: dict | None = None) -> dict:
    """levels: {player id: 入门 / 熟练} for the players who chose one."""
    library = library or load_drills()
    return {"schema": SCHEMA, "source": doc.get("source", ""), "match": doc["match"],
            "reports": [build_report(doc, p["id"], library, (levels or {}).get(p["id"])) for p in doc["players"]]}


def build_document(doc: dict, library: dict | None = None, levels: dict | None = None) -> dict:
    """<stem>.coach.json: every player's report with the prompt that asks a model to reword it and the
    numbers the answer may contain, and one prompt for all players (what the App's 复制提示词 copies)."""
    library = library or load_drills()
    out = build_reports(doc, library, levels)
    for rep in out["reports"]:
        system, user = build_prompt(rep)
        rep["prompt"] = {"system": system, "user": user, "max_tokens": MAX_TOKENS}
        # what check_numbers needs, so that whoever asks the model (the web site, for one) can check the answer
        times, values = allowed_numbers(doc, rep["player_id"], library, rep.get("level"))
        rep["allowed"] = {"times": sorted(times), "values": sorted(set(values))}
    out["prompt_all"] = build_prompt_all(out["reports"])
    return out


# --- the number check ----------------------------------------------------------------------

_TIME = re.compile(r"(?<![\d.:])(\d{1,3}):(\d{2})(?![\d:])")
_NUM = re.compile(r"(?<![\d.])\d+(?:\.\d+)?")


def numbers_in(text: str) -> tuple[list[str], list[str]]:
    """(times like 6:12, other numbers) as written."""
    times = [m.group(0) for m in _TIME.finditer(text)]
    return times, _NUM.findall(_TIME.sub(" ", text))


def _collect(obj, out: list) -> None:
    if isinstance(obj, bool):
        return
    if isinstance(obj, (int, float)):
        out.append(float(obj))
    elif isinstance(obj, str):
        out.extend(float(x) for x in numbers_in(obj)[1])
    elif isinstance(obj, dict):
        for v in obj.values():
            _collect(v, out)
    elif isinstance(obj, (list, tuple)):
        for v in obj:
            _collect(v, out)


def allowed_numbers(doc: dict, player_id: int, library: dict | None = None, level: str | None = None) -> tuple[set, list]:
    """(example times, numbers) a report for this player may contain: the match facts, the numbers of
    the findings chosen for the player, their targets, and what the drills say."""
    library = library or load_drills()
    drills = {d["id"]: d for d in library["drills"]}
    p = next(q for q in doc["players"] if q["id"] == player_id)
    m = doc["match"]
    values: list = [float(m["minutes"]), float(m["rallies"])]
    times: set = set()
    names = " ".join(q["name"] for q in doc["players"])  # "球员 1" carries a digit
    _collect(names, values)
    _collect(p.get("position_sigma"), values)
    for r in p["checks"]:
        if r["rule"] != p["strength"] and r["rule"] not in p["improvements"]:
            continue
        _collect([r["numbers"], r["value"], r["target"]], values)
        times |= {mmss(t) for t in r["examples_s"]}
        for d in r["drills"]:
            _collect({k: v for k, v in drills[d].items() if k not in ("id", "source", "findings")}, values)
            if level in LEVELS:  # the easier / harder way of doing it has numbers of its own
                _collect({k: v for k, v in ((library.get("levels") or {}).get(d) or {}).items() if k != "beginner"}, values)
    values += [float(k) for k in range(1, len(p["improvements"]) + 1)]  # "最该改的 1 / 2"
    return times, values


def check_numbers(text: str, times: set, values: list) -> list[str]:
    """Numbers in `text` that are in neither set. A number matches when an allowed value, rounded to
    the digits the text shows, is the same. Empty list: the text passes."""
    seen_times, seen = numbers_in(text)
    bad = [t for t in seen_times if t not in times]
    for tok in seen:
        digits = len(tok.split(".")[1]) if "." in tok else 0
        if not any(f"{v:.{digits}f}" == f"{float(tok):.{digits}f}" for v in values):
            bad.append(tok)
    return bad


# --- the prompt for a chat model ---------------------------------------------------------------

PRINCIPLES = _T["principles"]
SYSTEM_PROMPT = _T["system"]
SYSTEM_PROMPT_COMPACT = _T["system_compact"]  # for a small on-device model: the same rules in a few lines
PLAYER_BREAK = "\n\n———\n\n"


def build_prompt(report: dict, compact: bool = False) -> tuple[str, str]:
    """(system, user) asking a model to reword one player's template report."""
    user = f"球员：{report['name']}\n\n报告草稿：\n\n{report['text']}"
    return (SYSTEM_PROMPT_COMPACT if compact else SYSTEM_PROMPT), user


def build_prompt_all(reports: list[dict], compact: bool = False) -> str:
    """One text for a person to paste into their own chat model: the rules, then every player's draft."""
    system = SYSTEM_PROMPT_COMPACT if compact else SYSTEM_PROMPT
    return system + "\n\n下面有几位球员就写几份，每份前面写球员的名字。\n\n" + PLAYER_BREAK.join(
        build_prompt(r, compact)[1] for r in reports) + "\n"


def accept(model_text: str, doc: dict, report: dict, library: dict | None = None) -> tuple[str, list[str]]:
    """The model's text when its numbers check out, else the template report. Returns (text, bad numbers)."""
    times, values = allowed_numbers(doc, report["player_id"], library, report.get("level"))
    bad = check_numbers(model_text, times, values)
    return (report["text"] if bad else model_text.strip() + "\n"), bad
