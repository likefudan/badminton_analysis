# 安卓版 App

和 iPhone 版一样：不登录，录像只在手机上分析，不上传。方案见 [PHASE0.md](PHASE0.md)。

| 部分 | 在哪 | 说明 |
|---|---|---|
| 界面、视频解码和剪辑、后台运行 | `app/`（Kotlin + Jetpack Compose） | |
| 分析逻辑 | `../ios/AnalysisKit`（原样复用） | 用 Swift SDK for Android 编译 |
| JNI 层、模型调用 | `native/`（Swift 包 BANative） | 一个入口 `Native.call(方法, JSON)`；模型用 LiteRT 的 C API |
| 模型 | `.tflite`（`scripts/android/convert_models.py`、`convert_bst.py`） | App 不带模型，第一次分析前下载（见下面「分析模型」） |

## 编译

要装的（第 0 步已经装在这台 Mac 上）：JDK 21、Android SDK（`/opt/homebrew/share/android-commandlinetools`，
platform android-37.2）、NDK r30、Swift 6.4.3 开源工具链和 Swift SDK for Android 6.4.3（见 PHASE0.md §3）。

```bash
cd android
echo "sdk.dir=/opt/homebrew/share/android-commandlinetools" > local.properties
JAVA_HOME=/opt/homebrew/opt/openjdk@21 ./gradlew :app:assembleDebug
```

Gradle 每次编译前跑 `scripts/android/build_native.sh`：编 `native/`（含 AnalysisKit），把 libBANative.so、
Swift 运行库、libc++ 放进 APK，AnalysisKit 的资源放进 assets。它按 `gradle/libs.versions.toml` 里 LiteRT 的版本
下载同版本的 AAR（校验 sha256）取 libLiteRt.so 来链接。

只打 arm64-v8a（真机和 Apple 芯片 Mac 上的模拟器都是）。

## 测试（模拟器）

```bash
emulator -avd ba-ak -no-window -no-audio &      # Android 15 arm64
./gradlew :app:connectedDebugAndroidTest         # 自检：AnalysisKit 黄金数据（会卸载重装 App）
```

模型对比要先把模型和 Mac 的参考结果推上去（`connectedDebugAndroidTest` 会卸载 App、删掉这些文件，所以用 `am instrument`）：

```bash
../badminton_analysis/.venv/bin/python scripts/android/make_model_fixture.py --video clip.mov --out /tmp/modelfix
./gradlew :app:installDebug :app:installDebugAndroidTest
D=/sdcard/Android/data/dev.llmat.badmintonanalysis/files
adb shell mkdir -p $D/modelcheck $D/models
adb push /tmp/modelfix/. $D/modelcheck/ && adb push models/*.tflite $D/models/
adb shell chmod -R a+rwX $D/modelcheck $D/models   # adb 推的文件 App 默认读不到
adb shell am instrument -w -e class dev.llmat.badmintonanalysis.ModelCheckTest -e models fp16 \
  dev.llmat.badmintonanalysis.test/androidx.test.runner.AndroidJUnitRunner
adb logcat -d -s ModelCheck
```

## 分析模型

App 第一次分析前从 `https://ba.llmat.dev/api/v1/models/android/manifest` 读当前版本和文件清单，逐个下载文件
（断了用 Range 接着下，按 sha256 校验），都对了才放进 `<files>/models/<版本>/`（`jobs/ModelDownload.kt`），旧版本删掉。
和 iPhone 一样：服务器换了版本，新开始的分析会先下新版；暂停的分析接着用已有的；没网时用已装的。
安卓的清单和 iPhone 的 `/models/manifest` 分开放（R2 的 `models/android/manifest.json`），版本名以 `android-` 开头。

现在的版本 `android-20261216-27c811e1`，7 个文件 136.8 MB：TrackNet（微调版）、YOLOX-m（只用 COCO 训练的，可商用）、
RTMPose-m（1 人、4 人一批）都是 fp16；BST 击球类型 fp32；两个树模型和 iPhone 当前版本逐字节相同。

```bash
python3 scripts/android/make_model_set.py --models android/models --trees <两个树模型所在目录> --out ~/ba-android-models
python3 scripts/android/publish_android_models.py --from ~/ba-android-models   # 用节点钥匙；先传文件，最后把它设成当前版本
```

调试版没下载过模型时，也会用 adb 推到 `<外部文件>/models` 的一套（只给测试用）；正式版只用下载的。

## 在模拟器上看界面

无窗口模拟器的截图是黑的。调试版 App 收到广播会把自己的窗口画成图（视频画面和弹出的底部面板画不出来）：

```bash
adb shell am broadcast -a dev.llmat.badmintonanalysis.SNAP --es name home
adb pull /sdcard/Android/data/dev.llmat.badmintonanalysis/files/snaps/home.png
```

整段分析：`AnalysisTest`（参数 video、models fp16|fp32、stop_after_s）只跑分析；`OutputsTest` 接着剪视频和截图。
测试用的模型用 adb 推到 `<外部文件>/models/`（App 自己下载的在内部存储，测试也可以先让 App 下载一次）。

## 进度

