"""The processing node against a small in-process stand-in for the cloud API (no network, no models)."""

import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pytest

from badminton import node


class FakeCloud:
    """Just enough of cloud/src/index.ts for the node: one queued recording, results kept in memory."""

    def __init__(self, original: bytes, options=None, drop_first_download=False):
        self.original = original
        self.video = {"id": "11111111-2222-3333-4444-555555555555", "filename": "IMG 0964.mov", "size": len(original),
                      "options": options or {"mode": "singles"}, "originalDeleted": False}
        self.queued = True
        self.released = False
        self.jobs: list[dict] = []
        self.statuses: list[dict] = []
        self.reviews = 0
        self.review_error = ""
        self.results: dict[str, bytes] = {}
        self.multipart: dict[int, bytes] = {}
        self.drop = drop_first_download
        cloud = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):
                pass

            def send(self, obj, status=200):
                body = json.dumps(obj).encode()
                self.send_response(status)
                self.send_header("content-length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def body(self):
                return self.rfile.read(int(self.headers.get("content-length") or 0))

            def do_GET(self):
                if self.headers.get("authorization") != "Bearer secret":
                    return self.send({"error": "口令不对"}, 401)
                if self.path == "/api/v1/me":
                    return self.send({"user": "owner"})
                if self.path.endswith("/file"):
                    start = int(self.headers["range"].split("=")[1].split("-")[0])
                    data = cloud.original[start:]
                    self.send_response(206)
                    self.send_header("content-length", str(len(data)))
                    self.end_headers()
                    if cloud.drop:  # send half, then cut the connection
                        cloud.drop = False
                        self.wfile.write(data[: len(data) // 2])
                        self.wfile.flush()
                        self.connection.close()
                        return
                    self.wfile.write(data)
                    return
                self.send({"error": "?"}, 404)

            def do_POST(self):
                data = self.body()
                if self.path == "/api/v1/node/claim":
                    video, cloud.queued = (cloud.video if cloud.queued else None), False
                    return self.send({"video": video})
                if self.path == "/api/v1/node/status":
                    cloud.statuses.append(json.loads(data))
                    return self.send({"ok": True})
                if self.path.endswith("/original/release"):
                    cloud.released = True
                    return self.send({})
                if self.path.endswith("/review"):
                    cloud.reviews += 1
                    if cloud.review_error:
                        return self.send({"error": cloud.review_error}, 503)
                    return self.send({})
                if self.path.endswith("/job"):
                    cloud.jobs.append(json.loads(data))
                    return self.send({})
                if self.path.endswith("/multipart"):
                    return self.send({"uploadId": "up/1+2"}, 201)
                if "/multipart?uploadId=up%2F1%2B2" in self.path:
                    parts = json.loads(data)["parts"]
                    name = self.path.split("/results/")[1].split("/")[0]
                    cloud.results[name] = b"".join(cloud.multipart[p["partNumber"]] for p in parts)
                    return self.send({})
                self.send({"error": "?"}, 404)

            def do_PUT(self):
                data = self.body()
                if "/multipart?" in self.path:
                    n = int(self.path.split("part=")[1])
                    cloud.multipart[n] = data
                    return self.send({"partNumber": n, "etag": f"e{n}"})
                cloud.results[self.path.split("/results/")[1]] = data
                self.send({})

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.server.server_port}"


@pytest.fixture
def cloud(request):
    c = FakeCloud(b"x" * 300_000, **getattr(request, "param", {}))
    yield c
    c.server.shutdown()


def config(cloud, tmp_path):
    return node.Config(url=cloud.url, token="secret", work_dir=tmp_path / "work", name="test-mac")


def fake_analyse(video: Path, out_dir: Path, options, progress, log):
    out_dir.mkdir(parents=True, exist_ok=True)
    progress.video_seconds = 20.0
    progress.skip("sdr", "不是 HDR，不需要")
    progress.skip("calibrate", "沿用已有的标定")
    progress.start("skeleton")
    progress.update("skeleton", percent=50, detail="600/1200 帧", eta_seconds=30)
    progress.start("stats")
    progress.finish_current()
    (out_dir / f"{video.stem}.movement.json").write_text(json.dumps({"mode": options.get("mode")}))
    (out_dir / f"{video.stem}.card.P1.png").write_bytes(b"png")
    (out_dir / f"{video.stem}.skeleton.npz").write_bytes(b"not uploaded")
    return sorted(p for p in out_dir.iterdir() if p.suffix in node.RESULT_SUFFIXES)


@pytest.mark.parametrize("cloud", [{}, {"drop_first_download": True}], indirect=True)
def test_downloads_releases_uploads_and_finishes(cloud, tmp_path):
    assert node.run(config(cloud, tmp_path), once=True, analyse_fn=fake_analyse) == 0
    local = tmp_path / "work" / cloud.video["id"] / "IMG_0964.mov"
    assert local.read_bytes() == cloud.original          # also after a dropped connection
    assert cloud.released                                # the cloud copy is deleted once the Mac has it
    assert set(cloud.results) == {"movement.json", "card.P1.png"}   # stem stripped, .npz stays local
    assert json.loads(cloud.results["movement.json"]) == {"mode": "singles"}
    last = cloud.jobs[-1]
    assert (last["status"], last["stage"]) == ("done", "完成")
    steps = {s["key"]: s for s in last["progress"]["steps"]}
    assert [s["key"] for s in last["progress"]["steps"]] == [k for k, _ in node.STEPS]
    assert steps["download"]["status"] == "done" and steps["download"]["percent"] == 100
    assert steps["sdr"]["status"] == "skipped" and steps["skeleton"]["status"] == "done"
    assert steps["upload"]["detail"] == "2 个文件"
    assert steps["review"]["status"] == "skipped" and cloud.reviews == 0   # no statistics summary, nothing to ask
    assert any(j["stage"].startswith("下载原片") for j in cloud.jobs)
    # every report carries the whole step list, so the page can draw it from any one of them
    assert all(len(j["progress"]["steps"]) == len(node.STEPS) for j in cloud.jobs)


def test_failure_is_reported_with_the_log_tail(cloud, tmp_path):
    def broken(video, out_dir, options, progress, log):
        progress.start("calibrate")
        log.append("自动标定失败：只找到 3 条线")
        raise node.StepFailed("自动标定球场失败")

    node.run(config(cloud, tmp_path), once=True, analyse_fn=broken)
    last = cloud.jobs[-1]
    assert last["status"] == "failed"
    assert "自动标定球场失败" in last["error"] and "只找到 3 条线" in last["error"]
    assert last["stage"] == "标定球场"
    steps = {s["key"]: s["status"] for s in last["progress"]["steps"]}
    assert steps["calibrate"] == "failed" and steps["skeleton"] == "pending"
    assert not cloud.results


def test_large_results_go_up_in_parts(cloud, tmp_path, monkeypatch):
    monkeypatch.setattr(node, "SINGLE_PUT_LIMIT", 1000)
    monkeypatch.setattr(node, "PART_SIZE", 400)
    monkeypatch.setattr(node, "web_video", lambda src, dst: src)
    payload = bytes(range(256)) * 5  # 1280 bytes: 4 parts

    def big(video, out_dir, options, progress, log):
        out_dir.mkdir(parents=True, exist_ok=True)
        f = out_dir / f"{video.stem}.rallies.mp4"
        f.write_bytes(payload)
        return [f]

    node.run(config(cloud, tmp_path), once=True, analyse_fn=big)
    assert cloud.results == {"rallies.mp4": payload}
    assert sorted(cloud.multipart) == [1, 2, 3, 4]
    assert cloud.jobs[-1]["status"] == "done"


def test_wrong_token_stops_with_a_clear_message(cloud, tmp_path):
    cfg = config(cloud, tmp_path)
    cfg.token = "nope"
    with pytest.raises(SystemExit, match="口令不对"):
        node.run(cfg, once=True, analyse_fn=fake_analyse)


def test_result_names_drop_the_recording_stem():
    assert node.result_name(Path("IMG_1_sdr.movement.json"), "IMG_1") == "movement.json"
    assert node.result_name(Path("IMG_1.court.png"), "IMG_1") == "court.png"
    assert node.result_name(Path("别的 文件.png"), "IMG_1") == "_____.png"


def quiet_progress(history=None, megabytes=100.0, clock=None):
    return node.Progress(lambda stage, data: None, history or node.History(None), megabytes, **({"clock": clock} if clock else {}))


def calib_runner(outcomes):
    """Stand-in for run_step: outcomes[i] is a confidence in percent (success) or None (failure)."""
    calls = []

    def run(args, log):
        t, out = float(args[args.index("--time") + 1]), Path(args[args.index("-o") + 1])
        result = outcomes[len(calls)]
        calls.append(t)
        if result is None:
            log.append("自动标定失败：结果不可靠（线条重合度 54%，只对上 6/12 条线）")
            out.with_suffix(".rejected.png").write_bytes(b"red")
            return 2
        out.write_text(json.dumps({"confidence": result}))
        out.with_suffix(".png").write_bytes(b"green %d" % result)
        log.append(f"置信度 {result}%（投影的球场线落在白线上的比例），对上 10/12 条线")
        return 0

    return run, calls


def test_calibration_tries_several_moments_and_keeps_the_best(tmp_path):
    court = tmp_path / "IMG_sdr.court.json"
    run, calls = calib_runner([None, 73, None, 78, None, 71])
    log = []
    progress = quiet_progress()
    progress.start("calibrate")
    chosen = node.auto_calibrate_video(tmp_path / "IMG_sdr.mp4", court, 20.0, progress, log, run=run)
    assert calls == [1.0, 10.0, 5.0, 15.0, 18.0]            # 10% of 20 s is too close to the start
    assert json.loads(court.read_text()) == {"confidence": 78}
    assert court.with_suffix(".png").read_bytes() == b"green 78"
    assert chosen == "采用第 15 秒的画面，线条重合度 78%" and chosen in log[-1]
    assert progress.steps["calibrate"]["detail"] == "第 5/5 次，用第 18 秒的画面；目前最好 78%"


def test_calibration_stops_at_a_good_fit(tmp_path):
    run, calls = calib_runner([90])
    node.auto_calibrate_video(tmp_path / "v.mp4", tmp_path / "v.court.json", 600.0, quiet_progress(), [], run=run)
    assert calls == [1.0]


def test_calibration_failure_names_the_reason_and_keeps_the_rejected_picture(tmp_path):
    run, calls = calib_runner([None] * 6)
    with pytest.raises(node.StepFailedWithFiles) as e:
        node.auto_calibrate_video(tmp_path / "v.mp4", tmp_path / "v.court.json", 60.0, quiet_progress(), [], run=run)
    assert len(calls) == 6
    assert "只对上 6/12 条线" in str(e.value)
    assert [node.result_name(f, "v") for f in e.value.files] == ["court.rejected.png"]
    assert not (tmp_path / "v.court.json").exists()


class Clock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


def test_progress_times_steps_and_estimates_the_rest_from_earlier_runs(tmp_path):
    clock = Clock()
    history = node.History(tmp_path / "timings.json")
    # first recording on this machine: nothing to estimate from
    p = quiet_progress(history, megabytes=200.0, clock=clock)
    p.video_seconds = 20.0
    p.start("download")
    clock.t += 10
    first = p.to_json()
    assert first["etaSeconds"] is None and first["elapsedSeconds"] == 10
    assert first["steps"][0]["seconds"] == 10 and "estimateSeconds" not in first["steps"][3]
    for key, seconds in (("sdr", 8), ("calibrate", 6), ("skeleton", 40), ("label", 2), ("stats", 4), ("shuttle", 10), ("technique", 4), ("shots", 3), ("cut", 6), ("upload", 12), ("review", 30)):
        p.start(key)          # starting the next step finishes the one before
        clock.t += seconds
    p.done("review")
    done = p.to_json()
    assert [s["status"] for s in done["steps"]] == ["done"] * 12
    assert [s["seconds"] for s in done["steps"]] == [10, 8, 6, 40, 2, 4, 10, 4, 3, 6, 12, 30]
    assert done["etaSeconds"] == 0

    # second recording, twice as long and twice as big: estimates scale with it
    p2 = quiet_progress(node.History(tmp_path / "timings.json"), megabytes=400.0, clock=clock)
    p2.video_seconds = 40.0
    p2.start("download")
    clock.t += 5
    p2.update("download", percent=30, eta_seconds=12)       # the step's own estimate wins over history
    j = p2.to_json()
    assert j["steps"][0]["etaSeconds"] == 12
    assert j["steps"][3]["estimateSeconds"] == 80           # skeleton: 40 s for 20 s of video -> 80 s for 40 s
    assert j["etaSeconds"] == 12 + 16 + 12 + 80 + 4 + 8 + 12 + 20 + 8 + 6 + 24 + 60
    p2.start("sdr")
    clock.t += 6
    assert p2.to_json()["steps"][1]["etaSeconds"] == 10     # 16 s expected, 6 s gone
    assert p2.stage_text() == "HDR 转 SDR"
    p2.fail()
    assert p2.to_json()["steps"][1]["status"] == "failed"


def test_big_pictures_are_shrunk_for_the_phone_and_cards_are_not(cloud, tmp_path, monkeypatch):
    import shutil
    import subprocess

    if not shutil.which("ffmpeg"):
        pytest.skip("needs ffmpeg")
    monkeypatch.setattr(node, "WEB_IMAGE_BYTES", 20_000)
    frame = tmp_path / "frame.png"   # noise does not compress: a "4K frame"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "nullsrc=s=2560x1440,geq=random(1)*255:128:128",
                    "-frames:v", "1", str(frame)], check=True)
    card = tmp_path / "card.png"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=900x1200",
                    "-frames:v", "1", str(card)], check=True)

    def pictures(video, out_dir, options, progress, log):
        out_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy(frame, out_dir / f"{video.stem}.players.png")
        shutil.copy(card, out_dir / f"{video.stem}.movement.1.png")
        return sorted(out_dir.iterdir())

    node.run(config(cloud, tmp_path), once=True, analyse_fn=pictures)
    assert set(cloud.results) == {"players.jpg", "movement.1.png"}
    assert cloud.results["players.jpg"][:2] == b"\xff\xd8"                 # a JPEG
    assert cloud.results["movement.1.png"] == card.read_bytes()             # untouched
    out = tmp_path / "work" / cloud.video["id"] / "web" / "players.jpg"
    probe = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width", "-of", "csv=p=0", str(out)],
                           capture_output=True, text=True)
    assert probe.stdout.strip() == "1920"


