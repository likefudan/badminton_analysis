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

from .findings import ZONE_ZH, load_drills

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
# per rule: what was seen (A wording; the B wording puts "可能" in), why it matters, the target.
# {…} are keys of the finding's numbers; the few computed ones are added in _fields().

SAW = {
    ("M1", "doubles"): "回合内你有 {back_pct}% 的时间站在后场三分之一，搭档 {partner} 只有 {partner_back_pct}%，多出 {diff_pct} 个百分点。",
    ("M1", "singles"): "回合内你有 {back_pct}% 的时间站在后场三分之一。",
    ("M2", ""): "回合内你有 {side_pct}% 的时间站在{side_zh}半场。",
    ("M3", "doubles"): "回合内你只有 {front_pct}% 的时间在前场三分之一，搭档 {partner} 有 {partner_front_pct}%。",
    ("M3", "singles"): "回合内你只有 {front_pct}% 的时间在前场三分之一。",
    ("M4", ""): "回合里你的移动速度从前三分之一的 {speed_first_mps} 米/秒降到后三分之一的 {speed_last_mps} 米/秒，下降 {drop_pct}%。",
    ("M5", ""): "判出胜负的回合里，超过 {long_over_s} 秒的长回合你们 {long_judged} 个赢了 {long_won} 个（{long_win_pct}%），其余回合赢了 {short_win_pct}%。",
    ("D1", ""): "回合内你和搭档有 {transition_pct}% 的时间既不是前后站位也不是左右站位。",
    ("D2", ""): "回合内有 {too_close_pct}% 的时间你和搭档相距不到 {close_m} 米，最常空出来的是{gap_zone_zh}。",
    ("D3", ""): "回合内有 {gap_zone_pct}% 的时间，你们半场最大的空当都在{gap_zone_zh}。",
    ("D4", ""): "你们平均每分钟前后换位 {swaps_per_min} 次，{back_player} 有 {back_player_back_pct}% 的时间在后场。",
    ("D5", ""): "{leader} 打了你们这边 {leader_share_pct}% 的球。",
    ("S1", ""): "程序认出你的 {overhead} 拍后场高手击球里，只有 {downward} 拍是下压（杀球 {smashes}、吊球 {drops}），其余 {clears} 拍回了高球。",
    ("S2", ""): "程序认出你的 {strokes} 拍高手击球里，有 {outside} 拍击球点偏低，低于职业球员的常见范围。",
    ("S3", ""): "程序认出你的 {strokes} 拍网前击球里，有 {outside} 拍步子偏小或膝盖偏直（步子小 {narrow_stance} 拍，膝盖直 {straight_knee} 拍）。",
    ("S4", ""): "程序认出你的 {strokes} 拍吊球里，有 {outside} 拍的准备动作和你的杀球差别明显。",
    ("P1", ""): "判出胜负的 {rallies_judged} 个回合里，你有 {unforced_errors} 次主动失误，你们一共丢了 {side_points_lost} 分。",
    ("P2", ""): "三拍以内结束的 {short_rallies} 个回合里，你们丢了 {short_lost} 个（{short_lost_pct}%）。",
}
WHY = {
    "M1": "打完后场球留在原地，前场和中场就空给了对手。",
    "M2": "站位偏一侧，另一侧的球每次都要多跑一步。",
    "M3": "不上网，对手放网和吊球就没有压力。",
    "M4": "后段脚步慢下来，到位晚，击球点就会变低。",
    "M5": "长回合拼的是耐心和体能，输得多说明后几拍的质量掉了。",
    "D1": "双打进攻要前后站、防守要左右站，停在中间状态两头都顾不上。",
    "D2": "两人挤在一起，等于只有一个人在防守。",
    "D3": "空当固定在一处，对手很快就会专打那里。",
    "D4": "一个人一直守在后场，进攻没有变化，体力也耗在一个人身上。",
    "D5": "一个人包揽击球，对手只要盯住他，另一个人也进不了节奏。",
    "S1": "后场能下压就下压，回高球等于把进攻权还给对手。",
    "S2": "击球点低，球只能向上打，杀球和吊球都压不下去。",
    "S3": "上网最后一步不到位，只能伸手去够，击球点低，回位也慢。",
    "S4": "吊球被提前看出来，对手就能提前上网。",
    "P1": "主动失误是白送的分，业余比赛里少失误比多得分更管用。",
    "P2": "发球、接发和第三拍决定谁先拿到主动。",
}
TARGET = {
    "diff_pct_below": "后场时间比搭档多出的部分降到 {v} 个百分点以内",
    "back_pct_below": "后场时间比例降到 {v}% 以下",
    "side_pct_below": "偏向一侧的时间比例降到 {v}% 以下",
    "front_pct_above": "前场时间比例升到 {v}% 以上",
    "drop_pct_below": "后段速度的下降控制在 {v}% 以内",
    "long_win_pct_above": "长回合的胜率升到 {v}% 以上",
    "transition_pct_below": "过渡站位的时间降到 {v}% 以下",
    "too_close_pct_below": "两人相距太近的时间降到 {v}% 以下",
    "gap_zone_pct_below": "空当集中在同一区域的时间降到 {v}% 以下",
    "swaps_per_min_above": "每分钟前后换位达到 {v} 次以上",
    "leader_share_pct_below": "一个人的击球比例降到 {v}% 以下",
    "downward_pct_above": "后场高手击球的下压比例升到 {v}% 以上",
    "outside_pct_below": "这类击球里有问题的比例降到 {v}% 以下",
    "unforced_errors_below": "主动失误降到 {v} 次以内",
    "short_lost_pct_below": "三拍以内丢分的比例降到 {v}% 以下",
}
GOOD = {
    "M1": "回合内你只有 {back_pct}% 的时间留在后场，打完能回到中场。",
    "M3": "回合内你有 {front_pct}% 的时间在前场三分之一，上网积极。",
    "M4": "回合里你的移动速度前三分之一是 {speed_first_mps} 米/秒，后三分之一是 {speed_last_mps} 米/秒，体能保持到了最后。",
    "M5": "超过 {long_over_s} 秒的长回合你们赢了 {long_win_pct}%，比其余回合（{short_win_pct}%）高。",
    "D1": "你和搭档只有 {transition_pct}% 的时间处在过渡站位，前后和左右站位切换得清楚。",
    "D4": "你们平均每分钟前后换位 {swaps_per_min} 次，轮转积极。",
    "D5": "你和搭档的击球数是 {hits} 拍对 {partner_hits} 拍，分工均衡。",
    "S1": "程序认出你的 {overhead} 拍后场高手击球里有 {downward} 拍是下压（杀球 {smashes}、吊球 {drops}），主动进攻的意识好。",
    "S2": "程序认出你的 {strokes} 拍高手击球里有 {fine} 拍击球点不低于职业球员的中等水平。",
    "S3": "程序认出你的 {strokes} 拍网前击球里有 {fine} 拍弓步到位。",
    "S4": "程序认出你的 {strokes} 拍吊球里有 {fine} 拍的准备动作和杀球很像。",
    "P1": "判出胜负的回合里你打出 {winners} 个制胜球，主动失误 {unforced_errors} 次。",
    "P2": "三拍以内结束的 {short_rallies} 个回合里你们赢了 {short_won} 个。",
}
MAYBE = (("只有 {downward} 拍", "可能只有 {downward} 拍"), ("有 {outside} 拍", "可能有 {outside} 拍"),
         ("有 {fine} 拍", "可能有 {fine} 拍"), ("有 {downward} 拍", "可能有 {downward} 拍"))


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


