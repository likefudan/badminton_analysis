#!/bin/bash
# Copy the Core ML models the Mac pipeline already converted (~/.cache/badminton)
# into the app, so Xcode bundles them. Run on the Mac after `badminton analyze`
# has run once with the coremlnative device, then build in Xcode.
set -euo pipefail
cache="${BADMINTON_CACHE:-$HOME/.cache/badminton}"
dst="$(cd "$(dirname "$0")/.." && pwd)/BadmintonAnalysis/Models"
mkdir -p "$dst"
n=0
while IFS= read -r -d '' p; do
  name=$(basename "$p")
  case "$name" in
    *det_fp16*|*pose_fp16_b*|tracknetv3_tracknet_fp16_*|tracknetv3_inpaintnet_fp16_*) ;;
    *) continue ;;
  esac
  rsync -a --delete "$p/" "$dst/$name/"
  echo "copied $name ($(du -sh "$p" | cut -f1))"
  n=$((n + 1))
done < <(find "$cache" -maxdepth 3 -type d -name '*.mlpackage' -print0)
[ "$n" -gt 0 ] || { echo "no models found in $cache" >&2; exit 1; }