def shuttle_runner(fail: str | None = None):
    calls = []

    def run(args, log, on_line=None, on_frames=None):
        calls.append(args[0])
        if args[0] == fail:
            log.append("找不到模型")
            return 1
        out = Path(args[args.index("-o") + 1])
        out.write_bytes(b"x")
        if args[0] == "shuttle":
            on_frames(50, 100, 0.1)
            on_line(f"已写入 {out}：100 帧，70 帧有球（70.0%），其中 3 帧是插值补出来的（Source 列）")
        return 0

    return run, calls


def test_shuttle_track_is_drawn_on_the_skeleton_video(tmp_path):
    (tmp_path / "v.skeleton.mp4").write_bytes(b"s")
    run, calls = shuttle_runner()
    progress = quiet_progress()
    out = node.track_shuttle(tmp_path / "v.mp4", tmp_path / "v.court.json", tmp_path, progress, [], run=run)
    assert calls == ["shuttle", "overlay"] and out == tmp_path / "v.combined.mp4"
    step = progress.steps["shuttle"]
    assert step["status"] == "done" and step["detail"] == "70.0% 的画面里找到了球"
    # a second run of the same recording does not track again
    assert node.track_shuttle(tmp_path / "v.mp4", tmp_path / "v.court.json", tmp_path, progress, [], run=run) == out
    assert calls == ["shuttle", "overlay"]
    # ... unless the tracking code has changed since
    (tmp_path / "v.shuttle.version").write_text("0")
    node.track_shuttle(tmp_path / "v.mp4", tmp_path / "v.court.json", tmp_path, progress, [], run=run)
    assert calls == ["shuttle", "overlay"] * 2


