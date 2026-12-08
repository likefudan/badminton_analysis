# Badminton Analysis for iPhone

Native iOS app (SwiftUI), bundle id `dev.llmat.badmintonanalysis`. Goal: analyse
the recordings on the phone itself and publish on the App Store.

Plan:

0. **Speed test (this step).** A small app that times the Mac pipeline's Core ML
   models (person detector, RTMPose, TrackNetV3) on the phone, runs them in a
   loop for minutes to see thermal slowdown, and times decoding a recording.
1. App shell: Sign in with Apple and Google, video list, results, background upload to the Mac.
2. On-device people: pose, tracking, court auto-calibration, movement and positioning cards.
3. On-device shuttle: TrackNet, hits, rally cutting, stroke types.
4. AI report through the site backend, in-app account deletion, App Store review.

## Build (on the Mac)

Needs Xcode 26 or newer, signed in with the Apple Developer account.

```bash
cd ~/codebase/badminton_analysis
ios/scripts/copy_models.sh      # models from ~/.cache/badminton into ios/BadmintonAnalysis/Models
open ios/BadmintonAnalysis.xcodeproj
```

In Xcode pick the team under Signing & Capabilities (once), choose the iPhone
as destination and press Run. The models are not in git (see `.gitignore`).

From the command line (TEAM = the 10-character Team ID):

```bash
xcodebuild -project ios/BadmintonAnalysis.xcodeproj -scheme BadmintonAnalysis \
  -configuration Release -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates DEVELOPMENT_TEAM=TEAM build
```

## Speed test

1. 测每个模型: every model on CPU, GPU, Neural Engine and all units.
2. 持续测试: detector + pose (4 people) every frame and TrackNet every second
   frame, each on its fastest units, for 1–10 minutes; prints frames per second
   every 10 s with the thermal state and estimates the time for 10 minutes of 60 fps video.
3. 解码: decode a recording picked from Photos (original file, not transcoded).

复制全部结果 copies everything as text.