| 步 | 内容 | 状态 |
|---|---|---|
| 1 | 工程骨架；AnalysisKit 进 App，App 内跑黄金数据自检 | 完成 |
| 2 | 三个模型的 LiteRT 调用（NPU → GPU → CPU） | 完成；模拟器只有 CPU |
| 3 | 分析流水线、断点续跑、后台运行 | 完成；模拟器上从相册选片到出结果走通，暂停/继续接着上次的帧 |
| 4 | 视频输出 | 完成：full.mp4（720p）、rallies.mp4、longest.mp4、逐拍片段、封面和球员图 |
| 5 | 界面 | 完成，和 iPhone 深色界面同样的页面；简体/English/繁體 |
| 6 | 模拟器上整段跑，和 iPhone/Mac 对比 | 完成，见下面「第 6 步结果」 |

### 第 2 步结果（模拟器，CPU 4 线程，clip.mov 的 4 帧 18 人 + 2 个找球窗口）

和 Mac 上 onnxruntime / PyTorch 的 float32 结果比：

| 模型文件 | 人数 | 框最大差 | 关键点最大差 | 找球热图最大差 | 球的位置 |
|---|---|---|---|---|---|
| fp32 | 全部一致 | 0.0001 px | 0.0001 px | 0.0002 | 16/16 相同 |
| fp16 | 全部一致 | 0.06 px | 0.87 px | 0.0006 | 16/16 相同 |

模拟器上的速度（没有意义，只是参考）：检测 + 骨架约 0.3 秒/帧，TrackNet 约 2 秒/次（2 个窗口）。真机 NPU
的数字见 PHASE0.md §2。NPU（高通、联发科）和 GPU 要再加 LiteRT 的加速器包，没有真机测不了，现在找不到加速器时
会自动退回 CPU。

### 第 6 步结果（模拟器，CPU 4 线程，fp16 模型）

对比用 `scripts/android/compare_results.py`。iPhone 的参考结果是 12 月 8 日 App 的自测（那时回合还是按跑动切的，
后来改成「回合只有一套」按击球切），Mac 的是 11 月的；所以回合起止和跑动距离没法直接比，找球、击球可以比。

**clip.mov**（40 秒 1080p60 双打）

| | iPhone | 安卓 | Mac |
|---|---|---|---|
| 有球的帧 | 1019 | 1020 | 1018 |
| 找球和 iPhone 比（同一帧都有球、相差 ≤5 像素） | — | 992/998 | 930/942 |
| 击球 | 20 | 17 | 19 |
| 击球和 iPhone 对得上（±3 帧） | — | 15，类型相同 11 | 15，类型相同 5 |
| 回合（按击球切） | — | 4 个（判出 3 个） | — |

- 安卓的帧号和 Mac 一样，iPhone 的晚 1 帧。
- 对不上的：iPhone 的 449/468/497（安卓在这段只认出 457 一拍）和结尾 2335/2368（安卓、Mac 都没有）；安卓多 684 一拍。
- 击球类型和 Mac 差得多是 Mac 默认开了物理模型；和 iPhone 比 11/15 相同（fp16 骨架有小差别，BST 很敏感）。

**IMG_0971 前 15 秒**（4K60 双打，有人工标注）

| | 人工 | Mac（11 月） | 安卓 |
|---|---|---|---|
| 有球的帧 | 783 | 715 | 709 |
| 和人工相差 ≤15 像素 | — | 658/660 | 646/662 |
| 位置差的中位数 | — | 3.0 像素 | 5.7 像素 |
| 击球（人工 14 拍）对得上（±3 帧） | — | 14 | 8（另有 2 拍差 7–9 帧，漏 3 拍、多 3 拍） |

4K 上找球的 1 格热图是 7.5 像素，5.7 像素的差在 1 格以内（fp16 和缩图方式不同）。击球少对上的几拍要用现在的
iPhone 版跑同一段才能分清是安卓的问题还是新旧版本的差别（Mac 结果是 11 月的旧版）。

**模拟器上的时间**（没有 NPU/GPU，只是参考；真机见 PHASE0.md 的 AI Hub 测速）

| | clip.mov 1080p 40 秒 | 4K 15 秒 |
|---|---|---|
| 逐帧分析 | 71 分钟（0.6 帧/秒） | 30 分钟（0.5 帧/秒） |
| 每帧：TrackNet / 检测 / 骨架 | 1758 / 1319 / 358 ms | 1947 / 1515 / 438 ms |
| 解码（4K 硬解进 BGR） | 43 ms | 131 ms |
| 收尾（统计、报告） | 3 秒 | 3 秒 |
| 全程/回合/最长回合视频 | 64 / 83 / 71 秒 | — |

**这一步修的问题**
- iPhone 拍的 .mov 帧率算成了 60（应是 59.88）：数帧前先跳到 0 秒会数到 0 帧，退回用了标称帧率。现在从头数全部帧，
  和 Mac（avg_frame_rate）、iPhone（nominalFrameRate）一样。影响所有时间（40 秒差 0.08 秒）。
- 跑位页的配合小图，没改名的球员显示号码（iPhone 上显示的是「球」字，同样的问题，没改 iOS）。

**还没做 / 差别**
- HDR 录像不支持（会提示用 SDR）；iPhone 会转 SDR。
- NPU/GPU 加速器包没加：没有真机测不了，现在全用 CPU。
- 分析中的进度文字（标定、逐帧那几行）来自 Swift，只有中文；界面别的部分有英文和繁体。
- 没有预计时间（iPhone 的 Pace）、服务器 AI 报告、登录、重新分析（要重新选原片）。
- 安装包里 native 库约 101 MB（Swift 运行库 + LiteRT + OpenCV 等），以后可以按 ABI 拆、去符号。