@pytest.mark.parametrize("fail", ["shuttle", "overlay"])
def test_shuttle_failure_does_not_fail_the_job(tmp_path, fail):
    (tmp_path / "v.skeleton.mp4").write_bytes(b"s")
    run, _ = shuttle_runner(fail)
    progress = quiet_progress()
    assert node.track_shuttle(tmp_path / "v.mp4", tmp_path / "v.court.json", tmp_path, progress, [], run=run) is None
    step = progress.steps["shuttle"]
    assert step["status"] == "skipped" and "找不到模型" in step["detail"]


def with_review_request(video: Path, out_dir: Path, options, progress, log):
    files = fake_analyse(video, out_dir, options, progress, log)
    request = out_dir / f"{video.stem}.review.request.json"
    request.write_text(json.dumps({"system": "s", "user": "u"}))
    return files + [request]


def test_the_site_is_asked_for_the_ai_report_after_the_upload(cloud, tmp_path):
    node.run(config(cloud, tmp_path), once=True, analyse_fn=with_review_request)
    assert "review.request.json" in cloud.results and cloud.reviews == 1
    last = cloud.jobs[-1]
    assert last["status"] == "done" and last["progress"]["steps"][-1]["status"] == "done"


def test_no_api_key_on_the_site_skips_the_report_and_keeps_the_results(cloud, tmp_path):
    cloud.review_error = "网站还没有配置 ANTHROPIC_API_KEY，出不了 AI 报告"
    node.run(config(cloud, tmp_path), once=True, analyse_fn=with_review_request)
    last = cloud.jobs[-1]
    step = last["progress"]["steps"][-1]
    assert last["status"] == "done" and step["status"] == "skipped" and "ANTHROPIC_API_KEY" in step["detail"]