def drill_text(d: dict) -> str:
    steps = "，".join(s.rstrip("。") for s in d["steps"])
    return f"练「{d['name']}」（{d['people']}）：{steps}。{d['volume']}；要点是{d['cues'][0]}。"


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


def build_report(doc: dict, player_id: int, library: dict | None = None) -> dict:
    """One player's report as blocks (and as text, see render())."""
    library = library or load_drills()
    drills = {d["id"]: d for d in library["drills"]}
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
        drill = drills.get(r["drills"][0]) if r["drills"] else None
        items.append({"rule": r["rule"], "title": r["title"], "tier": r["tier"], "saw": _sentence(r),
                      "examples": [mmss(t) for t in r["examples_s"]], "why": WHY[r["rule"]],
                      "drill_id": drill["id"] if drill else None, "drill": drill_text(drill) if drill else "",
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


def build_reports(doc: dict, library: dict | None = None) -> dict:
    library = library or load_drills()
    return {"schema": SCHEMA, "source": doc.get("source", ""), "match": doc["match"],
            "reports": [build_report(doc, p["id"], library) for p in doc["players"]]}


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


def allowed_numbers(doc: dict, player_id: int, library: dict | None = None) -> tuple[set, list]:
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

PRINCIPLES = """教练给反馈的做法：
- 一次只说一两点，先说做得好的，再说要改的。
- 只说看到的，每一点都带着数字和可以回看的时间。
- 每个要改的地方都落到一个能练的动作上，并给一个下次能对比的目标。
- 语气像球友之间说话，直接、具体，不说客套话。"""

SYSTEM_PROMPT = f"""你是一位羽毛球教练，帮业余球友复盘。程序已经从录像里算出了结论，写成了下面这份报告草稿；你的工作只是把它改得更自然、更像人说的话。

{PRINCIPLES}

必须遵守：
1. 不改、不加、不删任何数字和时间；草稿里没有的数字一个都不能出现。
2. 不加草稿里没有的结论、击球或建议。训练只能用草稿里那一条，做法、组数和次数原样保留，措辞可以顺一顺。
3. 草稿里写「可能」「把握不算大」的地方，保留这种不确定的语气。
4. 结构不变：一句总结、做得好的、最该改的、下次目标、数据说明；草稿里没有的块不要补。
5. 不比草稿长，用简体中文，用「你」称呼球员。只输出报告本身。"""

# for a small on-device model: the same rules in a few lines
SYSTEM_PROMPT_COMPACT = f"""你是羽毛球教练。把下面的报告草稿改得更自然，像球友之间说话。
规则：数字和时间一个都不能改、不能加；不加新的结论和训练；保留「可能」这类语气；结构和小标题不变；不比草稿长；只输出报告。"""


def build_prompt(report: dict, compact: bool = False) -> tuple[str, str]:
    """(system, user) asking a model to reword one player's template report."""
    user = f"球员：{report['name']}\n\n报告草稿：\n\n{report['text']}"
    return (SYSTEM_PROMPT_COMPACT if compact else SYSTEM_PROMPT), user


def accept(model_text: str, doc: dict, report: dict, library: dict | None = None) -> tuple[str, list[str]]:
    """The model's text when its numbers check out, else the template report. Returns (text, bad numbers)."""
    times, values = allowed_numbers(doc, report["player_id"], library)
    bad = check_numbers(model_text, times, values)
    return (report["text"] if bad else model_text.strip() + "\n"), bad
