"""Processing node: pull uploaded recordings from the cloud, analyse them here, push the results back.

The cloud (cloud/ in this repo, deployed at ba.llmat.dev) only stores files and
job state. This node runs on the Mac that has the models: it polls for a queued
recording, downloads the original, tells the cloud to delete its copy, runs the
normal ``badminton`` commands as subprocesses and uploads what they produced.

Only the standard library is used for the network side, so the node starts
without the analysis dependencies being imported.
"""

from __future__ import annotations

import json
import os
import platform
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path

from . import node_status

DEFAULT_URL = "https://ba.llmat.dev"
CONFIG_PATH = Path.home() / ".config" / "badminton" / "node.json"
RESULT_SUFFIXES = {".png", ".json", ".mp4"}
SINGLE_PUT_LIMIT = 64 * 1024 * 1024   # larger results go up in parts
PART_SIZE = 16 * 1024 * 1024
DOWNLOAD_CHUNK = 4 * 1024 * 1024
WEB_HEIGHT = 1080                      # result videos are re-encoded for the phone
WEB_BITRATE = "6M"
WEB_IMAGE_BYTES = 1_500_000            # pictures larger than this (4K frames) are shrunk for the phone
WEB_IMAGE_WIDTH = 1920


class ApiError(RuntimeError):
    def __init__(self, status: int, message: str):
        super().__init__(f"HTTP {status}: {message}")
        self.status = status


class StopNow(BaseException):
    """The node was told to stop at once (SIGTERM). Not an Exception: a job must not report it as its own failure."""


class StepFailed(RuntimeError):
    """An analysis step failed; the message is shown to the user on the web page."""


class StepFailedWithFiles(StepFailed):
    def __init__(self, message: str, files: list[Path]):
        super().__init__(message)
        self.files = files


@dataclass
class Config:
    url: str
    token: str
    work_dir: Path
    name: str
    watch: tuple = ()   # directories whose background Python jobs are shown on the status page; default: this repository

    @classmethod
    def load(cls, url: str | None = None, work_dir: str | None = None, config: Path = CONFIG_PATH) -> "Config":
        saved = json.loads(config.read_text()) if config.exists() else {}
        token = os.environ.get("BA_ACCESS_TOKEN") or saved.get("token") or ""
        if not token:
            raise SystemExit(
                f"没有登录口令。把网站的口令写进 {config}：\n"
                f'  mkdir -p {config.parent} && echo \'{{"token": "你的口令"}}\' > {config} && chmod 600 {config}\n'
                "或者设置环境变量 BA_ACCESS_TOKEN。"
            )
        return cls(
            url=(url or saved.get("url") or DEFAULT_URL).rstrip("/"),
            token=token,
            work_dir=Path(work_dir or saved.get("work_dir") or Path.home() / "badminton_uploads").expanduser(),
            name=saved.get("name") or platform.node() or "node",
            watch=tuple(saved.get("watch") or ()),
        )


class Api:
    def __init__(self, cfg: Config):
        self.base = cfg.url + "/api/v1"
        self.token = cfg.token

    def request(self, method: str, path: str, body: bytes | None = None, headers: dict | None = None,
                timeout: float = 120):
        req = urllib.request.Request(self.base + path, data=body, method=method)
        req.add_header("authorization", "Bearer " + self.token)
        req.add_header("user-agent", "badminton-node")
        for k, v in (headers or {}).items():
            req.add_header(k, v)
        try:
            return urllib.request.urlopen(req, timeout=timeout)
        except urllib.error.HTTPError as e:
            text = e.read().decode("utf-8", "replace")
            try:
                text = json.loads(text).get("error", text)
            except ValueError:
                pass
            raise ApiError(e.code, text) from None

    def json(self, method: str, path: str, data: dict | None = None, timeout: float = 120) -> dict:
        body = json.dumps(data).encode() if data is not None else None
        headers = {"content-type": "application/json"} if data is not None else None
        with self.request(method, path, body, headers, timeout) as res:
            return json.loads(res.read() or b"{}")

    def retrying(self, fn, what: str, tries: int = 6):
        """Network hiccups are normal on a home connection: retry with backoff, give up on real errors."""
        for attempt in range(1, tries + 1):
            try:
                return fn()
            except ApiError as e:
                if e.status < 500 or attempt == tries:
                    raise
                err = e
            except (urllib.error.URLError, TimeoutError, ConnectionError, OSError) as e:
                if attempt == tries:
                    raise
                err = e
            wait = min(60, 2 ** attempt)
            print(f"  {what} 失败（{err}），{wait} 秒后重试")
            time.sleep(wait)

    # ---- originals ----

    def download(self, video: dict, dest: Path, on_bytes=None) -> None:
        size = video["size"]
        part = dest.with_name(dest.name + ".part")
        have = part.stat().st_size if part.exists() else 0
        if have > size:
            part.unlink()
            have = 0
        with open(part, "ab") as f:
            while have < size:
                def chunk(start=have):
                    with self.request("GET", f"/videos/{video['id']}/file",
                                      headers={"range": f"bytes={start}-{size - 1}"}, timeout=300) as res:
                        got = 0
                        while True:
                            block = res.read(DOWNLOAD_CHUNK)
                            if not block:
                                break
                            f.write(block)
                            got += len(block)
                            if on_bytes:
                                on_bytes(start + got, size)
                        return got
                try:
                    have += chunk()
                except (urllib.error.URLError, TimeoutError, ConnectionError, OSError) as e:
                    f.flush()
                    have = part.stat().st_size  # keep what arrived, continue from there
                    print(f"  下载中断（{e}），从 {have / 1e6:.0f} MB 继续")
                    time.sleep(5)
        if part.stat().st_size != size:
            raise StepFailed(f"下载的大小不对：{part.stat().st_size} / {size}")
        part.rename(dest)

    # ---- results ----

    def upload_result(self, video_id: str, path: Path, name: str) -> None:
        self.upload_file(f"/videos/{video_id}/results/{name}", path, name)

    def upload_file(self, base: str, path: Path, name: str) -> None:
        size = path.stat().st_size
        if size <= SINGLE_PUT_LIMIT:
            data = path.read_bytes()
            self.retrying(lambda: self.request("PUT", base, data, {"content-type": "application/octet-stream"},
                                               timeout=600).close(), f"上传 {name}")
            return
        upload_id = self.json("POST", base + "/multipart")["uploadId"]
        parts = []
        with open(path, "rb") as f:
            n = 0
            while True:
                data = f.read(PART_SIZE)
                if not data:
                    break
                n += 1

                def put(n=n, data=data):
                    with self.request("PUT", f"{base}/multipart?uploadId={urllib.request.quote(upload_id, safe='')}&part={n}",
                                      data, {"content-type": "application/octet-stream"}, timeout=600) as res:
                        return json.loads(res.read())

                parts.append(self.retrying(put, f"上传 {name} 第 {n} 片"))
        self.json("POST", f"{base}/multipart?uploadId={urllib.request.quote(upload_id, safe='')}", {"parts": parts})


# ---------- progress ----------

STEPS = [
    ("download", "下载原片"),
    ("sdr", "HDR 转 SDR"),
    ("calibrate", "标定球场"),
    ("skeleton", "骨架识别"),
    ("label", "球员编号"),
    ("stats", "跑动和站位统计"),
    ("shuttle", "羽毛球追踪"),
    ("technique", "击球类型和动作"),
    ("shots", "逐拍截图"),
    ("cut", "剪辑回合视频"),
    ("upload", "转码并上传结果"),
    ("review", "AI 报告"),
]
HISTORY_KEEP = 8


