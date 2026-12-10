"""界面开发用：给示例数据补一份 spots.json（跑位页半场图的击球点、回位点、九宫格、两种站位下的平均位置）。

    .venv/bin/python ios/scripts/make_demo_spots.py ~/badminton_uploads/<任务> /tmp/ba-demo/jobs/v1/results/spots.json

手机上这个文件是 AnalysisKit 的 Spots 在分析最后写的（Mac 的流程里没有它）。示例数据来自 Mac 的结果文件夹，
所以这里照同样的算法用 Mac 的 skeleton.npz、strokes.json、movement.json 算一份：位置用 movement 的平滑轨迹，
回合内的帧用 movement.json 的回合，两人站位的门槛和 positioning 一样（连线和球网的夹角大于 60 度算前后站，小于 30 度算左右站）。
"""
import glob, json, sys

import numpy as np

from badminton.court import CourtCalibration
from badminton.movement import smooth_track
from badminton.tracking import load_npz, track_players

JOB, OUT = sys.argv[1].rstrip('/'), sys.argv[2]
D = glob.glob(JOB + '/analysis-*/*.skeleton.npz')[0][:-len('skeleton.npz')]
NET, WIDTH = 6.7, 6.1

mov = json.load(open(D + 'movement.json'))
strokes = json.load(open(D + 'strokes.json'))['strokes']
per_side = max(sum(p['side'] == s for p in mov['players']) for s in ('near', 'far'))
tracking = track_players(load_npz(D + 'skeleton.npz'), CourtCalibration.load(glob.glob(JOB + '/*.court.json')[0]), per_side)
t, frame = tracking.time_s, tracking.frame
play = np.zeros(len(t), bool)
for r in mov['rallies']:
    play |= (t >= r['start_s']) & (t <= r['end_s'])
xy = lambda v: [round(float(v[0]), 2), round(float(v[1]), 2)]

players = {}
for tr in tracking.tracks:
    pos = smooth_track(tr.xy, t, cov=getattr(tr, 'meas_cov', None))[0]
    side = ('near', 'far')[tr.side]
    hits, ready = [], []
    for s in strokes:
        v = pos[int(np.argmin(np.abs(frame - s['frame'])))]
        if np.isnan(v).any():
            continue
        if s['player_id'] == tr.id:
            hits.append({'xy': xy(v), 't': round(s['time_s'], 2), 'group': s['group'], 'type': s['type']})
        elif s['side'] != side:
            ready.append(xy(v))
    q = pos[play]
    q = q[~np.isnan(q).any(1)]
    depth, across = (q[:, 1] - NET, WIDTH - q[:, 0]) if tr.side else (NET - q[:, 1], q[:, 0])
    row = np.clip(np.floor(depth / (NET / 3)).astype(int), 0, 2)
    col = np.clip(np.floor(across / (WIDTH / 3)).astype(int), 0, 2)
    one = {'side': side, 'grid': [[round(100 * float(((row == i) & (col == j)).mean()), 1) if len(q) else 0.0 for j in range(3)] for i in range(3)],
           'hits': hits, 'ready': ready}
    if ready:
        one['ready_mean'] = xy(np.mean(ready, axis=0))
    players[str(tr.id)] = one

pairs = []
for side in (0, 1):
    two = [tr for tr in tracking.tracks if tr.side == side]
    if len(two) != 2:
        continue
    a, b = (smooth_track(tr.xy, t)[0] for tr in two)
    ok = play & ~np.isnan(a).any(1) & ~np.isnan(b).any(1)
    if not ok.any():
        continue
    d = b - a
    angle = np.degrees(np.arctan2(np.abs(d[:, 1]), np.abs(d[:, 0])))
    ids = [str(tr.id) for tr in two]

    def formation(m, a_first, names):
        out = {'pct': round(100 * float(m.sum()) / float(ok.sum()), 1)}
        if m.any():
            first, second = np.where(a_first[:, None], a, b)[m], np.where(a_first[:, None], b, a)[m]
            share = 100 * float(a_first[m].mean())
            out.update({f'{names[0]}_xy': xy(first.mean(0)), f'{names[1]}_xy': xy(second.mean(0)),
                        f'{names[0]}_share': {ids[0]: round(share, 1), ids[1]: round(100 - share, 1)},
                        'spacing_m': round(float(np.hypot(d[m, 0], d[m, 1]).mean()), 1)})
        return out

    pairs.append({'ids': [tr.id for tr in two], 'side': ('near', 'far')[side],
                  'side_by_side': formation(ok & (angle < 30), (a[:, 0] > b[:, 0]) if side else (a[:, 0] < b[:, 0]), ('left', 'right')),
                  'front_back': formation(ok & (angle > 60), (a[:, 1] < b[:, 1]) if side else (a[:, 1] > b[:, 1]), ('front', 'back'))})

json.dump({'schema': 1, 'players': players, 'pairs': pairs}, open(OUT, 'w'), ensure_ascii=False)
print(OUT, {k: (len(v['hits']), len(v['ready'])) for k, v in players.items()},
      [(p['ids'], p['side_by_side']['pct'], p['front_back']['pct']) for p in pairs])
