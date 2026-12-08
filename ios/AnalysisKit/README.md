# AnalysisKit

The analysis logic of the iPhone app in plain Swift (no Apple frameworks), ported from the
Python package in `src/badminton/`. Because it needs nothing from Apple, `swift test` also
runs on Linux, in the cloud and in CI.

| Swift | Python | What |
|---|---|---|
| `Court.swift` | `court.py`, `lens.py` | court model, homography (as `cv2.findHomography`), lens, detection area |
| `Region.swift` | `region.py` | the keep/drop areas drawn on the web page |
| `Detection.swift` | `detector.py`, rtmlib | NMS after the YOLOX model, RTMPose crop matrix and SimCC decoding |
| `ImageOps.swift` | rtmlib (cv2) | letterbox resize and pose crop, the pixels the models see |
| `Players.swift` | `players.py`, `pose.py` | who on the court is a player, jumpers kept |
| `Skeleton.swift` | `pipeline.py` | the per-frame record (`.skeleton.npz`) |
| `Appearance.swift` | `tracking.video_features` | shirt colour histograms (OpenCV HSV) and edit-cut thumbnails |
| `Tracking.swift` | `tracking.py`, `provenance.py` | stable ids, jumps, glitches, gaps |
| `Movement.swift` | `movement.py` | Kalman / Savitzky-Golay smoothing, rallies, distance, speed, zones |
| `Positioning.swift` | `positioning.py` | doubles formation, rotations, spacing, open court |
| `AutoCal.swift` | `autocal.py` | automatic court calibration: line families, assignments, refinement, lens |
| `CLapack` (C) | `numpy.linalg.svd` | the same Accelerate `dgesdd` numpy calls on a Mac, for the sign of fitted line normals (Linux: an eigenvector instead) |
| `AutoCalImage.swift` | cv2 (as `autocal.py` uses it) | grey, top-hat, distance transform, `HoughLinesP`, area resize, phase correlation, median frame, remap |
| `PeopleAnalysis.swift` | `cli.py` (`analyze`) | what the app calls: frame by frame in, result files out |
| `Camera.swift` | `camera.py` | camera (focal, rotation, position) from the court calibration, `np.polyfit` |
| `ShuttleFrames.swift` | `shuttle.py` | TrackNet input picture (OpenCV area + Pillow bicubic, bit-exact), median background, window ensemble, heatmap peaks, `.shuttle.csv` |
| `ShuttlePath.swift` | `shuttle_path.py` | shuttle path from candidates: static spots, airspace, still runs, other-court flights |
| `ShuttleTracks.swift` | `shuttle_tracks.py` | wide lens: tracks linked from peaks, flight fit with drag, hands, teleports |
| `Hits.swift` | `hits.py` | hits (kinks, wrist speed, alternating sides), refined frames, optional tree models |
| `Strokes.swift` | `strokes.py` | BST clips, stroke types from the BST probabilities, who hit, serve rule |
| `Points.swift` | `points.py` | rallies, who won the point and how, labels |
| `JSON.swift`, `Numerics.swift` | | JSON written like Python's `json.dumps`, numpy's rounding, percentiles, histograms |

The frames, the Core ML models (YOLOX, RTMPose, TrackNet, BST) and the cards live in the app
(they need Apple frameworks). For strokes the app runs BST on `Strokes.prepare(...).clips` and
passes the probabilities to `Strokes.classify`. Which models may ship in the App Store build: see NOTICE.

## Golden tests

Nothing here is rewritten from understanding: every step is compared with what the Python
code gives for the same input. `scripts/export_golden.py` writes the references:

```bash
python scripts/export_golden.py units     ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures/units.json
python scripts/export_golden.py synthetic ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures/synthetic.json
python scripts/export_golden.py singles   ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures/singles.json
```

* `units`: NMS, SimCC, homography and lens, region, HSV and histograms, thumbnails, smoothing, percentiles.
* `synthetic`: a doubles match from the raw detections (bystanders, a jump smash, misses, a ghost)
  through player selection, tracking, movement.json and positioning.json.
* `singles`: rally clips (an edit cut the tracker must find, one given as `--cuts`), a far
  jump smash, a pose glitch there and back, one that stays.

`scripts/export_golden_shuttle.py` does the same for the shuttle, hits, strokes and points:

```bash
F=ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures
python scripts/export_golden_shuttle.py units $F/shuttle_units.json   # resize, peaks, camera, flight fit, airspace
python scripts/export_golden_shuttle.py scene $F/shuttle_scene.json   # wide-lens tracks from peaks
python scripts/export_golden_shuttle.py match $F/shuttle_match.json   # doubles: rows, hits, clips, strokes, points
# a real recording (Mac, out of git):
python scripts/export_golden_shuttle.py real outputs/hits/x.skeleton.npz outputs/hits/x.shuttle.csv data/x.court.json ~/badminton_golden_shuttle/x.json [--singles]
BADMINTON_SHUTTLE_GOLDEN_DIR=~/badminton_golden_shuttle swift test --package-path ios/AnalysisKit
```

BST itself is not run in these tests: the script gives fixed probabilities to both sides, so
the clips (BST's input) and everything after BST are compared.

Every discrete decision (who is selected, which detection belongs to which player, airborne,
glitch and cut frames, rallies) must be identical, and the result files equal after rounding.
Positions may differ by about 1e-7 m: `cv2.findHomography` stops its refinement after 10 steps,
`Homography.fit` goes on to the minimum.

`autocal` (`Fixtures/autocal.json`): the image operations on random images, and three rendered
courts (from behind, diagonal with neighbouring courts, a barrel lens) with every intermediate step
of `autocal.py`: line mask, centre lines, Hough segments, fitted lines, families, candidates,
confidence, markers. On Apple Silicon against a fixture exported on Apple Silicon the intermediate
steps must be identical (numpy's argsort and OpenCV's float rounding differ on x86); everywhere the
final markers must agree within 0.25 px at 1920 wide (scaled with the width).

Real recordings, on the Mac (the files are large and stay out of git):

```bash
python scripts/export_golden.py autocal-real ~/badminton_uploads/<id>/IMG_1069.mov ~/badminton_golden
```

writes, for each moment the node tries, the median frame (`.bgr`) and what `autocal.py` found, and
`testRealRecordings` compares them.

Real recordings for the people analysis, on the Mac (the files are large and stay out of git):

```bash
python scripts/export_golden.py real ~/badminton_uploads/<id>/IMG_1069_sdr.mp4 \
    ~/badminton_uploads/<id>/analysis-doubles ~/badminton_golden/IMG_1069.json
BADMINTON_GOLDEN_DIR=~/badminton_golden swift test --package-path ios/AnalysisKit
```

## Running the tests on Linux

```bash
docker run --rm -v "$PWD/ios/AnalysisKit:/pkg" -w /pkg swift:6.2-noble swift test
```
