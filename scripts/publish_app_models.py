"""Publish the iPhone app's analysis models to ba.llmat.dev (R2), as a new version.

The app ships without models; before its first on-device analysis it downloads the
version named by GET /api/v1/models/manifest (ios/BadmintonAnalysis/Analysis/ModelStore.swift),
checks every file's sha256 and compiles the Core ML packages on the phone.

Only models whose terms allow commercial use (NOTICE, "Models shipped in the iPhone app"):

  * YOLOX-m person detector trained on COCO only (Megvii's yolox_m, Apache-2.0), converted to
    yolox_m_coco_det_fp16*.mlpackage with the same inputs/outputs as the rtmlib one; never the
    Human-Art one (non-commercial data)
  * RTMPose-m (batches 1, 2, 4), as coreml_native.py converted them
  * TrackNet (the fine-tuned tracknet-ft-v1 when present), not InpaintNet (the phone does not need it)
  * BST-CG-AP (scripts/export_bst_coreml.py)
  * hit_side_model_fb.json / hit_classifier_fb.json (FineBadminton-20K), published as
    hit_side_model.json / hit_classifier.json. Never the cache's default hit_side_model.json /
    hit_classifier.json (DShuttleNet / BFMD) and no physics model.

Usage (on the Mac, after `badminton analyze` ran once with the coremlnative device):

    python scripts/publish_app_models.py --dry-run          # list what would go up
    python scripts/publish_app_models.py --out ~/ba-models  # stage a folder (Simulator / BA Dev: -modelsDir ~/ba-models)
    python scripts/model_release.py record ~/ba-models --note "..."   # checks + models/releases/<version>.json
    git add models/releases && git commit ...               # the record goes into the repository first
    python scripts/publish_app_models.py --from ~/ba-models # upload files and record, then make it the current version

Every published version has a release record (scripts/model_release.py): it is uploaded with the files
(PUT /models/releases/<version>) and shown on the website's 「模型管理」 page. --record-only VERSION
uploads the record of a version published before records existed.

Uses the node key (~/.config/badminton/node.json or BA_ACCESS_TOKEN), like `badminton node`.
Files already uploaded for this version are skipped, so a cut-off run can simply be started again.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

CACHE = Path(os.environ.get("BADMINTON_CACHE", Path.home() / ".cache" / "badminton"))
MAX_FILE = 95 * 1024 * 1024  # the Worker's limit for one PUT (cloud/src/models.ts)


RTMPOSE_ONNX = Path.home() / ".cache/rtmlib/hub/checkpoints/rtmpose-m_simcc-body7_pt-body7_420e-256x192-e48f03d0_20230504.onnx"


def pick(cache: Path) -> dict[str, Path]:
    """name in the app -> file or .mlpackage folder in the cache.

    The detector and pose packages are the exact ones the current conversion code makes (coreml_native's
    cache names hash the ONNX and its graph rewrites), converted now if missing, so that older
    conversions lying in the cache are never picked by mistake."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
    from badminton import coreml_native as cn

    out: dict[str, Path] = {}
    # only the COCO-trained YOLOX-m (Megvii, Apache-2.0): the rtmlib one is trained on Human-Art (non-commercial)
    coco = cache / "yolox_m_coco.onnx"
    if not coco.exists():
        raise SystemExit(f"没有 {coco}（运行 scripts/export_yolox_coco_coreml.py）")
    det = cn._cache_path(str(coco), "det_fp16")
    if not det.is_dir():
        raise SystemExit(f"没有 {det.name}：用现在的代码重新运行 scripts/export_yolox_coco_coreml.py")
    out[det.name] = det
    if not RTMPOSE_ONNX.exists():
        raise SystemExit(f"没有 {RTMPOSE_ONNX}（先在 Mac 上跑一次 badminton analyze，rtmlib 会下载它）")
    for b in (1, 2, 4):
        pose = cn._cache_path(str(RTMPOSE_ONNX), f"pose_fp16_b{b}")
        if not pose.is_dir():
            print(f"转换 RTMPose-m（{b} 人一批）：{pose.name}", file=sys.stderr)
            cn.load(str(RTMPOSE_ONNX), f"pose_fp16_b{b}", (256, 192), b, ["simcc_x", "simcc_y"])
        out[pose.name] = pose
    tn = sorted((cache / "tracknet-ft-v1").glob("tracknetv3_tracknet_fp16_*.mlpackage")) or sorted(cache.glob("tracknetv3_tracknet_fp16_*.mlpackage"))
    if not tn:
        raise SystemExit("没有 TrackNet 的 Core ML 模型")
    out[tn[0].name] = tn[0]
    bst = cache / "bst_cg_ap_jnb_bone_fp32.mlpackage"
    if not bst.is_dir():
        raise SystemExit(f"没有 {bst.name}（运行 scripts/export_bst_coreml.py）")
    out[bst.name] = bst
    for m in ("hit_side_model", "hit_classifier"):
        f = cache / f"{m}_fb.json"
        if f.is_file():
            out[f"{m}.json"] = f
        else:
            print(f"没有 {f.name}：App 不用它也能跑（那一步跳过）", file=sys.stderr)
    return out


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def files_of(models: dict[str, Path]) -> list[tuple[str, Path]]:
    """(path in the manifest, file on disk), sorted."""
    out = []
    for name, src in models.items():
        if src.is_dir():
            for f in sorted(src.rglob("*")):
                if f.is_file() and not f.name.startswith("."):
                    out.append((f"{name}/{f.relative_to(src).as_posix()}", f))
        else:
            out.append((name, src))
    return sorted(out)