def test_review_inputs_use_what_the_analysis_produced(tmp_path):
    calls = []

    def run(args, log, on_line=None, on_frames=None):
        calls.append(args)
        return 0

    work, court = tmp_path / "v.mp4", tmp_path / "v.court.json"
    assert not node.review_inputs(work, court, tmp_path, [], run=run) and not calls   # no movement statistics
    for name in ("v.movement.json", "v.positioning.json", "v.shuttle.csv"):
        (tmp_path / name).write_text("{}")
    assert node.review_inputs(work, court, tmp_path, [], run=run)
    assert calls == [["review", str(tmp_path / "v.movement.json"), str(tmp_path / "v.positioning.json"),
                      "--court", str(court), "-o", str(tmp_path), "--shuttle", str(tmp_path / "v.shuttle.csv"),
                      "--video", str(work)],
                     # then each player's short report, for the site to have a model reword
                     ["findings", str(tmp_path / "v.movement.json"), "--quiet", "-o", str(tmp_path)],
                     ["coach-report", str(tmp_path / "v.findings.json"), "-o", str(tmp_path)]]
    (tmp_path / "v.technique.json").write_text("{}")
    calls.clear()
    assert node.review_inputs(work, court, tmp_path, [], run=run)
    assert calls[0][-2:] == ["--technique", str(tmp_path / "v.technique.json")]
    # the short report failing does not fail the summary, and leaves no stale report behind
    (tmp_path / "v.coach.json").write_text("{}")
    assert node.review_inputs(work, court, tmp_path, [], run=lambda args, *a, **k: int(args[0] == "findings"))
    assert not (tmp_path / "v.coach.json").exists()