class History:
    """How long each step took on this machine before, per second of recording (download: per megabyte).

    Used only to estimate the time left; with no history a step simply has no estimate.
    """

    def __init__(self, path: Path | None):
        self.path = path
        try:
            self.data = json.loads(path.read_text()) if path and path.exists() else {}
        except (OSError, ValueError):
            self.data = {}

    def rate(self, key: str) -> float | None:
        values = sorted(self.data.get(key) or [])
        return values[len(values) // 2] if values else None

    def add(self, key: str, rate: float) -> None:
        self.data[key] = ((self.data.get(key) or []) + [round(rate, 4)])[-HISTORY_KEEP:]
        if self.path:
            try:
                self.path.write_text(json.dumps(self.data))
            except OSError:
                pass


class Progress:
    """The step list shown on the web page: what is done, what is running, how long it took, what is left."""

    def __init__(self, send, history: History, megabytes: float, clock=time.time):
        self.send = send              # send(stage_text, progress_dict)
        self.history = history
        self.megabytes = megabytes
        self.video_seconds: float | None = None
        self.clock = clock
        self.started = clock()
        self.steps = {k: {"key": k, "label": label, "status": "pending"} for k, label in STEPS}
        self.current: str | None = None
        self._sent = 0.0
        self._lock = threading.Lock()

    # -- step transitions --

    def start(self, key: str, detail: str = "") -> None:
        with self._lock:
            if self.current and self.current != key:
                self._finish(self.current, "done")
            step = self.steps[key]
            if step["status"] != "running":
                step.update(status="running", startedAt=self.clock(), detail=detail)
                step.pop("percent", None)
                step.pop("etaSeconds", None)
            self.current = key
        self.flush(force=True)

    def update(self, key: str, percent: float | None = None, detail: str | None = None,
               eta_seconds: float | None = None) -> None:
        with self._lock:
            step = self.steps[key]
            if percent is not None:
                step["percent"] = max(0, min(100, int(percent)))
            if detail is not None:
                step["detail"] = detail
            if eta_seconds is not None:
                step["etaSeconds"] = max(0, int(eta_seconds))
        self.flush()

    def done(self, key: str, detail: str | None = None) -> None:
        with self._lock:
            self._finish(key, "done", detail)
        self.flush(force=True)

    def skip(self, key: str, detail: str = "") -> None:
        with self._lock:
            self.steps[key].update(status="skipped", detail=detail)
            if self.current == key:
                self.current = None
        self.flush(force=True)

    def fail(self) -> None:
        with self._lock:
            if self.current:
                self._finish(self.current, "failed")

    def finish_current(self) -> None:
        with self._lock:
            if self.current:
                self._finish(self.current, "done")

    def _finish(self, key: str, status: str, detail: str | None = None) -> None:
        step = self.steps[key]
        if step["status"] != "running":
            if status == "done" and step["status"] == "pending":  # finished without a visible start
                step.update(status="done", seconds=0)
            return
        seconds = self.clock() - step["startedAt"]
        step.update(status=status, seconds=round(seconds, 1))
        step.pop("etaSeconds", None)
        if detail is not None:
            step["detail"] = detail
        if status == "done":
            step["percent"] = 100
            unit = self.megabytes if key == "download" else self.video_seconds
            if unit and seconds > 0.5:
                self.history.add(key, seconds / unit)
        if self.current == key:
            self.current = None

    # -- estimates --

    def _estimate(self, key: str) -> float | None:
        rate = self.history.rate(key)
        unit = self.megabytes if key == "download" else self.video_seconds
        return rate * unit if rate is not None and unit else None

    def to_json(self) -> dict:
        now = self.clock()
        steps, eta, known = [], 0.0, True
        for key, _ in STEPS:
            step = dict(self.steps[key])
            if step["status"] == "running":
                step["seconds"] = round(now - step["startedAt"], 1)
                left = step.get("etaSeconds")
                if left is None:
                    est = self._estimate(key)
                    if est is not None:
                        left = max(0.0, est - step["seconds"])
                        step["etaSeconds"] = int(left)
                if left is None:
                    known = False
                else:
                    eta += left
            elif step["status"] == "pending":
                est = self._estimate(key)
                if est is None:
                    known = False
                else:
                    step["estimateSeconds"] = int(est)
                    eta += est
            step.pop("startedAt", None)
            steps.append(step)
        return {
            "steps": steps,
            "elapsedSeconds": int(now - self.started),
            # the total is only given when every remaining step has an estimate
            "etaSeconds": int(eta) if known else None,
            "videoSeconds": round(self.video_seconds, 1) if self.video_seconds else None,
        }

    def stage_text(self) -> str:
        step = self.steps.get(self.current or "")
        if not step:
            return "处理中"
        return step["label"] + (f" {step['percent']}%" if "percent" in step else "")

    def flush(self, force: bool = False) -> None:
        now = self.clock()
        if not force and now - self._sent < 2:  # at most one request every couple of seconds
            return
        self._sent = now
        self.send(self.stage_text(), self.to_json())


# ---------- analysis ----------

_FRAMES = re.compile(r"(\d+)/(\d+) 帧")
_LEFT = re.compile(r"剩余约\s*([\d.]+) 分钟")


def run_step(args: list[str], log: list[str], on_line=None, on_frames=None) -> int:
    """Run one ``badminton`` command. Output lines go to ``log`` (for the error message) and ``on_line``;
    the frame counter that long steps print goes to ``on_frames(done, total, minutes_left)``."""
    cmd = [sys.executable, "-m", "badminton.cli", *args]
    print("  $ badminton " + " ".join(args))
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    try:
        return _follow(proc, log, on_line, on_frames)
    finally:
        if proc.poll() is None:  # the node is stopping in the middle of a step: the step must not outlive it
            proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()


def _follow(proc: subprocess.Popen, log: list[str], on_line, on_frames) -> int:
    buf = b""
    while True:
        block = proc.stdout.read1(4096)
        if not block:
            break
        buf += block
        *lines, buf = re.split(rb"[\r\n]", buf)
        for raw in lines:
            line = raw.decode("utf-8", "replace").strip()
            if not line:
                continue
            m = _FRAMES.search(line)
            if m and int(m.group(2)):
                left = _LEFT.search(line)
                if on_frames:
                    on_frames(int(m.group(1)), int(m.group(2)), float(left.group(1)) if left else None)
                continue
            log.append(line)
            del log[:-60]
            node_status.note("  | " + line)
            if on_line:
                on_line(line)
    return proc.wait()


def web_video(src: Path, dst: Path) -> Path:
    """Re-encode a result video so a phone plays it: H.264, at most 1080p, moov atom first."""
    if not shutil.which("ffmpeg"):
        return src
    encoders = [["-c:v", "libx264", "-preset", "veryfast", "-crf", "24"]]
    if sys.platform == "darwin":  # hardware encoder first; fall back when it is busy or missing
        encoders.insert(0, ["-c:v", "h264_videotoolbox", "-b:v", WEB_BITRATE])
    for encoder in encoders:
        done = subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", str(src),
             "-vf", f"scale=-2:'min({WEB_HEIGHT},ih)'", *encoder, "-pix_fmt", "yuv420p",
             "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart", str(dst)],
            capture_output=True, text=True)
        if done.returncode == 0:
            break
    return dst if done.returncode == 0 and dst.exists() and dst.stat().st_size else src


def cover_image(video: Path, dst: Path, seconds: float, width: int = 640) -> Path | None:
    """A small picture of the recording for the list on the web page."""
    if dst.exists():
        return dst
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        return None
    done = subprocess.run([ffmpeg, "-y", "-v", "error", "-ss", f"{max(0.0, seconds):.2f}", "-i", str(video), "-frames:v", "1",
                           "-vf", f"scale={width}:-2", "-q:v", "5", str(dst)], stdin=subprocess.DEVNULL)
    return dst if done.returncode == 0 and dst.exists() else None


def web_image(src: Path, dst: Path) -> Path:
    """A 4K frame saved as PNG is 8-9 MB; the phone gets a 1920-wide JPEG instead. Cards stay as they are."""
    if src.stat().st_size <= WEB_IMAGE_BYTES or not shutil.which("ffmpeg"):
        return src
    done = subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-i", str(src),
         "-vf", f"scale='min({WEB_IMAGE_WIDTH},iw)':-2", "-q:v", "3", str(dst)],
        capture_output=True, text=True)
    return dst if done.returncode == 0 and dst.exists() and dst.stat().st_size else src


CALIBRATION_FRACTIONS = (0.5, 0.25, 0.75, 0.1, 0.9)  # where in the recording to look for a clear view of the court
GOOD_CONFIDENCE = 85                                 # stop looking once a fit is this good (percent)
_CONFIDENCE = re.compile(r"置信度 (\d+)%")


