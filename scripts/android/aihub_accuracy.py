# w8a16 / float QNN outputs on S26 vs PyTorch fp32, on the real frames convert_models.py uses
import sys, json, numpy as np
sys.path.insert(0, '/Users/kel/codebase/ba-android/scripts/android')
import convert_models as cm
import qai_hub as hub
import torch
hub.set_verbose(False)
dev = [d for d in hub.get_devices() if d.name == "Samsung Galaxy S26"][0]
video = __import__('pathlib').Path('/Users/kel/codebase/ba-app-test/clip.mov')
JOBS = {"tracknet": {"qnn_float": "jgojkwox5", "qnn_w8a16": "jpejex815"},
        "yolox": {"qnn_float": "j56kemd0g", "qnn_w8a16": "jpvj0m9jp"},
        "rtmpose_b4": {"qnn_float": "jprz8d005", "qnn_w8a16": "jp0n39j95"}}
tn = cm.tracknet_module()
win = cm.tracknet_inputs(video, tn)
frames = cm.read_frames(video, 600, 3, 300)
det_in = [np.ascontiguousarray(cm.letterbox(f).transpose(2, 0, 1)[None].astype(np.float32)) for f in frames]
det = cm.onnx_module(cm.YOLOX_ONNX, 1, __import__('pathlib').Path('/tmp/y.onnx'))
pose = cm.onnx_module(cm.RTMPOSE_ONNX, 4, __import__('pathlib').Path('/tmp/p.onnx'))
with torch.no_grad():
    det_ref = [[o.numpy() for o in det(torch.from_numpy(x))] for x in det_in]
crops = []
for f, (b, s) in zip(frames, det_ref):
    r = min(640 / f.shape[0], 640 / f.shape[1])
    crops.append(cm.pose_crops(f, b[0][np.argsort(-s[0, :, 0])[:4]] / r))
with torch.no_grad():
    ref = {"tracknet": [[tn(torch.from_numpy(win)).numpy()]], "yolox": det_ref,
           "rtmpose_b4": [[o.numpy() for o in pose(torch.from_numpy(c))] for c in crops]}
ins = {"tracknet": [win], "yolox": det_in, "rtmpose_b4": crops}
out = {}
for m, vs in JOBS.items():
    for v, jid in vs.items():
        tm = hub.get_job(jid).get_target_model()
        try:
            ij = hub.submit_inference_job(tm, device=dev, inputs={"input": ins[m]}, name=f"ba-acc-{m}-{v}", profile=False)
            data = ij.download_output_data()
            got = [[np.asarray(data[k][i], np.float32) for k in data] for i in range(len(ins[m]))]
            got = [cm.match_outputs(r, g) for r, g in zip(ref[m], got)]
            out[f"{m}/{v}"] = {"diff": [cm.diffs(r, g) for r, g in zip(ref[m], got)],
                               "task": [cm.task_metrics(m, r, g) for r, g in zip(ref[m], got)]}
        except Exception as e:
            out[f"{m}/{v}"] = {"error": f"{type(e).__name__}: {e}"[:500]}
        print(m, v, json.dumps(out[f"{m}/{v}"])[:600], flush=True)
json.dump(out, open('/Users/kel/codebase/ba-android/android/aihub_accuracy.json', 'w'), indent=1)