def test_rally_points_runs_after_strokes_and_feeds_the_review(tmp_path):
    calls = []

    def run(args, log, on_line=None, on_frames=None):
        calls.append(args)
        if args[0] == "points":
            (Path(args[args.index("-o") + 1]) / "v.points.json").write_text("{}")
        return 0

    work, court = tmp_path / "v.mp4", tmp_path / "v.court.json"
    assert node.rally_points(work, court, tmp_path, True, run=run) is None and not calls  # no strokes yet
    for name in ("v.skeleton.npz", "v.shuttle.csv", "v.strokes.json", "v.movement.json", "v.points.json"):
        (tmp_path / name).write_text("{}")
    assert node.rally_points(work, court, tmp_path, True, run=run) == tmp_path / "v.points.json"
    assert calls[0][0] == "points" and "--singles" in calls[0] and "--players" not in calls[0]
    assert node.review_inputs(work, court, tmp_path, [], run=run)
    assert calls[1][0] == "review" and calls[1][-2:] == ["--points", str(tmp_path / "v.points.json")]
    # a failure leaves no stale file behind
    assert node.rally_points(work, court, tmp_path, False, run=lambda *a, **k: 1) is None
    assert not (tmp_path / "v.points.json").exists()


def test_sync_rally_labels_writes_csv_recomputes_and_uploads(tmp_path):
    cfg = node.Config(url="http://x", token="t", name="mac", work_dir=tmp_path)
    video = {"id": "a" * 8 + "-" + "b" * 27, "filename": "game.mp4", "options": {"mode": "doubles"}}
    job = tmp_path / video["id"]
    out = job / "analysis-doubles"
    out.mkdir(parents=True)
    (job / "game.mp4").write_text("")
    (job / "game.court.json").write_text("{}")
    for name in ("game.skeleton.npz", "game.shuttle.csv", "game.strokes.json", "game.movement.json"):
        (out / name).write_text("{}")
    calls, sent = [], []

    def run(args, log, on_line=None, on_frames=None):
        calls.append(args)
        if args[0] == "points":
            (out / "game.points.json").write_text("{}")
        if args[0] == "review":
            (out / "game.review.request.json").write_text("{}")
        return 0

    class FakeApi:
        def json(self, method, path, body=None, **kw):
            sent.append((method, path, body))
            return {"labels": {"120": {"winner": "near", "note": ""}, "40": {"winner": "none", "note": "热身"}},
                    "changedAt": "2026-11-18T03:00:00Z"} if method == "GET" else {}

        def upload_result(self, vid, path, name):
            sent.append(("UPLOAD", name, path.name))

    node.sync_rally_labels(FakeApi(), cfg, video, run=run)
    assert (job / "game.points.labels.csv").read_text().splitlines() == ["frame,winner,note", "40,none,热身", "120,near,"]
    assert [c[0] for c in calls] == ["points", "review", "findings", "coach-report"] and "--singles" not in calls[0]
    assert ("UPLOAD", "points.json", "game.points.json") in sent and ("UPLOAD", "review.request.json", "game.review.request.json") in sent
    assert sent[-1] == ("POST", f"/videos/{video['id']}/rally-labels/synced", {"changedAt": "2026-11-18T03:00:00Z"})


def technique_runner(fail=None, notes=2):
    calls = []

    def run(args, log, on_line=None, on_frames=None):
        calls.append(args)
        if args[0] == fail:
            log.append("找不到 BST 权重")
            return 1
        out = Path(args[args.index("-o") + 1])
        stem = Path(args[1]).stem
        if args[0] == "strokes":
            (out / f"{stem}.strokes.json").write_text("{}")
        else:
            (out / f"{stem}.technique.json").write_text(json.dumps(
                {"strokes": [{"ok": True, "notes": ["a"] * notes}, {"ok": False}]}))
        return 0

    return run, calls


