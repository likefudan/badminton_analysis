"""Publish the Android app's model set to ba.llmat.dev (R2), next to the iPhone's, without touching it.

Before a new analysis the Android app reads its current version from
  GET /api/v1/models/android/manifest   (R2 models/android/manifest.json; the iPhone's /models/manifest is separate)
and downloads every file it names from /api/v1/models/files/<version>/<path> (Range, sha256).

  python3 scripts/android/make_model_set.py --models android/models --trees <dir> --out ~/ba-android-models
  python3 scripts/android/publish_android_models.py --from ~/ba-android-models [--dry-run]

Files go up first, then <version>/manifest.json, then PUT /models/android/manifest makes it the current version
(the Worker checks every file is there); files already up with the right size are skipped, so a version published
before can be made current again by running this once more. Uses the node key (~/.config/badminton/node.json or BA_ACCESS_TOKEN),
like scripts/publish_app_models.py, and never prints it.
"""
import argparse
import hashlib
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path


def token() -> str:
    t = os.environ.get("BA_ACCESS_TOKEN")
    if t:
        return t
    cfg = Path.home() / ".config" / "badminton" / "node.json"
    if cfg.exists() and (t := json.loads(cfg.read_text()).get("token")):
        return t
    raise SystemExit(f"没有节点钥匙：写在 {cfg} 的 token 里，或者设置 BA_ACCESS_TOKEN")


def call(base, method, path, tok=None, body=None, headers=None, timeout=600):
    req = urllib.request.Request(base + path, data=body, method=method)
    if tok:
        req.add_header("authorization", "Bearer " + tok)
    req.add_header("user-agent", "badminton-publish-android-models")
    for k, v in (headers or {}).items():
        req.add_header(k, v)
    return urllib.request.urlopen(req, timeout=timeout)


def has(base, version, path, size) -> bool:
    try:
        with call(base, "GET", f"/models/files/{version}/{path}", headers={"range": "bytes=0-0"}, timeout=60) as r:
            total = (r.headers.get("content-range") or "").rpartition("/")[2]
            return (total or r.headers.get("content-length")) == str(size)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return False
        raise


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--from", dest="src", type=Path, required=True)
    ap.add_argument("--url", default="https://ba.llmat.dev")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()
    base = a.url.rstrip("/") + "/api/v1"
    m = json.loads((a.src / "manifest.json").read_text())
    version = m["version"]
    if not version.startswith("android-"):
        raise SystemExit("安卓模型的版本要以 android- 开头，免得和 iPhone 的混在一起")
    for f in m["files"]:
        p = a.src / f["path"]
        if p.stat().st_size != f["size"] or hashlib.sha256(p.read_bytes()).hexdigest() != f["sha256"]:
            raise SystemExit(f"{f['path']} 和清单对不上")
    print(f"{version}: {len(m['files'])} 个文件，{sum(f['size'] for f in m['files']) / 1e6:.1f} MB")
    if a.dry_run:
        return 0
    tok = token()
    for f in m["files"]:
        if has(base, version, f["path"], f["size"]):
            print("已有", f["path"])
            continue
        body = (a.src / f["path"]).read_bytes()
        with call(base, "PUT", f"/models/files/{version}/{f['path']}", tok, body,
                  {"content-type": "application/octet-stream", "content-length": str(len(body))}) as r:
            print("传好", f["path"], r.status)
    body = (a.src / "manifest.json").read_bytes()
    with call(base, "PUT", f"/models/files/{version}/manifest.json", tok, body,
              {"content-type": "application/octet-stream", "content-length": str(len(body))}) as r:
        print("清单", r.status, f"{base}/models/files/{version}/manifest.json")
    body = json.dumps({"version": version, "files": m["files"], "note": m.get("note") or "安卓分析模型"}).encode()
    with call(base, "PUT", "/models/android/manifest", tok, body, {"content-type": "application/json"}) as r:
        print("当前版本", r.status, r.read().decode(), f"{base}/models/android/manifest")
    return 0


if __name__ == "__main__":
    sys.exit(main())
