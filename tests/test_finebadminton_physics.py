import importlib.util
import sys
from pathlib import Path

import numpy as np

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"


def _load(name):
    sys.path.insert(0, str(SCRIPTS))
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


FP = _load("finebadminton_physics")
TP = _load("train_stroke_physics")


class _Track:
    def __init__(self, tid, side, det):
        self.id, self.side, self.det_index = tid, side, np.asarray(det)


class _Tracking:
    def __init__(self, tracks):
        self.tracks = tracks


def test_physics_class_mapping():
    from badminton.strokes import PHYSICS_CLASSES

    assert FP.physics_class("serve", ["short serve"]) is None
    assert FP.physics_class("push shot", ["flat lift"]) == "lift"
    assert FP.physics_class("push shot", []) == "push"
    assert FP.physics_class("net kill", []) == "push"
    assert FP.physics_class("block", []) == "net shot"
    assert FP.physics_class("block", ["high block"]) is None
    assert FP.physics_class("cross-court net shot", []) == "net shot"
    assert FP.physics_class("kill", ["slice smash", "jump smash"]) == "smash"
    assert FP.physics_class("drop shot", ["stop drop shot"]) == "drop"
    assert FP.physics_class("clear", ["attacking clear"]) == "clear"
    assert FP.physics_class("", []) is None
    assert set(FP.PHYSICS_CLASS.values()) == set(PHYSICS_CLASSES)


def _label_doc():
    def shot(f, who, t, sub=()):
        return {"start_frame": f, "end_frame": f + 20, "player": "x",
                "Foundational Actions Level": {"hit type": t, "subtype": list(sub), "hitter": who}}

    return [{"video": "0042.mp4", "fps": 30, "start_frame": 100, "end_frame": 300,
             "hitting": [shot(110, "bottom", "serve", ["short serve"]), shot(140, "top", "net shot"),
                         {"start_frame": None}, shot(170, "bottom", "kill", ["jump smash"])]}]


def test_rallies_doc():
    doc = FP.rallies_doc(_label_doc())
    assert doc["match"] == "0042" and doc["rallies"] == [[100, 300]]
    assert doc["hits"] == [110, 140, 170]  # label frames, as scripts/bfmd_hits.py reads them
    s = doc["shots"]
    assert [x["frame"] for x in s] == [110 + FP.LABEL_TO_CONTACT, 143, 173]
    assert [x["side"] for x in s] == ["near", "far", "near"]
    assert [x["physics_class"] for x in s] == [None, "net shot", "smash"]


def test_snap():
    out = FP.snap(np.array([10, 20, 40]), np.array([12, 25, 41]))
    assert out.tolist() == [12, 20, 41]  # 20: nearest candidate 25 is 5 away, more than SNAP
    assert FP.snap(np.array([5]), np.array([], int)).tolist() == [5]


def test_labelled_hits():
    shots = FP.rallies_doc(_label_doc())["shots"]
    fmap = list(range(100, 200))  # clip frame j = video frame 100 + j
    data = {"frame": np.arange(100)}
    near = _Track(1, 0, np.zeros(100, int))
    far = _Track(2, 1, np.where(np.arange(100) < 60, 0, -1))  # far player lost after clip frame 60
    hits = FP.labelled_hits(shots, fmap, data, _Tracking([near, far]), 30.0, np.array([14, 44]))
    assert [h["frame"] for h in hits] == [14, 44, 73]
    assert [h["player_id"] for h in hits] == [1, 2, 1]
    assert hits[1]["label"]["physics_class"] == "net shot"


def test_table_csv(tmp_path):
    p = tmp_path / "t.csv"
    p.write_text("match,class,a,b\n0001,smash,1.5,\n0002,,2,3\n0002,lift,,4\n0001,drop,0,0\n")
    X, y, g, names = TP.table_csv(p, ["lift", "smash", "drop"], ["a", "b"])
    assert names == ["0001", "0002"] and g.tolist() == [0, 1, 0]
    assert y.tolist() == [1, 0, 2]
    assert X[0, 0] == 1.5 and np.isnan(X[0, 1]) and np.isnan(X[1, 0])


SS = _load("shuttleset_physics")


def test_shuttleset_class_mapping():
    assert SS.physics_class_of("殺球") == "smash" and SS.physics_class_of("點扣") == "smash"
    assert SS.physics_class_of("過度切球") == "drop"  # spelled with 度 in the data
    assert SS.physics_class_of("擋小球") == "net shot" and SS.physics_class_of("撲球") == "push"
    assert SS.physics_class_of("發短球") is None and SS.physics_class_of("未知球種") is None


def test_shuttleset_rally_rows():
    H = np.eye(3)  # camera = court units: corners (25, 150) .. (325, 810), net at y 480

    def shot(k, who, t, f, x, y, hh="1.0"):
        return {"ball_round": str(k), "player": who, "type": t, "frame_num": str(f), "hit_height": hh,
                "player_location_x": str(x), "player_location_y": str(y)}

    rows = SS.rally_rows([shot(1, "A", "發短球", 100, 175, 560, "2.0"), shot(2, "B", "推球", 115, 175, 380, "2.0"),
                          shot(3, "A", "殺球", 400, 225, 760)], H, "m")
    assert [r["class"] for r in rows] == ["", "push", "smash"]
    u = SS.M_PER_UNIT
    assert abs(rows[1]["from_net_m"] - 100 * u) < 1e-9 and rows[1]["overhead"] == 0.0
    assert np.isnan(rows[1]["reply_from_net_m"])  # the reply came 9.5 s later: not the reply
    assert abs(rows[0]["reply_from_net_m"] - 100 * u) < 1e-9 and abs(rows[0]["flight_s"] - 0.5) < 1e-9
    assert rows[0]["across_m"] == 0.0 and rows[2]["overhead"] == 1.0
