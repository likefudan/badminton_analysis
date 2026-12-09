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
open ios/BadmintonAnalysis.xcodeproj
```

In Xcode pick the team under Signing & Capabilities (once), choose the iPhone
as destination and press Run.

The app contains no models: before the first analysis on the phone it downloads
the current version from ba.llmat.dev (`Analysis/ModelStore.swift`, server side
`cloud/src/models.ts`), checks each file's sha256 and compiles the Core ML
packages on the phone. To publish a new version from the Mac's model cache
(only commercially usable models, see `NOTICE`):

```bash
python scripts/publish_app_models.py --dry-run   # what would go up
python scripts/publish_app_models.py             # upload + make it current
```

Simulator self-test without network or login: `python scripts/publish_app_models.py --out ~/ba-models`,
then launch with `-modelsDir ~/ba-models` (installs from that folder).

From the command line (TEAM = the 10-character Team ID):

```bash
xcodebuild -project ios/BadmintonAnalysis.xcodeproj -scheme BadmintonAnalysis \
  -configuration Release -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates DEVELOPMENT_TEAM=TEAM build
```

## App shell (T2)

Code under `BadmintonAnalysis/`: `App/` (entry, root, app delegate), `API/` (`APIClient` with the
`bas_` Bearer token, models, formats), `Auth/` (Sign in with Apple, Google, Keychain), `Videos/` (list),
`Upload/` (background upload to the Mac queue), `Results/` (the six result tabs), `Settings/`
(account, delete account, speed test under 开发者).

- **Google sign-in** does not use the GoogleSignIn SDK: `ASWebAuthenticationSession` runs Google's OAuth
  code flow with PKCE for the iOS client, the app swaps the code for an ID token and sends it to
  `POST /api/v1/auth/google/native`. The iOS client ID comes from `GET /api/v1/auth/config`
  (`googleIosClientId`), so nothing Google-specific is in the app or Info.plist.
- **Sign in with Apple** needs the capability on the App ID (`BadmintonAnalysis.entitlements`;
  automatic signing adds it to the App ID).
- **Background upload**: each clip is split into the server's part size (8 MiB) as files under
  Application Support, then every part is a background `uploadTask(fromFile:)`; the original copy is
  deleted after splitting. Clips are completed in the order picked. State: `uploads/queue.json`.
- **Notifications**: local only (upload finished; processing finished/failed seen on refresh or by a
  background app refresh every ≥15 min). Push (APNs) is for later.
- `BadmintonAnalysis-Info.plist` holds only the keys that build settings cannot set (background fetch,
  BGTask identifier, export compliance); the rest is generated.

## Speed test

1. 测每个模型: every model on CPU, GPU, Neural Engine and all units.
2. 持续测试: detector + pose (4 people) every frame and TrackNet every second
   frame, each on its fastest units, for 1–10 minutes; prints frames per second
   every 10 s with the thermal state and estimates the time for 10 minutes of 60 fps video.
3. 解码: decode a recording picked from Photos (original file, not transcoded).

复制全部结果 copies everything as text.
