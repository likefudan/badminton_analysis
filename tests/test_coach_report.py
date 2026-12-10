import glob
import json
import os

import pytest

from badminton import coach_report as cr

RUNS = sorted(glob.glob(os.environ.get("COACH_RUNS", "/nonexistent") + "/*/*.findings.json"))


def _doc():
    check = {"rule": "S1", "kind": "finding", "variant": "", "title": "后场被动回高球多，下压少", "tier": "B",
             "numbers": {"overhead": 9, "downward": 3, "smashes": 2, "drops": 1, "clears": 6, "downward_pct": 33.3},
             "value": 33.3, "target": {"downward_pct_above": 45}, "examples_s": [52.0, 224.4], "drills": ["O01"]}
    good = {"rule": "M4", "kind": "strength", "variant": "", "title": "体能保持得好", "tier": "A",
            "numbers": {"speed_first_mps": 0.84, "speed_last_mps": 0.95, "drop_pct": -13.1},
            "value": -13.1, "target": {}, "examples_s": [], "drills": []}
    p = {"id": 1, "name": "球员 1", "side": "near", "position_sigma": {"along_m": 0.09, "across_m": 0.05},
         "checks": [check, good], "strength": "M4", "improvements": ["S1"]}
    return {"source": "x", "match": {"minutes": 10, "format": "双打", "rallies": 21, "small_sample": False,
                                     "too_short": False}, "players": [p]}


def test_template_passes_its_own_check():
    doc = _doc()
    rep = cr.build_report(doc, 1)
    times, values = cr.allowed_numbers(doc, 1)
    assert cr.check_numbers(rep["text"], times, values) == []
    assert "0:52" in rep["text"] and "只许下压的半场对抗" in rep["text"] and "可能只有 3 拍" in rep["text"]
    assert rep["text"].index("做得好的") < rep["text"].index("最该改的")


def test_check_catches_invented_numbers_and_times():
    doc = _doc()
    times, values = cr.allowed_numbers(doc, 1)
    assert cr.check_numbers("你有 4 拍下压，看 0:53。", times, values) == ["0:53", "4"]
    assert cr.check_numbers("下压 33% ，目标 45%，看 3:44。", times, values) == []  # 33.3 shown as 33
    assert cr.check_numbers("下压 33.4%", times, values) == ["33.4"]
    assert cr.check_numbers("速度 0.8 米/秒", times, values) == []
    assert cr.check_numbers("跑了 1200 米", times, values) == ["1200"]


def test_accept_falls_back_to_template():
    doc = _doc()
    rep = cr.build_report(doc, 1)
    text, bad = cr.accept("你的杀球有 70% 得分。", doc, rep)
    assert bad == ["70"] and text == rep["text"]
    text, bad = cr.accept("9 拍后场球里可能只有 3 拍下压。", doc, rep)
    assert bad == [] and text.startswith("9 拍")


def test_prompt_is_short_and_carries_the_draft():
    rep = cr.build_report(_doc(), 1)
    for compact in (False, True):
        system, user = cr.build_prompt(rep, compact=compact)
        assert rep["text"] in user and "数字" in system
    assert len(cr.SYSTEM_PROMPT_COMPACT) < 200 and len(cr.SYSTEM_PROMPT) < 700


def test_nothing_to_say():
    doc = _doc()
    doc["players"][0].update(strength=None, improvements=[])
    rep = cr.build_report(doc, 1)
    assert "没有足够可靠的发现" in rep["text"] and rep["improvements"] == []


@pytest.mark.parametrize("path", RUNS)
def test_real_sessions_pass(path):
    doc = json.load(open(path))
    for rep in cr.build_reports(doc)["reports"]:
        times, values = cr.allowed_numbers(doc, rep["player_id"])
        assert cr.check_numbers(rep["text"], times, values) == []


def test_phone_reads_the_same_files():
    from pathlib import Path

    from badminton import findings as fd

    res = Path(__file__).resolve().parents[1] / "ios/AnalysisKit/Sources/AnalysisKit/Resources"
    for path in (fd.DRILLS_PATH, fd.TEXTS_PATH):
        assert (res / path.name).read_bytes() == path.read_bytes(), f"copy {path.name} to {res}"


def test_every_rule_has_its_sentences():
    from badminton import findings as fd

    for rule, (_, strength, *_rest) in fd.RULES.items():
        assert rule in cr.WHY and any(k[0] == rule for k in cr.SAW), rule
        assert (rule in cr.GOOD) == (strength is not None), rule
    assert ("M3", "singles") in cr.SAW and ("M3", "doubles") in cr.SAW and ("M1", "singles") in cr.SAW


def test_prompt_for_all_players():
    doc = _doc()
    out = cr.build_document(doc)
    assert out["prompt_all"].startswith(cr.SYSTEM_PROMPT) and out["reports"][0]["text"] in out["prompt_all"]
    assert out["reports"][0]["prompt"]["max_tokens"] == cr.MAX_TOKENS
