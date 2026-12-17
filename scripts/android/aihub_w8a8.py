# w8a8 (int8 weights + activations) for the chips/runtimes where w8a16 did not run: 7 Gen 4 QNN, and TFLite everywhere
import sys, json
from pathlib import Path
sys.path.insert(0, '/Users/kel/codebase/ba-android/scripts/android')
import aihub_profile as ap
import qai_hub as hub
hub.set_verbose(False)
video = Path('/Users/kel/codebase/ba-app-test/clip.mov')
devs = ap.resolve_devices(hub, ["8eg5", "7g4"])
jobs = []
for name in ["tracknet", "yolox", "rtmpose_b4"]:
    inp, shape = ap.INPUTS[name]
    model = hub.upload_model(str(ap.MODELS_DIR / f"{name}.onnx"), name=f"ba-{name}")
    pre = hub.submit_compile_job(model, device=devs["8eg5"], input_specs={inp: (shape, "float32")},
                                 options="--target_runtime onnx", name=f"ba-{name}-onnx")
    q = hub.submit_quantize_job(pre.get_target_model(), calibration_data=ap.calibration(video, name),
                                weights_dtype=hub.QuantizeDtype.INT8, activations_dtype=hub.QuantizeDtype.INT8,
                                name=f"ba-{name}-w8a8").get_target_model()
    for chip, dev in devs.items():
        for v, opts in (("qnn_w8a8", "--target_runtime qnn_dlc"), ("tflite_w8a8", "--target_runtime tflite")):
            cj = hub.submit_compile_job(q, device=dev, options=opts, name=f"ba-{name}-{v}")
            jobs.append((name, v, chip, cj))
            print("submitted", name, v, chip, cj.url, flush=True)
for name, v, chip, cj in jobs:
    st = cj.wait()
    if st.success:
        hub.submit_profile_job(cj.get_target_model(), device=devs[chip], name=f"ba-{name}-{v}")
    else:
        print("compile failed", name, v, chip, st.message, flush=True)
print("all profile jobs submitted")
