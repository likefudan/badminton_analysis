"""界面开发用：从 Mac 处理节点的结果文件夹（默认 ~/badminton_uploads）拼一个示例数据文件夹，
给 Debug 版 App 的 -demoData 用（见 BadmintonAnalysis/App/DemoData.swift）。里面的任务编号是这台 Mac 上的，换机器要改。

    python3 ios/scripts/make_demo_data.py /tmp/ba-demo [结果文件夹]

App 是独立使用的（录像和结果都在手机上），所以最后写成 DeviceJobs 的样子：jobs/jobs.json 和 jobs/<id>/results/。
手机上没有带轨迹和骨架的全程视频（只有剪出来的回合视频），这里也不放。
跑位页半场图的击球点和回位点要 spots.json（手机上分析时写的，Mac 的结果里没有）：用 make_demo_spots.py 给示例数据补一份。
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
json.dump({'available': True, 'approved': True, 'quota': {'reports': {'used': 2, 'limit': 10}, 'asks': {'used': 12, 'limit': 30}}},
          open(f'{OUT}/ai.json', 'w'))
# 超级管理员看到的（-demoLogin owner）：没有次数限制，带能选的模型
json.dump({'available': True, 'approved': True, 'quota': None, 'defaultModel': 'claude-sonnet-5-5', 'models': [
    {'id': 'claude-sonnet-5-5', 'label': 'Claude Sonnet 5.5', 'provider': 'Azure AI Foundry'},
    {'id': 'claude-opus-5-5', 'label': 'Claude Opus 5.5', 'provider': 'Azure AI Foundry'},
    {'id': 'gpt-6.1-sol', 'label': 'GPT-6.1 Sol', 'provider': 'Azure AI Foundry'},
    {'id': 'anthropic/claude-sonnet-5-5', 'label': 'Claude Sonnet 5.5', 'provider': 'Anthropic'},
    {'id': 'anthropic/claude-fable-5-2', 'label': 'Claude Fable 5.2', 'provider': 'Anthropic'},
]}, open(f'{OUT}/ai-owner.json', 'w'))
json.dump({'text': '先练挑球时的下蹲：膝盖再弯一些，重心低了，挑出去的球会更高更深。', 'quota': {'reports': {'used': 2, 'limit': 10}, 'asks': {'used': 13, 'limit': 30}}},
          open(f'{OUT}/answer.json', 'w'), ensure_ascii=False)

# ---- 写成手机上的样子：jobs/jobs.json（DeviceJobs.Job，日期是 2001 年起的秒数）和 jobs/<id>/results/ ----
import subprocess
STEPS = ['calibrate', 'background', 'frames', 'people', 'shuttle', 'strokes', 'points', 'technique', 'shots', 'pictures', 'video']
ref = lambda t: t - 978307200
jobs = []
for k, v in enumerate(videos):
    st = v['job']['status']
    d = f"{OUT}/jobs/{v['id']}"
    os.makedirs(d + '/results')
    stem = os.path.splitext(v['filename'])[0]
    for r in v['results']:
        if r['name'] in ('combined.mp4', 'skeleton.mp4'): continue   # 手机上不出这两个
        src = os.path.realpath(f"{OUT}/videos/{v['id']}/{r['name']}")
        dst = f"{d}/results/{stem}.{r['name']}"
        try: os.link(src, dst)          # 硬链接：大小是对的，不占空间
        except OSError: os.symlink(src, dst)
    t0 = v['meta']['lastModified'] / 1000
    job = {'id': v['id'], 'order': t0, 'filename': v['filename'], 'title': v['title'] or '', 'mode': v['options']['mode'], 'size': v['size'],
           'meta': v['meta'], 'source': 'source.mov', 'state': 'done', 'step': 'video', 'fraction': 1.0, 'detail': '',
           'steps': {s: 'done' for s in STEPS}, 'stepSeconds': dict(zip(STEPS, [9, 21, 1380, 6, 4, 9, 1, 3, 48, 12, 95])), 'stepDetail': {},
           'created': ref(t0 + 600), 'started': ref(t0 + 600), 'finished': ref(t0 + 600 + 1588), 'resultsVersion': 1}
    if v.get('playerNames'): job['names'] = v['playerNames']
    if st == 'processing':
        job.update(state='running', step='frames', fraction=0.38, etaSeconds=1440, detail='第 3 分钟 / 8 分钟', finished=None,
                   steps={s: ('done' if i < 2 else 'running' if i == 2 else 'pending') for i, s in enumerate(STEPS)},
                   stepSeconds={'calibrate': 9, 'background': 21}, stepDetail={'frames': '第 3 分钟 / 8 分钟，每秒 27 帧'})
    if st == 'failed':   # 自动标定没找到球场：停下来等人手动标
        job.update(state='paused', step='calibrate', fraction=0.0, needsCourt=True, finished=None,
                   note='自动标定没找到球场，请点「手动标定」，把球场的角点出来。', detail='找到的最好结果只对上 2 条边线，远端底线没找到。',
                   steps={s: 'pending' for s in STEPS}, stepSeconds={}, stepDetail={})
        frame = f"{OUT}/videos/v1/frame.jpg"
        if os.path.exists(frame): subprocess.run(['sips', '-s', 'format', 'png', os.path.realpath(frame), '--out', d + '/court.manual.png'], capture_output=True)
    jobs.append({k2: v2 for k2, v2 in job.items() if v2 is not None})
json.dump(jobs, open(f'{OUT}/jobs/jobs.json', 'w'), ensure_ascii=False, indent=1)
print(OUT, [(j['id'], j['state'], len(os.listdir(f"{OUT}/jobs/{j['id']}/results"))) for j in jobs])
