import numpy as np

from badminton.clothes import NAMES, NC, describe
from badminton.tracking import track_players
from test_tracking import FPS, calib_for, make_data


def outfit(top, bottom, shoe, legs="skin"):
    """(4, NC+1) clothes histogram of someone wearing these colours."""
    h = np.zeros((4, NC + 1))
    h[0, NAMES.index(top)] = 1
    h[1, NAMES.index(bottom)] = 1
    if legs == "skin":
        h[2, NC] = 0.9
        h[2, NAMES.index("灰")] = 0.1
    else:
        h[2, NAMES.index(legs)] = 1
    h[3, NAMES.index(shoe)] = 1
    return h


def add_clothes(data, truth, outfits, rng):
    """data["clothes"] from which true trajectory each detection belongs to (nearest), a little noise."""
    F, P = data["valid"].shape
    out = np.full((F, P, 4, NC + 1), np.nan, np.float16)
    for i in range(F):
        for p in np.flatnonzero(data["valid"][i]):
            d = [np.hypot(*(data["court_xy"][i, p] - tr[i])) if np.isfinite(tr[i]).all() else np.inf for tr in truth]
            h = outfits[int(np.argmin(d))] + rng.uniform(0, 0.05, (4, NC + 1))
            out[i, p] = h / h.sum(-1, keepdims=True)
    data["clothes"] = out
    return data


def follows(tracking, data, truth, who):
    """Share of the frames where person `who` is seen that the track nearest to them has them."""
    true = truth[who]
    best = min(tracking.tracks, key=lambda t: np.nanmean(np.hypot(*(t.raw_xy - true).T)))
    seen = np.isfinite(true).all(1)
    err = np.hypot(*(best.raw_xy - true).T)
    return np.mean(err[seen] < 0.2), best


def swap_scene(F=120, gap=(40, 100)):
    """Near partners at x=1.2 / 4.8; they are off camera for 4 s and come back on the other sides.
    Far pair stays put. Position alone gives the near ids to the wrong people after the gap."""
    t = np.arange(F) / FPS
    a = np.stack([np.full(F, 1.2), np.full(F, 3.0)], 1)
    b = np.stack([np.full(F, 4.8), np.full(F, 3.0)], 1)
    a[gap[1]:, 0], b[gap[1]:, 0] = 4.8, 1.2
    for p in (a, b):
        p[gap[0]:gap[1]] = np.nan
    c = np.stack([np.full(F, 1.5), np.full(F, 10.0)], 1)
    e = np.stack([np.full(F, 4.5), 10.0 + 0.2 * np.sin(t)], 1)
    return [a, b, c, e]


def frames_of(truth):
    F = len(truth[0])
    return [[(*p[i], 0) if np.isfinite(p[i]).all() else None for p in truth] for i in range(F)]


def test_clothes_fix_partners_swapped_after_a_break(camera):
    calib = calib_for(camera)
    truth = swap_scene()
    outfits = [outfit("白", "黑", "白"), outfit("红", "红", "粉", legs="红"), outfit("蓝", "黑", "白"), outfit("黑", "灰", "白")]
    data = make_data(camera, calib, frames_of(truth))
    plain = track_players(data, calib, 2, use_clothes=False)
    share, _ = follows(plain, data, truth, 0)
    assert share < 0.8  # the tracker alone mixes them up
    data = add_clothes(data, truth, outfits, np.random.default_rng(1))
    fixed = track_players(data, calib, 2)
    for who in range(4):
        share, track = follows(fixed, data, truth, who)
        assert share == 1.0, (who, share)
    assert fixed.identity["near"]["status"] == "ok"
    words = {t.description for t in fixed.tracks}
    assert words == {"白衣黑短裤白鞋", "红衣红长裤粉鞋", "蓝衣黑短裤白鞋", "黑衣灰短裤白鞋"}


