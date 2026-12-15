# 安卓版 App

和 iPhone 版一样：不登录，录像只在手机上分析，不上传。方案见 [PHASE0.md](PHASE0.md)。

| 部分 | 在哪 | 说明 |
|---|---|---|
| 界面、视频解码和剪辑、后台运行 | `app/`（Kotlin + Jetpack Compose） | |
| 分析逻辑 | `../ios/AnalysisKit`（原样复用） | 用 Swift SDK for Android 编译 |
| JNI 层、模型调用 | `native/`（Swift 包 BANative） | 一个入口 `Native.call(方法, JSON)`；模型用 LiteRT 的 C API |
| 模型 | `.tflite`（`scripts/android/convert_models.py`） | 现在用 adb 推到模拟器；以后从 R2 下载（要先经你同意再发布） |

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

## 在模拟器上看界面

无窗口模拟器的截图是黑的。调试版 App 收到广播会把自己的窗口画成图（视频画面和弹出的底部面板画不出来）：

```bash
adb shell am broadcast -a dev.llmat.badmintonanalysis.SNAP --es name home
adb pull /sdcard/Android/data/dev.llmat.badmintonanalysis/files/snaps/home.png
```

整段分析：`AnalysisTest`（参数 video、models fp16|fp32、stop_after_s）只跑分析；`OutputsTest` 接着剪视频和截图。
模型现在用 adb 推到 `<外部文件>/models/`；`scripts/android/make_model_set.py` 按下载要的样子排好一套（发布到服务器要先经你同意）。

## 进度

| 步 | 内容 | 状态 |
|---|---|---|
| 1 | 工程骨架；AnalysisKit 进 App，App 内跑黄金数据自检 | 完成 |
| 2 | 三个模型的 LiteRT 调用（NPU → GPU → CPU） | 完成；模拟器只有 CPU |
| 3 | 分析流水线、断点续跑、后台运行 | 完成；模拟器上从相册选片到出结果走通，暂停/继续接着上次的帧 |
| 4 | 视频输出 | 完成：full.mp4（720p）、rallies.mp4、longest.mp4、逐拍片段、封面和球员图 |
| 5 | 界面 | 完成，和 iPhone 深色界面同样的页面；简体/English/繁體 |
| 6 | 模拟器上整段跑，和 iPhone/Mac 对比 | |

### 第 2 步结果（模拟器，CPU 4 线程，clip.mov 的 4 帧 18 人 + 2 个找球窗口）

和 Mac 上 onnxruntime / PyTorch 的 float32 结果比：

| 模型文件 | 人数 | 框最大差 | 关键点最大差 | 找球热图最大差 | 球的位置 |
|---|---|---|---|---|---|
| fp32 | 全部一致 | 0.0001 px | 0.0001 px | 0.0002 | 16/16 相同 |
| fp16 | 全部一致 | 0.06 px | 0.87 px | 0.0006 | 16/16 相同 |

模拟器上的速度（没有意义，只是参考）：检测 + 骨架约 0.3 秒/帧，TrackNet 约 2 秒/次（2 个窗口）。真机 NPU
的数字见 PHASE0.md §2。NPU（高通、联发科）和 GPU 要再加 LiteRT 的加速器包，没有真机测不了，现在找不到加速器时
会自动退回 CPU。