def auto_calibrate_video(work: Path, court: Path, duration: float, progress: Progress, log: list[str], run=None) -> str:
    """Automatic court calibration, tried at several moments of the recording.

    Players stand on different lines at different times, so one frame can fail
    where another passes. Every attempt goes to its own file; the fit with the
    highest confidence becomes ``court`` (with its preview picture). Returns a
    one-line description of what was chosen.
    """
    run = run or run_step
    times = [1.0] + [round(duration * f, 1) for f in CALIBRATION_FRACTIONS if duration * f > 2.0]
    best: tuple[int, Path, float] | None = None
    reason = ""
    rejected: Path | None = None
    for i, t in enumerate(times, 1):
        note = f"；目前最好 {best[0]}%" if best else ""
        progress.update("calibrate", percent=(i - 1) * 100 // len(times),
                        detail=f"第 {i}/{len(times)} 次，用第 {t:g} 秒的画面{note}")
        attempt = court.with_name(f"{court.stem}.try{i}.json")
        lines: list[str] = []  # this attempt's own output (the shared log is trimmed as it grows)
        code = run(["calibrate", str(work), "--auto", "--time", str(t), "-o", str(attempt)], lines)
        log.extend(lines)
        if code == 0 and attempt.exists():
            m = next((m for m in map(_CONFIDENCE.search, lines) if m), None)
            confidence = int(m.group(1)) if m else 0
            if best is None or confidence > best[0]:
                best = (confidence, attempt, t)
            if confidence >= GOOD_CONFIDENCE:
                break
        else:
            reason = next((x for x in lines if x.startswith("自动标定失败")), reason)
            if attempt.with_suffix(".rejected.png").exists():
                rejected = attempt.with_suffix(".rejected.png")
    if best is None:
        raise StepFailedWithFiles(
            f"自动标定球场失败（试了录像里的 {len(times)} 个时刻）。{reason}\n"
            "请确认整片球场（四条边线和两条底线）都在画面里；或者在 Mac 上手动标定后，在网页上点“全部重跑”。",
            [rejected] if rejected else [])
    shutil.copyfile(best[1], court)
    if best[1].with_suffix(".png").exists():
        shutil.copyfile(best[1].with_suffix(".png"), court.with_suffix(".png"))
    chosen = f"采用第 {best[2]:g} 秒的画面，线条重合度 {best[0]}%"
    log.append("球场标定" + chosen)
    return chosen


# `badminton analyze` announces its stages with lines like "== 2/4 骨架 =="
_ANALYZE_STAGES = (("== 2/4", "skeleton"), ("== 3/4", "label"), ("== 4/4", "stats"), ("== 剪掉死球时间", "cut"))


SHUTTLE_VERSION = "7"  # raise when shuttle tracking changes, so recordings already on this Mac are tracked again
_SEEN = re.compile(r"(\d+) 帧有球（([\d.]+)%）")