def test_someone_else_picked_at_the_start_is_dropped(camera):
    """For the first second a spectator stands where player a will be (a not seen); then a comes."""
    calib = calib_for(camera)
    F = 90
    a = np.stack([np.full(F, 1.2), np.full(F, 3.0)], 1)
    a[:15] = np.nan
    x = np.full((F, 2), np.nan)
    x[:15] = (1.0, 2.6)
    b = np.stack([np.full(F, 4.8), np.full(F, 3.0)], 1)
    c = np.stack([np.full(F, 1.5), np.full(F, 10.0)], 1)
    e = np.stack([np.full(F, 4.5), np.full(F, 10.0)], 1)
    truth = [a, b, c, e, x]
    outfits = [outfit("白", "黑", "白"), outfit("红", "红", "白"), outfit("蓝", "黑", "白"), outfit("黑", "灰", "白"),
               outfit("绿", "棕", "黑", legs="棕")]
    data = add_clothes(make_data(camera, calib, frames_of(truth)), truth, outfits, np.random.default_rng(2))
    plain = track_players(data, calib, 2, use_clothes=False)
    assert any(t.seen[:15].any() and np.nanmax(np.hypot(*(t.raw_xy[:15] - x[:15]).T)) < 0.2 for t in plain.tracks)
    fixed = track_players(data, calib, 2)
    for t in fixed.tracks:  # nobody follows the spectator any more
        near_x = np.hypot(*(t.raw_xy[:15] - x[:15]).T)
        assert not (near_x < 0.2).any()
    assert len(fixed.tracks) == 4


def test_partners_dressed_alike_keep_tracker_ids(camera):
    calib = calib_for(camera)
    truth = swap_scene()
    same = outfit("黑", "黑", "白")
    outfits = [same, same, outfit("蓝", "黑", "白"), outfit("红", "灰", "白")]
    data = make_data(camera, calib, frames_of(truth))
    plain = track_players(data, calib, 2, use_clothes=False)
    data = add_clothes(data, truth, outfits, np.random.default_rng(3))
    fixed = track_players(data, calib, 2)
    assert fixed.identity["near"]["status"] == "same_dress"
    assert fixed.identity["far"]["status"] == "ok"
    near_plain = [t.det_index for t in plain.tracks if t.side == 0]
    near_fixed = [t.det_index for t in fixed.tracks if t.side == 0]
    assert all((p == f).all() for p, f in zip(near_plain, near_fixed))


def test_describe_white_and_grey_together_is_light_grey():
    h = outfit("白", "黑", "白")
    h[0] = 0
    h[0, NAMES.index("白")], h[0, NAMES.index("灰")] = 0.55, 0.45
    assert describe(h) == "浅灰衣黑短裤白鞋"
    assert describe(outfit("黑", "黑", "黑", legs="黑")) == "黑衣黑长裤黑鞋"


def test_frame_clothes_reads_colours_from_pixels():
    import cv2

    from badminton.clothes import Light, frame_clothes

    img = np.zeros((200, 120, 3), np.uint8)
    img[:] = (60, 140, 40)  # green floor
    kp = np.zeros((17, 2))
    kp[[5, 6]] = (45, 40), (75, 40)
    kp[[11, 12]] = (48, 85), (72, 85)
    kp[[13, 14]] = (48, 120), (72, 120)
    kp[[15, 16]] = (48, 155), (72, 155)
    sc = np.ones(17)
    cv2.rectangle(img, (40, 35), (80, 88), (30, 30, 200), -1)  # red shirt
    cv2.rectangle(img, (40, 85), (80, 112), (40, 20, 10), -1)  # navy shorts (dark, saturated blue)
    for x in (48, 72):
        cv2.rectangle(img, (x - 5, 112), (x + 5, 155), (120, 160, 215), -1)  # bare shins
        cv2.rectangle(img, (x - 6, 155), (x + 6, 168), (240, 240, 240), -1)  # white shoes
    box = np.array([[35, 30, 85, 170]], float)
    h = frame_clothes(img, box, kp[None], sc[None], Light())[0].astype(float)
    assert NAMES[int(np.argmax(h[0, :NC]))] == "红"
    assert NAMES[int(np.argmax(h[1, :NC]))] == "蓝"
    assert h[2, NC] > 0.8  # skin
    assert NAMES[int(np.argmax(h[3, :NC]))] == "白"
    assert describe(h) == "红衣蓝短裤白鞋"


def test_warm_light_is_corrected_only_when_lines_look_yellow():
    from badminton.clothes import balance_gains

    assert balance_gains((150, 150, 152)) is None
    g = balance_gains((177, 224, 245))  # BGR of the lines under a yellow hall light
    assert g[0] > 1.1 and g[2] < 0.9


def test_two_alike_players_get_words_apart():
    from badminton.clothes import describe_apart

    a, b = outfit("黑", "白", "白"), outfit("黑", "白", "白")
    a[1] = b[1] = 0
    a[1, NAMES.index("白")], a[1, NAMES.index("灰")] = 0.7, 0.2
    b[1, NAMES.index("白")], b[1, NAMES.index("灰")] = 0.65, 0.25
    assert describe(a) == describe(b)
    assert describe_apart(a, b) == ("黑衣白短裤白鞋", "黑衣灰短裤白鞋")
