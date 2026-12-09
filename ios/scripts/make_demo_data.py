"""界面开发用：从 Mac 处理节点的结果文件夹（默认 ~/badminton_uploads）拼一个示例数据文件夹（都是软链接），
给 Debug 版 App 的 -demoData 用（见 BadmintonAnalysis/App/DemoData.swift）。里面的任务编号是这台 Mac 上的，换机器要改。

    python3 ios/scripts/make_demo_data.py /tmp/ba-demo [结果文件夹]
"""
import json, os, glob, sys, time, shutil
UP = os.path.expanduser(sys.argv[2] if len(sys.argv) > 2 else '~/badminton_uploads')
OUT = sys.argv[1]
shutil.rmtree(OUT, ignore_errors=True)
os.makedirs(OUT)

def job(prefix):
    return glob.glob(f'{UP}/{prefix}*')[0]

def link_results(vid, prefix, full=True):
    d = job(prefix)
    dst = f'{OUT}/videos/{vid}'
    os.makedirs(dst)
    files = {}
    for f in glob.glob(d + '/web/*'):
        files[os.path.basename(f)] = f
    an = glob.glob(d + '/analysis-*')[0]
    for f in glob.glob(an + '/*') + glob.glob(an + '/shots/*'):
        if os.path.isdir(f): continue
        name = os.path.basename(f).split('.', 1)[1]  # strip "IMG_1191."
        if name.endswith(('.npz', '.csv', '.version', '.txt')): continue
        files.setdefault(name, f)
    for f in glob.glob(d + '/*.court.png'):
        pass
    if not full:
        files = {k: v for k, v in files.items() if k in ('cover.jpg', 'players.jpg', 'movement.json', 'court.jpg')}
    res = []
    for name, src in sorted(files.items()):
        os.symlink(src, f'{dst}/{name}')
        res.append({'name': name, 'size': os.path.getsize(src)})
    mov = [f for f in glob.glob(d + '/*.mov') + glob.glob(d + '/*.MOV')][0]
    return res, os.path.basename(mov), os.path.getsize(mov)

now = time.time()
iso = lambda t: time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime(t))
me = {'email': 'demo@example.com', 'name': 'Ke', 'role': 'admin', 'status': 'active', 'via': 'apple', 'owner': True,
      'canAnalyze': True, 'deviceAnalysis': True, 'partSize': 8388608}
json.dump(me, open(f'{OUT}/me.json', 'w'), ensure_ascii=False)

steps_done = [{'label': l, 'status': 'done', 'seconds': s} for l, s in
              [('转成标准视频', 42), ('球场标定', 9), ('骨架和球员', 312), ('羽毛球轨迹', 268), ('击球和回合', 14), ('卡片和视频', 151)]]
videos = []
def add(vid, prefix, title, days, dur, status='done', full=False, source=None, mode='doubles', uploader=None, **kw):
    res, fn, size = link_results(vid, prefix, full) if status in ('done',) else ([], *link_results(vid, prefix, False)[1:])
    v = {'id': vid, 'title': title, 'filename': fn, 'size': size, 'status': 'uploaded',
         'meta': {'duration': dur, 'width': 3840, 'height': 2160, 'fps': 60, 'lastModified': (now - days * 86400) * 1000},
         'options': {'mode': mode}, 'createdAt': iso(now - days * 86400), 'completedAt': iso(now - days * 86400 + 600),
         'uploader': uploader, 'source': source,
         'job': {'status': status, 'updatedAt': iso(now - 5), 'progress': {'steps': steps_done, 'videoSeconds': dur}},
         'results': res}
    v.update(kw)
    videos.append(v)

add('v1', '9845a355', '周六双打 第 2 局', 1.2, 621.9, full=True, playerNames={'1': 'Ke', '2': '老张'},
    ai=[{'kind': 'report', 'model': 'claude', 'inputTokens': 8200, 'outputTokens': 1500, 'costUsd': 0.06}])
add('v2', '2a2e7c59', '', 0.1, 487, status='processing')
videos[-1]['job'] = {'status': 'processing', 'stage': '羽毛球轨迹', 'updatedAt': iso(now - 4), 'progress': {'elapsedSeconds': 410, 'etaSeconds': 380, 'steps': [
    {'label': '转成标准视频', 'status': 'done', 'seconds': 38}, {'label': '球场标定', 'status': 'done', 'seconds': 8},
    {'label': '骨架和球员', 'status': 'done', 'seconds': 290}, {'label': '羽毛球轨迹', 'status': 'running', 'percent': 34, 'seconds': 74, 'etaSeconds': 150},
    {'label': '击球和回合', 'status': 'pending', 'estimateSeconds': 15}, {'label': '卡片和视频', 'status': 'pending', 'estimateSeconds': 160}]}}
add('v3', '7452af75', '和小林单打', 3.1, 412, mode='singles', source='device', uploader='demo@example.com')
add('v4', '89e30565', '', 6.0, 903)
add('v5', 'e2512d6a', '周三晚场', 8.2, 356, status='failed')
videos[-1]['job'] = {'status': 'failed', 'error': '球场标定没有成功：画面里找不到完整的球场线', 'updatedAt': iso(now - 86400), 'progress': {'steps': steps_done[:1] + [{'label': '球场标定', 'status': 'failed', 'seconds': 31}]}}
add('v6', '44c22eca', '', 12.5, 1260)

# AI report for v1: an earlier real report (another clip), only to show the markdown layout.
src = '/Users/kel/codebase/badminton_analysis/outputs/IMG_8923/IMG_8923_stab.review.md'
dst = f'{OUT}/videos/v1/review.md'
os.symlink(src, dst)
videos[0]['results'].append({'name': 'review.md', 'size': os.path.getsize(src)})

json.dump({'videos': videos, 'node': {'name': 'Mac', 'seenAt': iso(now + 86400 * 365)}, 'now': iso(now)}, open(f'{OUT}/videos.json', 'w'), ensure_ascii=False)
json.dump({'available': True, 'models': [{'id': 'a', 'label': 'Claude'}], 'defaultModel': 'a'}, open(f'{OUT}/ai.json', 'w'))
print(OUT, [(v['id'], len(v['results'])) for v in videos])
