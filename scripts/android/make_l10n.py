"""The app's texts for Android, from the iPhone's string catalogs (one set of translations for both apps):
ios/BadmintonAnalysis/App/Localizable.xcstrings (the UI) and Terms.xcstrings (the words the analysis writes),
plus android/app/l10n-extra.json for texts only the Android app has (same shape: {key: {"en", "zh-Hant"}}).

Keys are the Simplified Chinese source; values are converted to java.util.Formatter: %lld/%ld/%d -> %d,
%@ -> %s, positions kept (%1$lld -> %1$d). Writes <out>/l10n/strings.json and <out>/l10n/terms.json:
{"en": {key: text}, "zh-Hant": {key: text}, "zh-Hans": {key: text}} (zh-Hans only where it differs from the key).

usage: python3 scripts/android/make_l10n.py <assets out dir>
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LANGS = ["en", "zh-Hant", "zh-Hans"]


def java(s: str) -> str:
    s = re.sub(r"%(\d+\$)?(?:lld|ld|lu|llu|d|i)", lambda m: "%" + (m.group(1) or "") + "d", s)
    s = re.sub(r"%(\d+\$)?@", lambda m: "%" + (m.group(1) or "") + "s", s)
    return s


def table(path: Path, extra: dict | None = None) -> dict:
    out = {l: {} for l in LANGS}
    strings = json.loads(path.read_text())["strings"]
    for key, v in strings.items():
        if not key:
            continue
        for lang, loc in v.get("localizations", {}).items():
            unit = loc.get("stringUnit")
            if lang in out and unit and unit.get("value") is not None:
                if lang == "zh-Hans" and unit["value"] == key:
                    continue
                out[lang][java(key)] = java(unit["value"])
            elif lang in out and "variations" in loc:  # plural forms: take "other"
                other = loc["variations"].get("plural", {}).get("other", {}).get("stringUnit", {}).get("value")
                if other:
                    out[lang][java(key)] = java(other)
    for key, v in (extra or {}).items():
        for lang, text in v.items():
            out[lang][java(key)] = java(text)
    return out


def main() -> int:
    out = Path(sys.argv[1]) / "l10n"
    out.mkdir(parents=True, exist_ok=True)
    app = ROOT / "ios/BadmintonAnalysis/App"
    extra_file = ROOT / "android/app/l10n-extra.json"
    extra = json.loads(extra_file.read_text()) if extra_file.exists() else {}
    for name, src, ex in [("strings", app / "Localizable.xcstrings", extra), ("terms", app / "Terms.xcstrings", None)]:
        (out / f"{name}.json").write_text(json.dumps(table(src, ex), ensure_ascii=False, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