def track_shuttle(work: Path, court: Path, out_dir: Path, progress: Progress, log: list[str], run=None,
                  region: Path | None = None) -> Path | None:
    """Shuttle track drawn on the skeleton video. Returns the combined video, or None when it could not be
    made: the shuttle model is the least reliable part, so a failure here does not fail the whole job."""
    run = run or run_step
    skeleton = out_dir / f"{work.stem}.skeleton.mp4"
    csv = out_dir / f"{work.stem}.shuttle.csv"
    combined = out_dir / f"{work.stem}.combined.mp4"
    if not skeleton.exists():
        progress.skip("shuttle", "没有骨架视频，画不了球的轨迹")
        return None
    stamp = out_dir / f"{work.stem}.shuttle.version"  # which tracking code made the files: a re-run after an update tracks again
    from .shuttle import tracknet_choice

    version = f"{SHUTTLE_VERSION}+{tracknet_choice()}"  # another TrackNet model: track again too
    fresh = stamp.exists() and stamp.read_text().strip() == version
    if fresh and combined.exists() and csv.exists() and combined.stat().st_mtime >= skeleton.stat().st_mtime:
        progress.skip("shuttle", "沿用上次的结果")
        return combined
    progress.start("shuttle", "逐帧找球")
    seen = ""

    def on_line(line: str) -> None:
        nonlocal seen
        m = _SEEN.search(line)
        if m:
            seen = f"{m.group(2)}% 的画面里找到了球"

    def on_frames(done: int, total: int, minutes_left: float | None) -> None:
        progress.update("shuttle", percent=done * 80 // total, detail=f"逐帧找球 {done}/{total} 帧")

    mark = len(log)
    args = ["shuttle", str(work), "--court", str(court), "-o", str(csv)]
    npz = out_dir / f"{work.stem}.skeleton.npz"
    if npz.exists():  # this court's players: a flight that never comes near their hands is another court's
        args += ["--skeleton", str(npz)]
    if region:
        args += ["--region", str(region)]
    ok = run(args, log, on_line, on_frames) == 0 and csv.exists()
    if ok:
        progress.update("shuttle", percent=80, detail="把球的轨迹画到骨架视频上")
        ok = run(["overlay", str(skeleton), "--shuttle", str(csv), "-o", str(combined)], log, None, None) == 0
    if not ok or not combined.exists():
        reason = log[-1] if len(log) > mark else "没有输出"
        print(f"  羽毛球追踪没有成功：{reason}")
        progress.skip("shuttle", f"这次没有成功，其它结果不受影响（{reason[:120]}）")
        return None
    stamp.write_text(version)
    progress.done("shuttle", seen or None)
    return combined


TECHNIQUE_VERSION = "3"  # raise when strokes / technique change, so recordings on this Mac are redone


def stroke_technique(work: Path, court: Path, out_dir: Path, singles: bool, progress: Progress, log: list[str],
                     run=None) -> Path | None:
    """Stroke types (`badminton strokes`) and then how each stroke was played compared with the pros
    (`badminton technique`). Needs the shuttle track and the BST weights; like the shuttle, a failure
    here only skips this step."""
    run = run or run_step
    npz, csv = out_dir / f"{work.stem}.skeleton.npz", out_dir / f"{work.stem}.shuttle.csv"
    strokes, technique = out_dir / f"{work.stem}.strokes.json", out_dir / f"{work.stem}.technique.json"
    if not npz.exists() or not csv.exists():
        progress.skip("technique", "没有骨架数据或羽毛球轨迹，找不到击球")
        return None
    from .strokes import DEFAULT_WEIGHTS

    if not DEFAULT_WEIGHTS.exists():
        progress.skip("technique", "这台 Mac 上没有击球类型模型（BST 权重，见 docs/stroke_types.md）")
        return None
    stamp = out_dir / f"{work.stem}.technique.version"
    newest_input = max(npz.stat().st_mtime, csv.stat().st_mtime)
    if (stamp.exists() and stamp.read_text().strip() == TECHNIQUE_VERSION and technique.exists()
            and technique.stat().st_mtime >= newest_input):
        progress.skip("technique", "沿用上次的结果")
        return technique
    common = ["--court", str(court), "--data", str(npz), "-o", str(out_dir)] + (["--singles"] if singles else [])
    progress.start("technique", "认每一拍的类型")
    mark = len(log)
    players = out_dir / f"{work.stem}.players.json"
    ok = run(["strokes", str(work), *common, "--shuttle", str(csv), "--no-video"]
             + (["--players", str(players)] if players.exists() else []), log, None, None) == 0 and strokes.exists()
    if ok:
        progress.update("technique", percent=60, detail="量每一拍的动作，和职业比")
        ok = run(["technique", str(work), *common, "--strokes", str(strokes), "--shuttle", str(csv)],
                 log, None, None) == 0 and technique.exists()
    if not ok:
        reason = log[-1] if len(log) > mark else "没有输出"
        print(f"  击球类型和动作没有成功：{reason}")
        progress.skip("technique", f"这次没有成功，其它结果不受影响（{reason[:120]}）")
        return None
    stamp.write_text(TECHNIQUE_VERSION)
    try:
        doc = json.loads(technique.read_text())
        n_ok = sum(1 for r in doc.get("strokes", []) if r.get("ok"))
        n_notes = sum(len(r.get("notes") or []) for r in doc.get("strokes", []))
        if n_ok:
            progress.done("technique", f"{n_ok} 拍算出了动作，{n_notes} 条提示")
        else:
            progress.done("technique", "近端没有类型有把握的击球，没有算动作")
    except (OSError, ValueError):
        progress.done("technique")
    return technique


def stroke_shots(work: Path, out_dir: Path, progress: Progress, shots_fn=None) -> list[Path]:
    """Pictures and short clips of the strokes that got a note (逐拍分析 on the page), cut from the
    video around each hit. A failure only leaves them out."""
    technique = out_dir / f"{work.stem}.technique.json"
    if not technique.exists():
        progress.skip("shots", "没有击球动作的结果")
        return []
    from . import stroke_shots as SS

    try:
        if not SS.picked(json.loads(technique.read_text())):
            SS.make_shots(work, technique, out_dir)  # clears pictures of an earlier run
            progress.skip("shots", "没有带提示的击球")
            return []
        progress.start("shots", "从视频里截出有提示的每一拍")
        files = (shots_fn or SS.make_shots)(work, technique, out_dir)
    except Exception as e:  # noqa: BLE001 - pictures are extra; never fail the job for them
        print(f"  逐拍截图没有成功：{e}")
        progress.skip("shots", f"这次没有成功，其它结果不受影响（{str(e)[:120]}）")
        return []
    progress.done("shots", f"{sum(1 for f in files if f.suffix == '.jpg')} 拍")
    return files


def rally_points(work: Path, court: Path, out_dir: Path, singles: bool, run=None) -> Path | None:
    """Who won each rally and each player's strokes and errors (`badminton points`), from the strokes
    the step before wrote. Quick, so it runs every time; a failure only leaves the file out."""
    npz, csv = out_dir / f"{work.stem}.skeleton.npz", out_dir / f"{work.stem}.shuttle.csv"
    strokes, points = out_dir / f"{work.stem}.strokes.json", out_dir / f"{work.stem}.points.json"
    if not (npz.exists() and csv.exists() and strokes.exists()):
        return None
    args = ["points", str(work), "--court", str(court), "--data", str(npz), "--shuttle", str(csv),
            "--strokes", str(strokes), "-o", str(out_dir)] + (["--singles"] if singles else [])
    players = out_dir / f"{work.stem}.players.json"
    if players.exists():
        args += ["--players", str(players)]
    mine: list[str] = []
    points.unlink(missing_ok=True)  # never upload one made from older strokes
    if (run or run_step)(args, mine, None, None) != 0 or not points.exists():
        print("  回合得失分没有成功：" + (mine[-1] if mine else "没有输出"))
        return None
    return points


def rally_stats(work: Path, court: Path, out_dir: Path, singles: bool, points: Path, region: Path | None = None, run=None) -> bool:
    """The movement and positioning statistics and cards again, over the rallies of points.json.
    The first `analyze` ran before any hit was found and could only guess the rallies from how the
    players move; a recording has one list of rallies, the points table's. The skeleton and the
    names are reused, so this is quick. A failure leaves the first statistics in place."""
    args = ["analyze", str(work), "--court", str(court), "-o", str(out_dir), "--no-cut", "--points", str(points)]
    if region:
        args += ["--region", str(region)]
    if singles:
        args.append("--singles")
    mine: list[str] = []
    if (run or run_step)(args, mine, None, None) != 0:
        print("  按得失分表的回合重算跑动统计没有成功：" + (mine[-1] if mine else "没有输出"))
        return False
    return True


def cut_rallies(work: Path, out_dir: Path, progress: Progress, run=None) -> None:
    """The rally videos (`badminton cut`). Cut after rally_points, so that they hold the rallies of
    the points table, numbered the same; without a points.json the cut falls back to movement.json.
    A cut that fails does not fail the job."""
    import shutil

    if not shutil.which("ffmpeg"):
        progress.skip("cut", "没有装 ffmpeg")
        return
    for name in ("rallies", "longest"):  # never upload ones cut from an older list of rallies
        (out_dir / f"{work.stem}.{name}.mp4").unlink(missing_ok=True)
    progress.start("cut")
    mine: list[str] = []
    if (run or run_step)(["cut", str(work), "-o", str(out_dir)], mine, None, None) != 0:
        progress.skip("cut", mine[-1] if mine else "没有剪成")
        return
    progress.done("cut")


def review_inputs(work: Path, court: Path, out_dir: Path, log: list[str], run=None) -> bool:
    """Write <stem>.review.request.json: the statistics as text plus the prompt. No model is called here;
    the web site asks the model with its own key once the file is uploaded."""
    movement = out_dir / f"{work.stem}.movement.json"
    if not movement.exists():
        return False
    args = ["review", str(movement)]
    positioning = out_dir / f"{work.stem}.positioning.json"
    if positioning.exists():
        args.append(str(positioning))
    args += ["--court", str(court), "-o", str(out_dir)]
    csv = out_dir / f"{work.stem}.shuttle.csv"
    if csv.exists():
        args += ["--shuttle", str(csv), "--video", str(work)]
    technique = out_dir / f"{work.stem}.technique.json"
    if technique.exists():
        args += ["--technique", str(technique)]
    points = out_dir / f"{work.stem}.points.json"
    if points.exists():
        args += ["--points", str(points)]
    mine: list[str] = []  # its chatter (how to paste the prompt) is of no use in the job's error log
    if (run or run_step)(args, mine, None, None) != 0:
        print("  生成 AI 报告的统计摘要失败：" + (mine[-1] if mine else ""))
        return False
    coach_report(movement, out_dir, run)
    return True


def coach_report(movement: Path, out_dir: Path, run=None) -> bool:
    """Write <stem>.findings.json and <stem>.coach.json: each player's short report, which the web site
    has a model reword. When it fails no old coach.json stays, and the site writes the report the old way."""
    stem = movement.name.removesuffix(".movement.json")
    findings, coach = out_dir / f"{stem}.findings.json", out_dir / f"{stem}.coach.json"
    mine: list[str] = []
    ok = ((run or run_step)(["findings", str(movement), "--quiet", "-o", str(out_dir)], mine, None, None) == 0
          and (run or run_step)(["coach-report", str(findings), "-o", str(out_dir)], mine, None, None) == 0)
    if not ok:
        print("  生成教练报告失败：" + (mine[-1] if mine else ""))
        coach.unlink(missing_ok=True)
    return ok


def ask_for_review(api: "Api", vid: str, progress: Progress, names: set[str]) -> None:
    """Have the web site write the AI report. Never fails the job: the results are already up."""
    if "review.request.json" not in names:
        progress.skip("review", "这次没有生成统计摘要")
        return
    progress.start("review", "把统计数字交给大模型写点评（不发视频）")
    try:
        api.json("POST", f"/videos/{vid}/review", {}, timeout=600)
    except ApiError as e:
        progress.skip("review", str(e).split(": ", 1)[-1][:200])
        return
    except Exception as e:
        progress.skip("review", f"没连上网站：{type(e).__name__}")
        return
    progress.done("review")


def use_region(raw, out_dir: Path, stem: str) -> Path | None:
    """The analysis region drawn on the web page (options["region"]) as <stem>.region.json in out_dir.
    When it differs from the one the results in out_dir were made with, those results are thrown away
    (skeleton, shuttle, strokes...: all of them depend on it); the player names are kept."""
    from .region import Region

    region = Region.from_dict(raw)
    path = out_dir / f"{stem}.region.json"
    text = json.dumps(region.to_dict()) if region else ""
    before = path.read_text() if path.exists() else ""
    if text != before and out_dir.exists():
        print("  分析区域改了，这个视频的结果全部重新算")
        for p in out_dir.iterdir():
            if p.is_file() and p.name != f"{stem}.players.json":
                p.unlink()
    if region is None:
        return None
    out_dir.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    return path


def forget_results(out_dir: Path, stem: str) -> None:
    """「全部重跑」 (options["fresh"]): throw away everything the models made for this recording, so
    nothing is reused. The court calibration (next to the video), names and analysis region stay."""
    if not out_dir.exists():
        return
    keep = {f"{stem}.players.json", f"{stem}.region.json"}
    gone = [p for p in out_dir.iterdir() if p.is_file() and p.name not in keep]
    for p in gone:
        p.unlink()
    print(f"  全部重跑：丢掉之前的 {len(gone)} 个结果文件，从模型开始")


def use_player_names(options: dict, out_dir: Path, stem: str) -> bool:
    """The names given on the web page (options["player_names"], {"1": "小王"}) as <stem>.players.json,
    which every later step reads. None = never named on the web: the file is left as it is.
    Returns True when names were given (analyze then skips its numbered player picture)."""
    raw = options.get("player_names")
    if not isinstance(raw, dict):
        return False
    names = {str(k): str(v).strip() for k, v in raw.items() if str(k).isdigit() and str(v).strip()}
    out_dir.mkdir(parents=True, exist_ok=True)
    text = json.dumps(dict(sorted(names.items(), key=lambda kv: int(kv[0]))), ensure_ascii=False, indent=2)
    (out_dir / f"{stem}.players.json").write_text(text)
    return True


def draw_player_names(work: Path, court: Path, out_dir: Path, singles: bool, log: list[str], run=None) -> Path | None:
    """<stem>.players.png, the picture of who is which number (`badminton label` without --names only draws)."""
    npz, players = out_dir / f"{work.stem}.skeleton.npz", out_dir / f"{work.stem}.players.json"
    if not npz.exists():
        return None
    args = ["label", str(work), "--court", str(court), "--data", str(npz), "--players", str(players)]
    if singles:
        args.append("--singles")
    png = players.with_suffix(".png")
    if (run or run_step)(args, log, None, None) != 0 or not png.exists():
        print("  重画球员编号图失败：" + (log[-1] if log else ""))
        return None
    return png


def analyse(video: Path, out_dir: Path, options: dict, progress: Progress, log: list[str]) -> list[Path]:
    """The normal one-click pipeline, without anything that needs a person at the keyboard."""
    from .video import probe  # needs OpenCV; imported late so the node itself starts without it

    info = probe(video)
    if info.frames and info.fps:
        progress.video_seconds = info.frames / info.fps
    work = video
    if info.is_hdr:
        work = video.with_name(video.stem + "_sdr.mp4")
        if work.exists():
            progress.skip("sdr", "沿用上次转好的")
        else:
            progress.start("sdr", "iPhone 的 HDR 颜色转成普通颜色")
            if run_step(["sdr", str(video), str(work)], log) != 0:
                raise StepFailed("HDR 转 SDR 失败")
            progress.done("sdr")
    else:
        progress.skip("sdr", "不是 HDR，不需要")
    court = work.with_suffix(".court.json")
    extra: list[Path] = []
    if court.exists():
        progress.skip("calibrate", "沿用已有的标定")
    else:
        progress.start("calibrate")
        chosen = auto_calibrate_video(work, court, progress.video_seconds or 0.0, progress, log)
        progress.done("calibrate", chosen)
    if court.with_suffix(".png").exists():
        extra.append(court.with_suffix(".png"))
    if options.get("fresh"):
        forget_results(out_dir, work.stem)
    region = use_region(options.get("region"), out_dir, work.stem)
    named = use_player_names(options, out_dir, work.stem)
    # the rally videos are cut further down, once points.json says where the rallies are
    args = ["analyze", str(work), "--court", str(court), "-o", str(out_dir), "--no-cut"]
    if region:
        args += ["--region", str(region)]
    if options.get("mode") != "doubles":
        args.append("--singles")
    if options.get("names") and not named:
        args += ["--names", str(options["names"])]

    def on_line(line: str) -> None:
        for prefix, key in _ANALYZE_STAGES:
            if line.startswith(prefix):
                if "沿用" in line:
                    progress.finish_current()
                    progress.skip(key, "沿用上次的结果")
                else:
                    progress.start(key)

    def on_frames(done: int, total: int, minutes_left: float | None) -> None:
        if progress.current == "skeleton":
            progress.update("skeleton", percent=done * 100 // total, detail=f"{done}/{total} 帧",
                            eta_seconds=minutes_left * 60 if minutes_left is not None else None)

    code = run_step(args, log, on_line, on_frames)
    if code != 0:
        raise StepFailed("分析失败")
    progress.finish_current()
    for key in ("skeleton", "label", "stats"):  # anything analyze did not announce
        if progress.steps[key]["status"] == "pending":
            progress.skip(key, "这次没有运行")
    if named and not (out_dir / f"{work.stem}.players.png").exists():  # analyze skipped it: names file was there
        draw_player_names(work, court, out_dir, options.get("mode") != "doubles", log)
    combined = track_shuttle(work, court, out_dir, progress, log, region=region)
    stroke_technique(work, court, out_dir, options.get("mode") != "doubles", progress, log)
    shots = stroke_shots(work, out_dir, progress)
    points = rally_points(work, court, out_dir, options.get("mode") != "doubles")
    if points:
        rally_stats(work, court, out_dir, options.get("mode") != "doubles", points, region)
    cut_rallies(work, out_dir, progress)
    review_inputs(work, court, out_dir, log)
    files = sorted(p for p in out_dir.iterdir() if p.is_file() and p.suffix.lower() in RESULT_SUFFIXES)
    if combined:  # the combined video is the skeleton video plus the shuttle: no need to send both
        files = [p for p in files if p.name != f"{work.stem}.skeleton.mp4"]
    else:
        files = [p for p in files if p.name != f"{work.stem}.combined.mp4"]
    return extra + files + shots


CARD_RESULTS = ("movement.*.png", "positioning.*.png", "movement.json", "positioning.json", "report.json",
                "review.*.json", "findings.json", "coach.json")


def refresh_cards(video: Path, out_dir: Path, options: dict, progress: Progress, log: list[str], run=None,
                  shots_fn=None) -> list[Path]:
    """Only draw the movement and positioning cards again (options["only"] == "cards": the web page's
    「重跑后处理」, for after the program changed how they are drawn, or new player names). Everything slow is reused from the
    earlier run on this Mac, no video is cut or sent; returns the few small files to put over the old ones."""
    sdr = video.with_name(video.stem + "_sdr.mp4")
    work = sdr if sdr.exists() else video
    court = work.with_suffix(".court.json")
    if not court.exists() or not (out_dir / f"{work.stem}.skeleton.npz").exists():
        raise StepFailed("这台 Mac 上没有这段录像之前的骨架数据，重跑后处理做不了，请用「全部重跑」")
    for key in ("sdr", "calibrate", "skeleton", "label"):
        progress.skip(key, "沿用上次的结果")
    progress.start("stats")
    use_player_names(options, out_dir, work.stem)
    args = ["analyze", str(work), "--court", str(court), "-o", str(out_dir), "--no-cut"]
    points = out_dir / f"{work.stem}.points.json"
    if points.exists():  # the rallies stay the points table's
        args += ["--points", str(points)]
    if options.get("mode") != "doubles":
        args.append("--singles")
    if (run or run_step)(args, log, None, None) != 0:
        raise StepFailed("重新生成卡片失败")
    progress.done("stats")
    for key in ("cut", "shuttle"):
        progress.skip(key, "重跑后处理，沿用模型结果")
    extra = technique_boxes(work, court, out_dir, options.get("mode") != "doubles", progress, log, run)
    shots = stroke_shots(work, out_dir, progress, shots_fn)
    review_inputs(work, court, out_dir, log, run)  # the statistics the AI report reads follow the new numbers
    return sorted({p for pattern in CARD_RESULTS for p in out_dir.glob(f"{work.stem}.{pattern}")} | set(extra)) + shots


def technique_boxes(work: Path, court: Path, out_dir: Path, singles: bool, progress: Progress, log: list[str],
                    run=None) -> list[Path]:
    """For 「重跑后处理」: a technique.json from before the pictures needs the players' boxes, so run
    `badminton technique` again (quick: the strokes are kept). Returns the new technique.json to upload."""
    from .stroke_shots import needs_boxes

    technique, strokes = out_dir / f"{work.stem}.technique.json", out_dir / f"{work.stem}.strokes.json"
    npz, csv = out_dir / f"{work.stem}.skeleton.npz", out_dir / f"{work.stem}.shuttle.csv"
    try:
        stale = technique.exists() and needs_boxes(json.loads(technique.read_text()))
    except (OSError, ValueError):
        stale = False
    if not (stale and strokes.exists() and npz.exists()):
        progress.skip("technique", "重跑后处理，沿用模型结果")
        return []
    progress.start("technique", "补上每拍球员的位置，好截图")
    args = ["technique", str(work), "--court", str(court), "--data", str(npz), "-o", str(out_dir),
            "--strokes", str(strokes)] + (["--shuttle", str(csv)] if csv.exists() else []) + (["--singles"] if singles else [])
    if (run or run_step)(args, log, None, None) != 0 or not technique.exists():
        progress.skip("technique", "没有成功，截图跳过")
        return []
    progress.done("technique")
    return [technique]


def result_name(path: Path, stem: str) -> str:
    """Names on the web are the same for every recording: strip the recording's own file stem."""
    name = path.name
    for prefix in (stem + "_sdr.", stem + "."):
        if name.startswith(prefix):
            name = name[len(prefix):]
            break
    name = re.sub(r"^court\.try\d+\.", "court.", name)  # calibration attempts: one name on the web
    return re.sub(r"[^A-Za-z0-9._-]", "_", name)[:120]


# ---------- shuttle labelling on the phone ----------
# The page asks for frames to label ("annotate" task): the node packs the rallies the model is
# least sure about (`badminton annotate-pack`) and uploads them. Labels made on the page come
# back with the "labels" task and are written next to the recording as <video>.labels.csv.

TASKS = ("process", "annotate", "labels", "strokes", "stroke-labels", "rally-labels")


def local_recording(cfg: Config, video: dict) -> tuple[Path, Path]:
    """(job dir, the video the analysis ran on): the SDR copy of an HDR recording, else the original."""
    job_dir = cfg.work_dir / video["id"]
    safe = re.sub(r"[^A-Za-z0-9._-]", "_", video["filename"]) or "video.mov"
    local = job_dir / safe
    sdr = local.with_name(local.stem + "_sdr.mp4")
    return job_dir, sdr if sdr.exists() else local


def find_rallies(job_dir: Path, work: Path, options: dict) -> Path | None:
    first = "analysis-doubles" if options.get("mode") == "doubles" else "analysis"
    for d in (first, "analysis", "analysis-doubles"):
        p = job_dir / d / f"{work.stem}.movement.json"
        if p.exists():
            return p
    return None


def pack_annotation(work: Path, out_dir: Path, court: Path | None, movement: Path | None, fresh: bool,
                    on_frames, log: list[str]) -> int:
    args = ["annotate-pack", str(work), "-o", str(out_dir)]
    if court:
        args += ["--court", str(court)]
    if movement:
        args += ["--rallies", str(movement)]
    if fresh:
        args.append("--fresh")
    return run_step(args, log, None, on_frames)


def prepare_annotation(api: Api, cfg: Config, video: dict, pack_fn=None) -> None:
    vid = video["id"]
    annot = video.get("annot") or {}
    stop = threading.Event()
    stage = {"text": "开始"}

    def send(status: str, **extra) -> None:
        node_status.local_update(stage=stage["text"])
        api.json("POST", f"/videos/{vid}/annot/job", {"status": status, "stage": stage["text"], **extra})

    def heartbeat() -> None:
        while not stop.wait(20):
            try:
                send("preparing")
            except Exception as e:
                print(f"  汇报进度失败：{e}")

    threading.Thread(target=heartbeat, daemon=True).start()
    log: list[str] = []
    try:
        job_dir, work = local_recording(cfg, video)
        if not work.exists():
            raise StepFailed("这台 Mac 上找不到这段录像的原片，没法切图")
        court = work.with_suffix(".court.json")
        out_dir = job_dir / "annotate"
        last = {"t": 0.0}

        def on_frames(done: int, total: int, minutes_left: float | None) -> None:
            if time.time() - last["t"] < 5:
                return
            last["t"] = time.time()
            stage["text"] = f"逐帧找球 {done * 100 // max(total, 1)}%" + (f"，还要约 {minutes_left:.0f} 分钟" if minutes_left else "")
            try:
                send("preparing")
            except Exception:
                pass

        stage["text"] = "找球、挑回合、切图"
        send("preparing")
        code = (pack_fn or pack_annotation)(work, out_dir, court if court.exists() else None,
                                            find_rallies(job_dir, work, video.get("options") or {}),
                                            bool((annot.get("options") or {}).get("fresh")), on_frames, log)
        state_file = out_dir / "state.json"
        if code != 0 or not state_file.exists():
            raise StepFailed("切图失败")
        state = json.loads(state_file.read_text())
        packs = [out_dir / r[k] for r in state["rallies"] for k in ("pack", "hd_pack") if r.get(k)]
        total = sum(p.stat().st_size for p in packs)
        sent = 0
        for p in packs:  # the frames first, state.json last: the page only sees a complete set
            stage["text"] = f"上传图片 {sent / 1e6:.0f} / {total / 1e6:.0f} MB"
            send("preparing")
            api.upload_file(f"/videos/{vid}/annot/files/{p.name}", p, p.name)
            sent += p.stat().st_size
        api.upload_file(f"/videos/{vid}/annot/files/state.json", state_file, "state.json")
        stop.set()
        stage["text"] = f"{len(state['rallies'])} 个回合，{sum(len(r['offsets']) for r in state['rallies'])} 帧"
        api.retrying(lambda: send("ready"), "汇报完成")
        print("  标注材料已上传：" + stage["text"])
    except Exception as e:
        stop.set()
        detail = str(e) if isinstance(e, StepFailed) else f"{type(e).__name__}: {e}"
        print(f"  失败：{detail}")
        for line in log[-12:]:  # the step's own output, so node.log says why
            print("    " + line)
        try:
            send("failed", error=(detail + "\n\n" + "\n".join(log[-12:])).strip())
        except Exception as e2:
            print(f"  汇报失败状态时出错：{e2}")
    finally:
        stop.set()


def sync_labels(api: Api, cfg: Config, video: dict) -> None:
    """Write the labels made on the page into <video>.labels.csv on this Mac."""
    vid = video["id"]
    try:
        data = api.json("GET", f"/videos/{vid}/labels")
        job_dir, work = local_recording(cfg, video)
        state_file = job_dir / "annotate" / "state.json"
        if not state_file.exists() or not work.exists():
            print(f"  {video['filename']}：这台 Mac 上没有标注材料，标注先留在网站上")
        else:
            from .annotate_pack import write_labels_from_cloud  # needs numpy: imported late

            done = write_labels_from_cloud(work, json.loads(state_file.read_text()), data.get("labels") or {})
            print(f"{time.strftime('%H:%M:%S')} 标注已同步到 {done['csv']}（共 {done['frames']} 帧，这次变了 {done['changed']} 帧）")
        api.json("POST", f"/videos/{vid}/labels/synced", {"changedAt": data.get("changedAt")})
    except Exception as e:
        print(f"  同步标注失败：{e}")


# ---------- stroke types on the phone ----------
# "strokes": `badminton annotate-strokes` cuts a short clip of every hit (the model's type as a
# start) and uploads it; "stroke-labels": what was labelled on the page is written next to the
# recording as <video>.strokes.labels.csv (frame,player_id,type,tags,note,contact_frame).


def pack_strokes(work: Path, out_dir: Path, court: Path, analysis_dir: Path | None, singles: bool,
                 on_frames, log: list[str]) -> int:
    args = ["annotate-strokes", str(work), "-o", str(out_dir), "--court", str(court)]
    if analysis_dir:
        args += ["--analysis-dir", str(analysis_dir)]
    if singles:
        args.append("--singles")
    return run_step(args, log, None, on_frames)


def prepare_strokes(api: Api, cfg: Config, video: dict, strokes_fn=None) -> None:
    vid = video["id"]
    stop = threading.Event()
    stage = {"text": "开始"}

    def send(status: str, **extra) -> None:
        node_status.local_update(stage=stage["text"])
        api.json("POST", f"/videos/{vid}/strokes/job", {"status": status, "stage": stage["text"], **extra})

    def heartbeat() -> None:
        while not stop.wait(20):
            try:
                send("preparing")
            except Exception as e:
                print(f"  汇报进度失败：{e}")

    threading.Thread(target=heartbeat, daemon=True).start()
    log: list[str] = []
    try:
        job_dir, work = local_recording(cfg, video)
        if not work.exists():
            raise StepFailed("这台 Mac 上找不到这段录像的原片，没法切视频")
        court = work.with_suffix(".court.json")
        if not court.exists():
            raise StepFailed("这段录像还没有球场标定，先在网站上处理一遍")
        options = video.get("options") or {}
        movement = find_rallies(job_dir, work, options)
        last = {"t": 0.0}

        def on_frames(done: int, total: int, minutes_left: float | None) -> None:
            if time.time() - last["t"] < 5:
                return
            last["t"] = time.time()
            stage["text"] = f"切每一拍的小视频 {done * 100 // max(total, 1)}%"
            try:
                send("preparing")
            except Exception:
                pass

        stage["text"] = "识别击球类型、切小视频"
        send("preparing")
        out_dir = job_dir / "strokes"
        analysis_dir = movement.parent if movement else next(
            (d for d in (job_dir / "analysis", job_dir / "analysis-doubles") if d.is_dir()), None)
        code = (strokes_fn or pack_strokes)(work, out_dir, court, analysis_dir,
                                            options.get("mode") != "doubles", on_frames, log)
        state_file, clip = out_dir / "strokes.state.json", out_dir / "strokes.mp4"
        if code != 0 or not state_file.exists() or not clip.exists():
            raise StepFailed("准备击球类型标注失败")
        state = json.loads(state_file.read_text())
        stage["text"] = f"上传小视频 {clip.stat().st_size / 1e6:.0f} MB"
        send("preparing")
        api.upload_file(f"/videos/{vid}/strokes/files/strokes.mp4", clip, "strokes.mp4")
        api.upload_file(f"/videos/{vid}/strokes/files/strokes.state.json", state_file, "strokes.state.json")
        stop.set()
        n_review = sum(1 for r in state["strokes"] if r.get("needs_review"))
        stage["text"] = f"{len(state['strokes'])} 拍，其中 {n_review} 拍模型没把握"
        api.retrying(lambda: send("ready"), "汇报完成")
        print("  击球类型标注材料已上传：" + stage["text"])
    except Exception as e:
        stop.set()
        detail = str(e) if isinstance(e, StepFailed) else f"{type(e).__name__}: {e}"
        print(f"  失败：{detail}")
        for line in log[-12:]:  # the step's own output, so node.log says why
            print("    " + line)
        try:
            send("failed", error=(detail + "\n\n" + "\n".join(log[-12:])).strip())
        except Exception as e2:
            print(f"  汇报失败状态时出错：{e2}")
    finally:
        stop.set()


def sync_stroke_labels(api: Api, cfg: Config, video: dict) -> None:
    vid = video["id"]
    try:
        data = api.json("GET", f"/videos/{vid}/stroke-labels")
        job_dir, work = local_recording(cfg, video)
        if not job_dir.exists():
            print(f"  {video['filename']}：这台 Mac 上没有这段录像，击球类型标注先留在网站上")
        else:
            from .stroke_pack import write_labels_csv

            out = work.with_name(work.stem + ".strokes.labels.csv")
            n = write_labels_csv(out, data.get("labels") or {})
            print(f"{time.strftime('%H:%M:%S')} 击球类型标注已同步到 {out}（{n} 拍）")
        api.json("POST", f"/videos/{vid}/stroke-labels/synced", {"changedAt": data.get("changedAt")})
    except Exception as e:
        print(f"  同步击球类型标注失败：{e}")


# ---------- who won each rally, set on the result page ----------
# "rally-labels": the winners a person clicked in 「回合和得失分」 are written next to the recording as
# <video>.points.labels.csv (frame,winner,note); points.json and the AI report's summary are made again
# with them and uploaded, so the page and the next report use them.

RALLY_LABEL_UPLOADS = ("points.json", "review.request.json", "review.summary.json", "findings.json", "coach.json")


def write_rally_labels_csv(path: Path, labels: dict) -> int:
    import csv

    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["frame", "winner", "note"])
        for frame in sorted(labels, key=int):
            lab = labels[frame]
            w.writerow([int(frame), lab["winner"], lab.get("note", "")])
    return len(labels)