def manifest_for(files: list[tuple[str, Path]], note: str) -> dict:
    entries = []
    for path, f in files:
        size = f.stat().st_size
        if size > MAX_FILE:
            raise SystemExit(f"{path} 有 {size / 2**20:.0f} MB，超过一个文件 95 MB 的上限")
        entries.append({"path": path, "size": size, "sha256": sha256(f)})
    digest = hashlib.sha256(json.dumps(entries, sort_keys=True).encode()).hexdigest()[:8]
    m = {"version": time.strftime("%Y%m%d") + "-" + digest, "files": entries}
    if note:
        m["note"] = note
    return m


class Api:
    def __init__(self, url: str, token: str):
        self.base = url.rstrip("/") + "/api/v1"
        self.token = token

    def call(self, method: str, path: str, body: bytes | None = None, headers: dict | None = None, timeout: float = 600):
        req = urllib.request.Request(self.base + path, data=body, method=method)
        req.add_header("authorization", "Bearer " + self.token)
        req.add_header("user-agent", "badminton-publish-models")
        for k, v in (headers or {}).items():
            req.add_header(k, v)
        return urllib.request.urlopen(req, timeout=timeout)

    def has(self, version: str, path: str, size: int) -> bool:
        """The file is already up with this size (a Range request reads the total size)."""
        try:
            with self.call("GET", f"/models/files/{version}/{path}", headers={"range": "bytes=0-0"}, timeout=60) as r:
                total = (r.headers.get("content-range") or "").rpartition("/")[2]
                return (total or r.headers.get("content-length")) == str(size)
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return False
            raise


def token() -> str:
    t = os.environ.get("BA_ACCESS_TOKEN")
    if t:
        return t
    cfg = Path.home() / ".config" / "badminton" / "node.json"
    if cfg.exists():
        t = json.loads(cfg.read_text()).get("token")
        if t:
            return t
    raise SystemExit(f"没有节点钥匙：写在 {cfg} 的 token 里，或者设置 BA_ACCESS_TOKEN")


def committed_record(version: str, staged: Path) -> dict:
    """The release record of `version`: models/releases/<version>.json, committed and unchanged, and the
    same as the staged folder's release.json (so what was checked is what goes up)."""
    root = Path(__file__).resolve().parents[1]
    rel = f"models/releases/{version}.json"
    p = root / rel
    if not p.exists():
        raise SystemExit(f"没有 {rel}：先运行 scripts/model_release.py record {staged} --note ...")
    tracked = subprocess.run(["git", "-C", str(root), "ls-files", "--error-unmatch", rel], capture_output=True)
    dirty = subprocess.run(["git", "-C", str(root), "status", "--porcelain", "--", rel], capture_output=True, text=True).stdout.strip()
    if tracked.returncode or dirty:
        raise SystemExit(f"{rel} 还没提交（或有改动）：发布记录要先进仓库")
    staged_rec = staged / "release.json"
    if staged_rec.exists() and json.loads(staged_rec.read_text()) != json.loads(p.read_text()):
        raise SystemExit(f"{staged_rec} 和 {rel} 不一样")
    rec = json.loads(p.read_text())
    if not rec.get("note", "").strip():
        raise SystemExit(f"{rel} 没有说明（note）")
    return rec