def test_stroke_technique_runs_strokes_then_technique(tmp_path, monkeypatch):
    from badminton import strokes as ST

    weights = tmp_path / "bst.pt"
    weights.write_bytes(b"w")
    monkeypatch.setattr(ST, "DEFAULT_WEIGHTS", weights)
    work, court = tmp_path / "v.mp4", tmp_path / "v.court.json"
    progress = quiet_progress()
    run, calls = technique_runner()
    assert node.stroke_technique(work, court, tmp_path, True, progress, [], run=run) is None  # no inputs yet
    assert progress.steps["technique"]["status"] == "skipped" and not calls
    for name in ("v.skeleton.npz", "v.shuttle.csv"):
        (tmp_path / name).write_bytes(b"x")
    progress = quiet_progress()
    out = node.stroke_technique(work, court, tmp_path, True, progress, [], run=run)
    assert out == tmp_path / "v.technique.json"
    assert [c[0] for c in calls] == ["strokes", "technique"]
    assert "--singles" in calls[0] and "--no-video" in calls[0] and calls[1][calls[1].index("--strokes") + 1] == str(tmp_path / "v.strokes.json")
    step = progress.steps["technique"]
    assert step["status"] == "done" and step["detail"] == "1 拍算出了动作，2 条提示"
    # nothing changed: not run again
    assert node.stroke_technique(work, court, tmp_path, True, quiet_progress(), [], run=run) == out
    assert len(calls) == 2


def test_stroke_technique_failure_or_no_weights_only_skips(tmp_path, monkeypatch):
    from badminton import strokes as ST

    for name in ("v.skeleton.npz", "v.shuttle.csv"):
        (tmp_path / name).write_bytes(b"x")
    monkeypatch.setattr(ST, "DEFAULT_WEIGHTS", tmp_path / "missing.pt")
    progress = quiet_progress()
    run, calls = technique_runner()
    assert node.stroke_technique(tmp_path / "v.mp4", tmp_path / "c.json", tmp_path, False, progress, [], run=run) is None
    assert "BST" in progress.steps["technique"]["detail"] and not calls
    (tmp_path / "bst.pt").write_bytes(b"w")
    monkeypatch.setattr(ST, "DEFAULT_WEIGHTS", tmp_path / "bst.pt")
    run, calls = technique_runner(fail="technique")
    progress = quiet_progress()
    assert node.stroke_technique(tmp_path / "v.mp4", tmp_path / "c.json", tmp_path, False, progress, [], run=run) is None
    step = progress.steps["technique"]
    assert step["status"] == "skipped" and "找不到 BST 权重" in step["detail"]
    assert "--singles" not in calls[0]


def test_stop_now_hands_the_job_back_instead_of_failing_it(cloud, tmp_path, capsys):
    def stopped(video, out_dir, options, progress, log):
        progress.start("skeleton")
        raise node.StopNow()

    assert node.run(config(cloud, tmp_path), once=True, analyse_fn=stopped) == 0
    assert cloud.jobs[-1]["status"] == "queued"
    assert not any(j["status"] in ("failed", "done") for j in cloud.jobs)
    assert "退回队列" in capsys.readouterr().out


def test_sigterm_becomes_stop_now_and_the_old_handler_comes_back():
    import os
    import signal

    before = signal.getsignal(signal.SIGTERM)
    restore = node._stop_on_sigterm()
    try:
        with pytest.raises(node.StopNow):
            os.kill(os.getpid(), signal.SIGTERM)
            for _ in range(100):  # the handler runs between two instructions of the main thread
                pass
    finally:
        restore()
    assert signal.getsignal(signal.SIGTERM) is before


def test_stop_after_this_job_finishes_it_and_then_leaves(cloud, tmp_path, capsys):
    cfg = config(cloud, tmp_path)

    def analyse(video, out_dir, options, progress, log):
        node.stop_after_path(cfg).write_text("")        # the dashboard's button, pressed in the middle of the job
        return fake_analyse(video, out_dir, options, progress, log)

    assert node.run(cfg, once=False, interval=0.01, analyse_fn=analyse) == 0   # would loop for ever otherwise
    assert cloud.jobs[-1]["status"] == "done"
    assert not node.stop_after_path(cfg).exists()
    state = json.loads((cfg.work_dir / "node_state.json").read_text())
    assert state["stopped"] is True and state["job"] is None
    assert "按要求停止" in capsys.readouterr().out


def test_the_local_state_file_follows_the_job(cloud, tmp_path):
    cfg = config(cloud, tmp_path)
    seen = []

    def analyse(video, out_dir, options, progress, log):
        files = fake_analyse(video, out_dir, options, progress, log)
        node.stop_after_path(cfg).write_text("")
        seen.append(json.loads((cfg.work_dir / "node_state.json").read_text()))
        return files

    node.run(cfg, once=False, interval=0.01, analyse_fn=analyse)
    s = seen[0]
    assert s["job"]["task"] == "process" and s["job"]["name"] == "IMG 0964.mov"
    assert s["pid"] > 0 and s["stopped"] is False
    assert [x["key"] for x in s["progress"]["steps"] if x["status"] == "done"]


