#!/bin/bash
# Copy the Core ML models the Mac pipeline already converted (~/.cache/badminton)
# into the app, so Xcode bundles them. Run on the Mac after `badminton analyze`
# has run once with the coremlnative device, then build in Xcode.
# Copies the default "balanced" models (YOLOX-m, RTMPose-m), the "lightweight"
# ones (YOLOX-tiny, RTMPose-s) for comparison, and TrackNet (the fine-tuned
# tracknet-ft-v1 when present) + InpaintNet, and BST for stroke types
# (scripts/export_bst_coreml.py makes it). Not the w8a8 or "performance" ones.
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
[ "$n" -gt 0 ] || { echo "no models found in $cache" >&2; exit 1; }
