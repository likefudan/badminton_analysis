"""Reference for AnalysisKit's Review.swift (review.py's summary and request for the AI report, points.digest).

    python scripts/export_golden_review.py fixtures ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures/review.json
    python scripts/export_golden_review.py real <stem>.movement.json <court.json> <shuttle.csv> <fps> out.json \
        [--positioning <stem>.positioning.json] [--points <stem>.points.json] [--technique <stem>.technique.json]

`fixtures`: the synthetic doubles match of synthetic.json (movement, positioning, calibration) with the
shuttle rows and points of shuttle_match.json, with and without calibration / shuttle / points, and with
the technique.json of technique.json's matches (逐拍分析).
Each case holds the inputs (court.json text, shuttle rows, the JSON files) and what review.py makes:
review.summary.json (json.dumps indent=1) and review.request.json.
"""
from __future__ import annotations

import json
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from badminton import points as PT  # noqa: E402
from badminton import review as rv  # noqa: E402
from badminton import technique as TQ  # noqa: E402
from badminton.court import CourtCalibration  # noqa: E402

FIX = Path(__file__).resolve().parents[1] / "ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures"


def court_text(calib_dict: dict) -> str:
    d = dict(calib_dict)
    if isinstance(d.get("image_points"), list):
        d["image_points"] = {k: v for k, v in d["image_points"]}
    return json.dumps(d)


def case(name, movement, source, court_json=None, rows=None, fps=None, positioning=None, points=None, technique=None):
    calib = None
    if court_json:
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            f.write(court_json)
        calib = CourtCalibration.load(f.name)
    shuttle = None
    if rows is not None:
        with tempfile.NamedTemporaryFile("w", suffix=".csv", delete=False) as f:
            f.write("Frame,Visibility,X,Y\n" + "".join(f"{r[0]},{r[1]},{r[2]},{r[3]}\n" for r in rows))
        shuttle = rv.shuttle_stats(f.name, fps, movement.get("rallies", []))
    digest = PT.digest(points) if points else None
    extras = {"positioning": positioning} if positioning else {}
    tq = TQ.digest(technique) if technique else None
    summary = rv.build_summary(movement, source=source, extras=extras, calib=calib, shuttle=shuttle, points=digest,
                               technique=tq)
    return {"name": name, "source": source, "movement": movement, "court_json": court_json, "rows": rows, "fps": fps,
            "positioning": positioning, "points": points, "technique": technique,
            "summary": json.dumps(summary, ensure_ascii=False, indent=1),
            "request": json.dumps(rv.request_json(summary), ensure_ascii=False, indent=1)}


def main() -> int:
    mode = sys.argv[1]
    if mode == "fixtures":
        syn = json.loads((FIX / "synthetic.json").read_text())
        match = json.loads((FIX / "shuttle_match.json").read_text())
        court = court_text(syn["calibration"])
        rows = [[int(r[0]), int(r[1]), int(r[2]), int(r[3])] for r in match["rows"]]
        mv, pos = syn["movement"], syn["positioning"]
        cases = [case("plain", mv, "plain"),
                 case("calib", mv, "IMG_0001", court_json=court, positioning=pos),
                 case("full", mv, "IMG_0002_sdr", court_json=court, rows=rows, fps=float(match["fps"]), positioning=pos,
                      points=match["points"])]
        tech = FIX / "technique.json"  # export_golden_technique.py fixtures, run before this
        if tech.exists():
            for m in json.loads(tech.read_text())["matches"]:
                if m["name"] in ("lots", "lots_no_reference"):
                    cases.append(case("technique_" + m["name"], mv, "IMG_0003", court_json=court, rows=rows,
                                      fps=float(match["fps"]), positioning=pos, points=match["points"],
                                      technique=json.loads(m["technique"])))
        Path(sys.argv[2]).write_text(json.dumps({"cases": cases}, ensure_ascii=False))
    else:
        mv_path, court_path, csv_path, fps, out = sys.argv[2:7]
        opts = dict(zip(sys.argv[7::2], sys.argv[8::2]))
        import csv

        with open(csv_path) as f:
            rows = [[int(r["Frame"]), int(r["Visibility"]), int(r["X"]), int(r["Y"])] for r in csv.DictReader(f)]
        pos = json.loads(Path(opts["--positioning"]).read_text()) if "--positioning" in opts else None
        pts = json.loads(Path(opts["--points"]).read_text()) if "--points" in opts else None
        tq = json.loads(Path(opts["--technique"]).read_text()) if "--technique" in opts else None
        c = case(Path(mv_path).name, json.loads(Path(mv_path).read_text()), rv.stem_of(Path(mv_path)),
                 court_json=Path(court_path).read_text(), rows=rows, fps=float(fps), positioning=pos, points=pts,
                 technique=tq)
        Path(out).write_text(json.dumps({"cases": [c]}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