def test_cards_only_redraws_from_what_is_on_the_mac_and_sends_only_small_files(cloud, tmp_path, monkeypatch):
    """「重跑后处理」: no skeleton, no cut, no videos, no new AI report; the cards and statistics go up."""
    cloud.video["options"] = {"mode": "doubles", "only": "cards"}
    out = tmp_path / "work" / cloud.video["id"] / "analysis-doubles"
    out.mkdir(parents=True)
    (out.parent / "IMG_0964.mov").write_bytes(cloud.original)
    (out.parent / "IMG_0964.court.json").write_text("{}")
    for name in ("skeleton.npz", "combined.mp4", "rallies.mp4", "strokes.json", "movement.json", "positioning.near.png"):
        (out / f"IMG_0964.{name}").write_bytes(b"old")
    calls = []

    def fake_run(args, log, on_line, on_frames):
        calls.append(args)
        if args[0] == "analyze":
            for name in ("movement.1.png", "positioning.near.png", "positioning.json", "movement.json", "report.json"):
                (out / f"IMG_0964.{name}").write_bytes(b"new")
        else:
            (out / "IMG_0964.review.request.json").write_bytes(b"new")
        return 0

    monkeypatch.setattr(node, "run_step", fake_run)
    monkeypatch.setattr(node, "web_image", lambda f, dst: f)

    def never(*a, **k):
        raise AssertionError("the full analysis must not run")

    assert node.run(config(cloud, tmp_path), once=True, analyse_fn=never) == 0
    assert calls[0][0] == "analyze" and "--no-cut" in calls[0] and "--singles" not in calls[0]
    assert calls[1][0] == "review"
    assert set(cloud.results) == {"movement.1.png", "positioning.near.png", "positioning.json", "movement.json",
                                  "report.json", "review.request.json"}
    assert set(cloud.results.values()) == {b"new"}
    last = cloud.jobs[-1]
    steps = {s["key"]: s for s in last["progress"]["steps"]}
    assert last["status"] == "done" and steps["stats"]["status"] == "done"
    assert steps["cut"]["status"] == steps["shuttle"]["status"] == steps["review"]["status"] == "skipped"
    assert cloud.reviews == 0


def test_cards_only_without_earlier_results_says_to_reprocess(cloud, tmp_path):
    cloud.video["options"] = {"mode": "singles", "only": "cards"}
    assert node.run(config(cloud, tmp_path), once=True, analyse_fn=fake_analyse) == 0
    assert cloud.jobs[-1]["status"] == "failed" and "全部重跑" in cloud.jobs[-1]["error"]
    assert not cloud.results


def test_cards_only_adds_stroke_pictures_to_an_older_result(cloud, tmp_path, monkeypatch):
    """「重跑后处理」 on a video processed before the pictures: technique runs again for the players'
    boxes, then the pictures and clips of the noted strokes go up next to the cards."""
    from badminton import stroke_shots

    cloud.video["options"] = {"mode": "singles", "only": "cards"}
    out = tmp_path / "work" / cloud.video["id"] / "analysis"
    out.mkdir(parents=True)
    (out.parent / "IMG_0964.mov").write_bytes(cloud.original)
    (out.parent / "IMG_0964.court.json").write_text("{}")
    for name in ("skeleton.npz", "strokes.json", "shuttle.csv"):
        (out / f"IMG_0964.{name}").write_bytes(b"old")
    (out / "IMG_0964.technique.json").write_text(json.dumps({"strokes": [{"ok": True, "notes": ["a"], "frame": 30}]}))
    calls = []

    def fake_run(args, log, on_line, on_frames):
        calls.append(args)
        if args[0] == "analyze":
            (out / "IMG_0964.movement.json").write_bytes(b"new")
        elif args[0] == "technique":
            (out / "IMG_0964.technique.json").write_text(json.dumps(
                {"strokes": [{"ok": True, "notes": ["a"], "frame": 30, "box": [0, 0, 10, 10]}]}))
        return 0

    def fake_shots(video, technique, out_dir, clips=True):
        (out_dir / "shots").mkdir(exist_ok=True)
        files = [out_dir / "shots" / "IMG_0964.shot.30.jpg", out_dir / "shots" / "IMG_0964.shot.30.mp4"]
        for f in files:
            f.write_bytes(b"pic")
        return files

    monkeypatch.setattr(node, "run_step", fake_run)
    monkeypatch.setattr(stroke_shots, "make_shots", fake_shots)
    monkeypatch.setattr(node, "web_video", lambda f, dst: (_ for _ in ()).throw(AssertionError("clips are not re-encoded")))
    assert node.run(config(cloud, tmp_path), once=True, analyse_fn=fake_analyse) == 0
    assert [c[0] for c in calls] == ["analyze", "technique", "review", "findings", "coach-report"] and "--singles" in calls[1]
    assert {"technique.json", "shot.30.jpg", "shot.30.mp4", "movement.json"} <= set(cloud.results)
    steps = {s["key"]: s for s in cloud.jobs[-1]["progress"]["steps"]}
    assert steps["technique"]["status"] == steps["shots"]["status"] == "done"