def put_record(api: "Api", rec: dict) -> None:
    body = json.dumps(rec, ensure_ascii=False).encode()
    try:
        with api.call("PUT", f"/models/releases/{rec['version']}", body=body, headers={"content-type": "application/json"}) as r:
            print("发布记录：", r.read().decode())
    except urllib.error.HTTPError as e:
        raise SystemExit(f"传发布记录失败：{e.code} {e.read().decode(errors='replace')}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--cache", type=Path, default=CACHE)
    ap.add_argument("--url", default="https://ba.llmat.dev")
    ap.add_argument("--note", default="", help="写进清单的说明（比如换了哪个模型）")
    ap.add_argument("--dry-run", action="store_true", help="只列出要传的文件")
    ap.add_argument("--out", type=Path, help="只把文件和 manifest.json 放进这个文件夹（模拟器用 -modelsDir），不上传")
    ap.add_argument("--from", dest="staged", type=Path,
                    help="发布 --out 放好、model_release.py record 记录过、记录已提交的文件夹")
    ap.add_argument("--record-only", metavar="VERSION", help="只上传一个已发布版本的发布记录（补记录用）")
    a = ap.parse_args()

    if a.record_only:
        rec = committed_record(a.record_only, Path("/nonexistent"))
        put_record(Api(a.url, token()), rec)
        return
    if a.staged:
        staged = a.staged.expanduser()
        m = json.loads((staged / "manifest.json").read_text())
        files = [(f["path"], staged / f["path"]) for f in m["files"]]
        for path, f in files:
            if f.stat().st_size != next(x["size"] for x in m["files"] if x["path"] == path):
                raise SystemExit(f"{path} 的大小和 manifest.json 对不上")
        rec = committed_record(m["version"], staged)
        m["note"] = rec["note"]
    else:
        models = pick(a.cache.expanduser())
        files = files_of(models)
        m = manifest_for(files, a.note)
        for name, src in models.items():
            print(f"  {name}  <-  {src}")
    total = sum(f["size"] for f in m["files"])
    print(f"版本 {m['version']}：{len(files)} 个文件，共 {total / 2**20:.1f} MB")
    if a.dry_run:
        return
    if a.out:
        out = a.out.expanduser()
        if out.exists():
            shutil.rmtree(out)
        for path, f in files:
            dst = out / path
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(f, dst)
        (out / "manifest.json").write_text(json.dumps(m, indent=1))
        print(f"放好了：{out}")
        print(f"下一步：python scripts/model_release.py record {out} --note ...，提交记录，再 --from {out} 发布")
        return
    if not a.staged:
        raise SystemExit("发布要先有发布记录：--out 放好文件，scripts/model_release.py record 写记录并提交，再用 --from 发布")

    api = Api(a.url, token())
    for k, (path, f) in enumerate(files, 1):
        size = f.stat().st_size
        if api.has(m["version"], path, size):
            print(f"[{k}/{len(files)}] 已经有了 {path}")
            continue
        print(f"[{k}/{len(files)}] 上传 {path}（{size / 2**20:.1f} MB）", flush=True)
        for attempt in range(4):
            try:
                with api.call("PUT", f"/models/files/{m['version']}/{path}", body=f.read_bytes(),
                              headers={"content-type": "application/octet-stream"}):
                    break
            except (urllib.error.URLError, TimeoutError) as e:
                if isinstance(e, urllib.error.HTTPError) and e.code < 500:
                    raise SystemExit(f"传不上去：{e.code} {e.read().decode(errors='replace')}")
                if attempt == 3:
                    raise
                print(f"  出错（{e}），{2 ** attempt * 5} 秒后再试", flush=True)
                time.sleep(2 ** attempt * 5)
    put_record(api, rec)
    body = json.dumps(m).encode()
    try:
        with api.call("PUT", "/models/manifest", body=body, headers={"content-type": "application/json"}) as r:
            print("发布了：", r.read().decode())
    except urllib.error.HTTPError as e:
        raise SystemExit(f"发布清单失败：{e.code} {e.read().decode(errors='replace')}")


if __name__ == "__main__":
    main()
