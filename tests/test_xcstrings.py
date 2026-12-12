"""Every string of the iPhone app has an English and a Traditional Chinese translation."""
import importlib.util
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("check_xcstrings", ROOT / "scripts" / "check_xcstrings.py")
cx = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cx)


def test_app_catalogs_are_fully_translated():
    paths = sorted((ROOT / "ios" / "BadmintonAnalysis").rglob("*.xcstrings"))
    assert paths
    assert [p for path in paths for p in cx.problems(path)] == []


def test_gaps_are_found(tmp_path):
    unit = lambda v, s="translated": {"stringUnit": {"state": s, "value": v}}
    doc = {"sourceLanguage": "zh-Hans", "version": "1.0", "strings": {
        "好": {"localizations": {"en": unit("OK"), "zh-Hant": unit("好")}},
        "新": {},
        "半": {"localizations": {"en": unit("Half", "needs_review"), "zh-Hant": unit("半")}},
        "%lld 拍": {"localizations": {"zh-Hant": unit("%lld 拍"), "en": {"variations": {"plural": {
            "one": unit("%lld shot"), "other": unit("", "new")}}}}},
        "旧": {"extractionState": "stale"},
        "BA": {"shouldTranslate": False},
    }}
    path = tmp_path / "L.xcstrings"
    path.write_text(json.dumps(doc, ensure_ascii=False))
    found = cx.problems(path)
    assert len(found) == 4  # 新 ×2 languages, 半 en, plural other
    assert all("好" not in line for line in found)