def test_stroke_shots_cuts_the_player_out_around_the_hit(tmp_path):
    import cv2
    import numpy as np

    from badminton import stroke_shots
    from badminton.video import VideoWriter

    video = tmp_path / "v.mp4"
    with VideoWriter(video, 640, 360, 30.0) as w:
        for i in range(90):
            img = np.zeros((360, 640, 3), np.uint8)
            img[:, :, 1] = i * 2  # frame number in the green channel
            w.write(img)
    doc = {"fps": 30.0, "strokes": [
        {"ok": True, "notes": ["击球点偏低"], "frame": 45, "box": [300, 150, 340, 300]},
        {"ok": True, "notes": [], "frame": 60, "box": [300, 150, 340, 300]},      # no note: no picture
        {"ok": False, "notes": ["x"], "frame": 70, "box": [300, 150, 340, 300]}]}
    tj = tmp_path / "v.technique.json"
    tj.write_text(json.dumps(doc))
    (tmp_path / "shots").mkdir()
    (tmp_path / "shots" / "v.shot.1.jpg").write_bytes(b"stale")
    files = stroke_shots.make_shots(video, tj, tmp_path)
    assert [f.name for f in files] == ["v.shot.45.jpg", "v.shot.45.mp4"]
    assert not (tmp_path / "shots" / "v.shot.1.jpg").exists()
    still = cv2.imread(str(files[0]))
    assert still.shape[0] == stroke_shots.PANEL_HEIGHT and still.shape[1] > still.shape[0]
    third = still.shape[1] // 3
    greens = [int(still[180, k * third + third // 2, 1]) for k in range(3)]
    assert abs(greens[1] - 90) <= 6 and greens[0] < greens[1] < greens[2]  # backswing, hit, follow-through
    cap = cv2.VideoCapture(str(files[1]))
    assert int(cap.get(cv2.CAP_PROP_FRAME_COUNT)) == 40  # -0.8 s .. +0.5 s at 30 fps
    cap.release()


def test_crop_box_stays_inside_the_frame():
    from badminton.stroke_shots import crop_box

    x, y, w, h = crop_box([1850, 900, 1910, 1070], 1920, 1080)
    assert x >= 0 and y >= 0 and x + w <= 1920 and y + h <= 1080 and w % 2 == h % 2 == 0
    assert y < 900 - 30  # room above the head for the racket


def test_names_from_the_result_page_go_into_players_json_before_the_cards(cloud, tmp_path, monkeypatch):
    """Names typed on the web (video["playerNames"]) are written as players.json, which analyze reads."""
    cloud.video["options"] = {"mode": "doubles", "only": "cards"}
    cloud.video["playerNames"] = {"1": "小王", "3": "老李", "x": "bad", "4": " "}
    out = tmp_path / "work" / cloud.video["id"] / "analysis-doubles"
    out.mkdir(parents=True)
    (out.parent / "IMG_0964.mov").write_bytes(cloud.original)
    (out.parent / "IMG_0964.court.json").write_text("{}")
    (out / "IMG_0964.skeleton.npz").write_bytes(b"old")
    (out / "IMG_0964.players.json").write_text('{"1": "old", "2": "gone"}')
    seen = {}

    def fake_run(args, log, on_line, on_frames):
        if args[0] == "analyze":
            seen["players"] = json.loads((out / "IMG_0964.players.json").read_text())
            (out / "IMG_0964.movement.json").write_bytes(b"new")
        return 0

    monkeypatch.setattr(node, "run_step", fake_run)
    assert node.run(config(cloud, tmp_path), once=True, analyse_fn=fake_analyse) == 0
    assert seen["players"] == {"1": "小王", "3": "老李"}
    assert cloud.jobs[-1]["status"] == "done"


def test_no_names_on_the_web_leaves_players_json_alone(tmp_path):
    (tmp_path / "v.players.json").write_text('{"1": "cli"}')
    assert node.use_player_names({}, tmp_path, "v") is False
    assert (tmp_path / "v.players.json").read_text() == '{"1": "cli"}'
    assert node.use_player_names({"player_names": {}}, tmp_path, "v") is True
    assert json.loads((tmp_path / "v.players.json").read_text()) == {}


def test_fresh_rerun_forgets_model_results_but_keeps_names_and_region(tmp_path):
    for name in ("skeleton.npz", "shuttle.csv", "technique.json", "players.json", "region.json"):
        (tmp_path / f"v.{name}").write_text("x")
    node.forget_results(tmp_path, "v")
    assert sorted(p.name for p in tmp_path.iterdir()) == ["v.players.json", "v.region.json"]
    node.forget_results(tmp_path / "missing", "v")  # nothing there yet: no error
