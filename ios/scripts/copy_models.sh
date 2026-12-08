#!/bin/bash
# Copy the Core ML models the Mac pipeline already converted (~/.cache/badminton)
# into the app, so Xcode bundles them. Run on the Mac after `badminton analyze`
# has run once with the coremlnative device, then build in Xcode.
# Copies the default "balanced" models (YOLOX-m, RTMPose-m), the "lightweight"
# ones (YOLOX-tiny, RTMPose-s) for comparison, and TrackNet (the fine-tuned
# tracknet-ft-v1 when present) + InpaintNet, and BST for stroke types
# (scripts/export_bst_coreml.py makes it). Not the w8a8 or "performance" ones.
# Also the two tree models of `badminton hits` that were trained on FineBadminton-20K
# (Apache-2.0, NOTICE): hit_side_model_fb.json and hit_classifier_fb.json, bundled as
# hit_side_model.json / hit_classifier.json. Never the default hit_side_model.json /
# hit_classifier.json of the cache (DShuttleNet / BFMD: not for commercial use) and no
# physics model.
set -euo pipefail
cache="${BADMINTON_CACHE:-$HOME/.cache/badminton}"
dst="$(cd "$(dirname "$0")/.." && pwd)/BadmintonAnalysis/Models"
mkdir -p "$dst"
n=0
copy() {
  local p=$1 name
  name=$(basename "$p")
  rsync -a --delete "$p/" "$dst/$name/"
  echo "copied $name ($(du -sh "$p" | cut -f1))"
  n=$((n + 1))
}
while IFS= read -r -d '' p; do
  case "$(basename "$p")" in
    yolox_m_*det_fp16*|yolox_tiny_*det_fp16*|rtmpose-m_*pose_fp16_b*|rtmpose-s_*pose_fp16_b*|tracknetv3_inpaintnet_fp16_*|bst_cg_ap_jnb_bone_fp32*) copy "$p" ;;
  esac
done < <(find "$cache" -maxdepth 1 -type d -name '*.mlpackage' -print0)
tn=$(ls -d "$cache"/tracknet-ft-v1/tracknetv3_tracknet_fp16_*.mlpackage "$cache"/tracknetv3_tracknet_fp16_*.mlpackage 2>/dev/null | head -1 || true)
[ -n "$tn" ] && copy "$tn"
for m in hit_side_model hit_classifier; do
  if [ -f "$cache/${m}_fb.json" ]; then
    cp "$cache/${m}_fb.json" "$dst/$m.json"
    echo "copied ${m}_fb.json as $m.json ($(du -sh "$cache/${m}_fb.json" | cut -f1))"
  else
    rm -f "$dst/$m.json"
    echo "no ${m}_fb.json in $cache: the app runs without it"
  fi
done
[ "$n" -gt 0 ] || { echo "no models found in $cache" >&2; exit 1; }