def sync_rally_labels(api: Api, cfg: Config, video: dict, run=None) -> None:
    vid = video["id"]
    try:
        data = api.json("GET", f"/videos/{vid}/rally-labels")
        job_dir, work = local_recording(cfg, video)
        out_dir = next((d for d in (job_dir / "analysis", job_dir / "analysis-doubles")
                        if (d / f"{work.stem}.strokes.json").exists()), None)
        court = work.with_suffix(".court.json")
        if out_dir is None or not court.exists():
            print(f"  {video['filename']}：这台 Mac 上没有这段录像的击球结果，回合胜负先留在网站上")
        else:
            labels_csv = work.with_suffix(".points.labels.csv")
            n = write_rally_labels_csv(labels_csv, data.get("labels") or {})
            singles = (video.get("options") or {}).get("mode") != "doubles"
            log: list[str] = []
            points = rally_points(work, court, out_dir, singles, run=run)
            if points is None:
                raise StepFailed("重算回合得失分失败")
            review_inputs(work, court, out_dir, log, run=run)
            for name in RALLY_LABEL_UPLOADS:
                f = out_dir / f"{work.stem}.{name}"
                if f.exists():
                    api.upload_result(vid, f, name)
            print(f"{time.strftime('%H:%M:%S')} 回合胜负已同步到 {labels_csv}（{n} 个），得失分已重算并上传")
        api.json("POST", f"/videos/{vid}/rally-labels/synced", {"changedAt": data.get("changedAt")})
    except Exception as e:
        print(f"  同步回合胜负失败：{e}")


