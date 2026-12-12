"""Check that every string of the iPhone app is translated into every language.

    python scripts/check_xcstrings.py [catalog.xcstrings ...]

Without arguments it checks ios/BadmintonAnalysis/**/*.xcstrings. A string counts as translated when
each language other than the source (zh-Hans) has a value in state "translated", in every plural or
device variation. Strings marked "Don't translate" and stale ones (no longer in the code) are skipped.
Run it after an Xcode build too: the build adds new strings from the code to the catalogs, untranslated.
Exit status 1 and one line per gap when anything is missing.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LANGUAGES = ("zh-Hans", "en", "zh-Hant")


def _states(entry: dict):
    """The state of every leaf string unit under one language's entry (plurals, devices...)."""
    if "stringUnit" in entry:
        yield entry["stringUnit"].get("state"), entry["stringUnit"].get("value")
    for kinds in entry.get("variations", {}).values():
        for sub in kinds.values():
            yield from _states(sub)
    for sub in entry.get("substitutions", {}).values():
        yield from _states(sub)


def problems(path: Path, languages=LANGUAGES) -> list[str]:
    doc = json.loads(path.read_text(encoding="utf-8"))
    source = doc.get("sourceLanguage", "zh-Hans")
    out = []
    for key, item in doc["strings"].items():
        if item.get("shouldTranslate") is False or item.get("extractionState") == "stale":
            continue
        locs = item.get("localizations", {})
        for lang in languages:
            if lang == source:
                continue
            entry = locs.get(lang)
            if entry is None:
                out.append(f"{path.name}: {lang} 没有翻译: {key!r}")
                continue
            bad = [s for s, v in _states(entry) if s != "translated" or not v]
            if bad or not list(_states(entry)):
                out.append(f"{path.name}: {lang} 的翻译还没完成（{', '.join(map(str, bad)) or '空'}）: {key!r}")
    return out


def main(argv: list[str]) -> int:
    paths = [Path(a) for a in argv] or sorted((ROOT / "ios" / "BadmintonAnalysis").rglob("*.xcstrings"))
    found = [p for path in paths for p in problems(path)]
    for line in found:
        print(line)
    print(f"检查了 {len(paths)} 个字符串表，{len(found)} 处没翻译完" if found else f"{len(paths)} 个字符串表都翻译完了")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