# ---------- the loop ----------

def process(api: Api, cfg: Config, video: dict, analyse_fn=analyse) -> None:
    vid = video["id"]
    job_dir = cfg.work_dir / vid
    job_dir.mkdir(parents=True, exist_ok=True)
    safe = re.sub(r"[^A-Za-z0-9._-]", "_", video["filename"]) or "video.mov"
    local = job_dir / safe
    stop = threading.Event()

    def send(stage: str, data: dict) -> None:
        node_status.local_update(stage=stage, progress=data)  # the dashboard on this Mac reads it from a file
        try:
            api.json("POST", f"/videos/{vid}/job", {"status": "processing", "stage": stage, "progress": data})
        except Exception as e:  # a missed progress report is not worth failing the job for
            print(f"  汇报进度失败：{e}")

    megabytes = video["size"] / 1e6
    progress = Progress(send, History(cfg.work_dir / "timings.json"), megabytes)

    def heartbeat() -> None:  # keeps the lease alive and the clock on the web page moving
        while not stop.wait(20):
            progress.flush(force=True)

    threading.Thread(target=heartbeat, daemon=True).start()
    log: list[str] = []
    try:
        if local.exists():
            progress.skip("download", "原片已经在这台 Mac 上")
        else:
            if video.get("originalDeleted"):
                raise StepFailed("云端的原片已经删除，这台 Mac 上也找不到，请重新上传")
            progress.start("download", f"0 / {megabytes:.0f} MB")
            print(f"  下载 {video['filename']}（{megabytes:.0f} MB）")
            t0 = time.time()

            def on_bytes(have: int, size: int) -> None:
                speed = have / max(time.time() - t0, 0.5)
                progress.update("download", percent=have * 100 // size,
                                detail=f"{have / 1e6:.0f} / {size / 1e6:.0f} MB，{speed * 8 / 1e6:.0f} Mbps",
                                eta_seconds=(size - have) / speed if speed > 0 else None)

            api.download(video, local, on_bytes)
            progress.done("download", f"{megabytes:.0f} MB")
        if not video.get("originalDeleted"):
            api.retrying(lambda: api.json("POST", f"/videos/{vid}/original/release"), "删除云端原片")
            print("  云端原片已删除，本地保留在 " + str(local))
        # one folder per mode: the skeleton data of a singles run (one player per side) is no use for doubles
        options = dict(video.get("options") or {})
        if isinstance(video.get("playerNames"), dict):  # names given on the result page
            options["player_names"] = video["playerNames"]
        out_dir = job_dir / ("analysis-doubles" if options.get("mode") == "doubles" else "analysis")
        cards_only = options.get("only") == "cards"
        try:
            files = (refresh_cards if cards_only else analyse_fn)(local, out_dir, options, progress, log)
        except StepFailedWithFiles as e:
            (job_dir / "web").mkdir(exist_ok=True)
            for f in e.files:
                name = result_name(f, local.stem)
                small = web_image(f, job_dir / "web" / (name[:-4] + ".jpg"))
                api.upload_result(vid, small, name[:-4] + small.suffix.lower())
            raise
        web_dir = job_dir / "web"
        web_dir.mkdir(exist_ok=True)
        progress.start("upload")
        for i, f in enumerate(files, 1):
            name = result_name(f, local.stem)
            progress.update("upload", percent=(i - 1) * 100 // len(files), detail=f"第 {i}/{len(files)} 个：{name}")
            if f.suffix.lower() == ".mp4" and not name.startswith("shot."):  # stroke clips are small H.264 already
                f = web_video(f, web_dir / name)
            elif f.suffix.lower() == ".png":
                f = web_image(f, web_dir / (name[:-4] + ".jpg"))
                name = name[:-4] + f.suffix.lower()
            print(f"  上传 {name}（{f.stat().st_size / 1e6:.1f} MB）")
            api.upload_result(vid, f, name)
        shown = local.with_name(local.stem + "_sdr.mp4") if local.with_name(local.stem + "_sdr.mp4").exists() else local
        cover = None if cards_only else cover_image(shown, web_dir / "cover.jpg", (progress.video_seconds or 0) * 0.1)
        if cover:
            api.upload_result(vid, cover, "cover.jpg")
        frame = None if cards_only else cover_image(shown, web_dir / "frame.jpg", (progress.video_seconds or 0) * 0.1, width=1280)
        if frame:  # the picture the analysis region is drawn on
            api.upload_result(vid, frame, "frame.jpg")
        progress.done("upload", f"{len(files)} 个文件")
        if cards_only:  # the report on the site stays; asking again would cost tokens for the same words
            progress.skip("review", "重跑后处理，AI 报告不动")
        else:
            ask_for_review(api, vid, progress, {result_name(f, local.stem) for f in files})
        stop.set()
        api.retrying(lambda: api.json("POST", f"/videos/{vid}/job",
                                      {"status": "done", "stage": "完成", "progress": progress.to_json()}), "汇报完成")
        print("  完成")
    except Exception as e:
        stop.set()
        stage = progress.stage_text()
        progress.fail()
        detail = str(e) if isinstance(e, StepFailed) else f"{type(e).__name__}: {e}"
        tail = "\n".join(log[-12:])
        print(f"  失败：{detail}")
        try:
            api.json("POST", f"/videos/{vid}/job", {"status": "failed", "stage": stage, "progress": progress.to_json(),
                                                    "error": (detail + "\n\n" + tail).strip()})
        except Exception as e2:
            print(f"  汇报失败状态时出错：{e2}")
    finally:
        stop.set()


def run(cfg: Config, once: bool = False, interval: float = 15.0, analyse_fn=analyse, pack_fn=None,
        strokes_fn=None) -> int:
    api = Api(cfg)
    try:
        api.json("GET", "/me")
    except ApiError as e:
        raise SystemExit("口令不对，连不上 " + cfg.url if e.status == 401 else f"连不上 {cfg.url}：{e}") from None
    cfg.work_dir.mkdir(parents=True, exist_ok=True)
    try:  # when the output goes to a log file, write each line at once instead of in 8 KB blocks
        sys.stdout.reconfigure(line_buffering=True)
    except (AttributeError, ValueError):
        pass
    plain_stdout = sys.stdout
    sys.stdout = node_status.Tee(plain_stdout)  # the status page shows the last lines the node printed
    print(f"处理节点 {cfg.name} 已连接 {cfg.url}，原片和结果放在 {cfg.work_dir}。Ctrl+C 退出。")
    restore = _stop_on_sigterm()
    stop_after_path(cfg).unlink(missing_ok=True)  # a request left over from the last run does not stop this one
    status = node_status.Reporter(lambda data: api.json("POST", "/node/status", {"node": cfg.name, "status": data}, timeout=30),
                                  cfg.name, cfg.work_dir, [Path(w) for w in cfg.watch] or None)
    if not once:  # a single pass (tests, a manual run) has nothing to keep reporting
        status.start(node_status.INTERVAL)
    try:
        return _loop(api, cfg, status, once, interval, analyse_fn, pack_fn, strokes_fn)
    except (StopNow, KeyboardInterrupt):
        print(f"{time.strftime('%H:%M:%S')} 收到停止信号，处理节点退出")
        return 0
    finally:
        status.stop()
        node_status.local_update(stopped=True, job=None, stage="", progress=None)
        node_status.local_stop()
        restore()
        sys.stdout = plain_stdout


def stop_after_path(cfg: Config) -> Path:
    """When this file exists the node exits before taking another job (the dashboard's 「做完这个再停」)."""
    return cfg.work_dir / "stop_after_job"


def _stop_on_sigterm():
    """SIGTERM (launchd stopping the service, the dashboard's 「立即停」) raises StopNow in the main thread,
    wherever it is. Returns a function that puts the old handler back."""
    import signal

    if threading.current_thread() is not threading.main_thread():
        return lambda: None

    def handler(signum, frame):
        signal.signal(signal.SIGTERM, signal.SIG_IGN)  # once is enough: the clean-up must not be interrupted again
        raise StopNow()

    old = signal.signal(signal.SIGTERM, handler)
    return lambda: signal.signal(signal.SIGTERM, old)


RELEASE = {"process": "/videos/{id}/job", "annotate": "/videos/{id}/annot/job", "strokes": "/videos/{id}/strokes/job"}


def release(api: Api, task: str, video: dict) -> None:
    """Hand an interrupted job back to the queue, so the next start takes it again without waiting for the lease."""
    path = RELEASE.get(task)
    if not path:
        return
    try:
        api.json("POST", path.format(id=video["id"]), {"status": "queued", "stage": "处理程序停止了，重新排队"}, timeout=20)
        print(f"  已把 {video.get('filename', video['id'])} 退回队列，下次启动会重新做")
    except Exception as e:  # an older cloud does not know "queued": the lease runs out in ten minutes anyway
        print(f"  退回队列失败（租约到期后会自动重新排队）：{e}")


def _loop(api: Api, cfg: Config, status: "node_status.Reporter", once: bool, interval: float, analyse_fn, pack_fn,
          strokes_fn) -> int:
    while True:
        if stop_after_path(cfg).exists():
            stop_after_path(cfg).unlink(missing_ok=True)
            print(f"{time.strftime('%H:%M:%S')} 手上的事做完了，按要求停止")
            return 0
        try:
            got = api.json("POST", "/node/claim", {"node": cfg.name, "tasks": list(TASKS)})
        except (ApiError, urllib.error.URLError, TimeoutError, ConnectionError, OSError) as e:
            print(f"查询任务失败：{e}")
            got = {}
        video, task = got.get("video"), got.get("task") or "process"
        if video:
            status.set_job(task, video)
        try:
            if video and task == "labels":  # cheap and frequent: no hurry, wait as usual afterwards
                sync_labels(api, cfg, video)
            elif video and task == "stroke-labels":
                sync_stroke_labels(api, cfg, video)
            elif video and task == "rally-labels":
                sync_rally_labels(api, cfg, video)
            elif video:
                if task == "annotate":
                    print(f"{time.strftime('%H:%M:%S')} 准备标注材料 {video['filename']}（{video['id']}）")
                    prepare_annotation(api, cfg, video, pack_fn)
                elif task == "strokes":
                    print(f"{time.strftime('%H:%M:%S')} 准备击球类型标注 {video['filename']}（{video['id']}）")
                    prepare_strokes(api, cfg, video, strokes_fn)
                else:
                    print(f"{time.strftime('%H:%M:%S')} 开始处理 {video['filename']}（{video['id']}）")
                    process(api, cfg, video, analyse_fn)
                continue
        except (StopNow, KeyboardInterrupt):
            if video:
                print(f"  停止：{video.get('filename', '')} 做到一半被打断")
                release(api, task, video)
            raise
        finally:
            status.set_job(None)
        if once:
            return 0
        time.sleep(interval)
