# Android 可行性：第 0 步

2026-12-12，Mac（M5）上做。iOS App、项目 `.venv`、Mac 处理节点都没动。

一句话：三个模型都能用 litert-torch 转成 TFLite，转换前后结果一致。AnalysisKit 不用改源代码，就能用官方的 Swift SDK for Android 编译，在 Android 15 arm64 模拟器上测试全部通过，包括两段真实录像的标定和找球金标准。还缺高通真机测速（等 AI Hub token）。

## 1. 模型转换（`scripts/android/convert_models.py`）

环境：独立 venv `.venv-android`（Python 3.12，torch 2.14.1，litert-torch 0.11.1，ai-edge-litert 2.4.1，onnx2torch 1.5.15，onnxruntime 1.31.1，qai-hub 0.60）。
用的是 App 默认的三个模型，和 App 的输入完全一样：

| 模型 | 来源 | 输入 → 输出 |
|---|---|---|
| TrackNet | 微调的 tracknet-ft-v1（TrackNet_best.pt，sha256 a16e9641…），一次 2 窗 | (2,27,288,512) → (2,8,288,512) |
| YOLOX-m | Megvii COCO yolox_m.onnx，加上解码，SPP 池化串成 5×5（和 App 的 Core ML 模型一样） | (1,3,640,640) → boxes (1,8400,4)、scores (1,8400,80) |
| RTMPose-m | body7 256×192，batch 1 和 4 | (n,3,256,192) → simcc_x (n,17,384)、simcc_y (n,17,512) |

测试帧取自真实录像 `clip.mov`（PERFTEST 里那段 1080p 双打）：
- TrackNet：两个 8 帧窗口，选的是模型看到球最多的位置（16 帧都有球）。
- YOLOX：3 帧。
- RTMPose：用检测框裁出的 4 个人（是简化的裁法，只用来给模型喂真实画面）。

基准是 PyTorch fp32。ONNX 模型先用 onnx2torch 转成 PyTorch，做法和 `coreml_native.convert` 一样。TFLite 在 Mac CPU 上跑（XNNPACK，4 线程）。

| 模型 | 格式 | 大小 | 最大误差 / 平均误差（输出最大值） | 结果有没有变 | Mac CPU |
|---|---|---|---|---|---|
| TrackNet | ONNX | 43 MB | 5e-6 | — | — |
| | tflite fp32 | 43 MB | 4e-6 / 3e-8（0.70） | 16 帧球心位置全部相同，>0.5 的像素一个没变 | 263 ms |
| | tflite fp16 | 22 MB | 9e-4 / 5e-6 | 球心位置全部相同，297 个 >0.5 像素里变了 1 个 | 320 ms |
| YOLOX-m | ONNX | 97 MB | 6e-3（框坐标，最大 894） | — | — |
| | tflite fp32 | 97 MB | 5e-3 / 9e-5；分数 7e-6 | 得分 >0.3 的候选框完全相同，框坐标差 <0.0001 px | 61 ms |
| | tflite fp16 | 48 MB | 框 2.6 px / 0.03；分数 2.5e-3 | 候选框完全相同，人身上的框差 <0.01 px | 55 ms |
| RTMPose-m b1 | tflite fp32 | 52 MB | 6e-6 / 1e-6 | 关键点全部相同 | 6 ms |
| | tflite fp16 | 26 MB | 3e-3 / 4e-4 | 102 个点里 3 个差 0.5 px（相差一格 simcc） | 16 ms |
| RTMPose-m b4 | tflite fp32 | 52 MB | 7e-6 / 1e-6 | 全部相同 | 17 ms |
| | tflite fp16 | 26 MB | 6e-3 / 3e-4 | 204 个点里 12 个差 0.5 px | 17 ms |

（ONNX 这一行是 ONNX Runtime 和 PyTorch 的差别。YOLOX 和 RTMPose 的 ONNX 就是 App 拿去转 Core ML 的那个文件：batch 已固定，SPP 已串好。）

- **所有算子都是 TFLite 内置算子**，没有 Flex/自定义算子：Conv2D、MaxPool、Resize、Logistic、Mul、StridedSlice、FullyConnected、Mean 等。fp16 版本是把权重存成 fp16，前面加 DEQUANTIZE。CPU 上会先还原成 fp32 再算，所以不会更快；GPU/NPU 会直接用 fp16 算。
- fp16 带来的差别和 iPhone 上 Core ML fp16 的差别是同一个量级（iPhone 本来就用 fp16）。
- 转换时遇到的坑，都已经在脚本里绕过去了：
  1. onnxruntime 1.32 新加了把 Slice+Concat 合成 SpaceToDepth 的优化，onnx2torch 不认识这个算子，所以把 onnxruntime 锁在 1.31.1，和主 venv 一样。
  2. onnx2torch 生成的 Slice/Reshape/Resize 把形状参数当成运行时的张量传进去，torch.export 会报「数据依赖」错误（GuardOnDataDependentSymNode，或 .numpy() on tensor subclass）。脚本里加了一步，把这些常量参数直接写成 Python 数字（`bake_constants`），YOLOX 15 处，RTMPose 1 处。改完后 fp32 输出和改之前逐位一致（误差还是 1e-6 量级）。
- 转换出来的文件在 `android/models/`（几百 MB，没进 git），数字在 `android/models/convert_report.json`。重新生成用：
  `.venv-android/bin/python scripts/android/convert_models.py --video ~/codebase/ba-app-test/clip.mov`

## 2. 高通 AI Hub（`scripts/android/aihub_profile.py`）

`~/.qai_hub/client.ini` 还没有，所以**还没测**。脚本已经写好，**还没在 AI Hub 上跑过**：设备名的匹配、quantize 的参数第一次真跑时可能要小修。

- token 由你自己配置（别发在聊天里）：`.venv-android/bin/qai-hub configure --api_token <token>`
- 先 `--list-devices` 看看设备名能不能对上，再正式跑：
  `.venv-android/bin/python scripts/android/aihub_profile.py --video ~/codebase/ba-app-test/clip.mov`
- 芯片：Snapdragon 8 Elite Gen 5、8 Elite、8 Gen 3、7 Gen 4。
- 测法：
  - qnn_float、tflite_float：AI Hub 把 ONNX 编译成 QNN 或 TFLite，float。
  - litert_fp16：我们自己用 litert-torch 转出的 fp16 tflite，原样拿去测。
  - qnn_w8a16、tflite_w8a16：用真实帧校准，int8 权重、int16 激活。
- 输出：每个模型每种测法的 ms、峰值内存，每层跑在 NPU、GPU 还是 CPU，写到 `android/aihub_results.{json,md}`。

## 3. Swift for Android：AnalysisKit

- 工具链：swiftly 1.x 装了 Swift 6.4.3 开源工具链，在 `~/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain`。没改 shell 配置，系统默认的 swift 还是 Xcode 的 6.4.2，所以 iOS 编译不受影响。
- 装了 Swift SDK for Android 6.4.3，sha256 和 swift.org 公布的一致，在 `~/Library/org.swift.swiftpm/swift-sdks/`。
- NDK：Homebrew 的 android-ndk 30（r30），配了 `setup-android-sdk.sh`。JDK 用 Homebrew 的 openjdk@21（keg-only，不影响系统）。
- 编译命令：
  ```
  ANDROID_NDK_HOME=/opt/homebrew/share/android-ndk \
  ~/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain/usr/bin/swift build \
    --swift-sdk aarch64-unknown-linux-android28 -c release [--build-tests]
  ```
- 结果：
  - **库（release）不改源代码，一次编译通过**，32 秒，产物是 aarch64 ELF 的 libAnalysisKit.a。
  - 测试也能编译。只改了一处测试代码：`FastPathTests.swift` 里用了 `exp(Float)`。Darwin 上 Foundation 会顺带提供它，Android 上要另外 `import Android`。加了 `#if canImport(Android)`，iOS 和 macOS 不受影响。编出了 `AnalysisKitTests.so` 和 test-runner。
- **模拟器上的测试（2026-12-13，用户同意了 Android SDK 许可）**：
  - 模拟器配置：sdkmanager 装了 emulator、platform-tools、`system-images;android-35;aosp_atd;arm64-v8a`，建了 AVD `ba-ak`（Android 15，arm64-v8a，无窗口）。
  - 运行方式：把 debug 的 test-runner、AnalysisKitTests.so、两个资源 bundle、Swift 运行库和 NDK 的 libc++_shared.so 推到 `/data/local/tmp/ak`，用 `LD_LIBRARY_PATH=.` 直接跑。
  - **全部测试：65 个，0 失败，9 个跳过，用时 88 秒。** 跳过的和 Mac 上一样：7 个要真实录像的金标准目录（环境变量），1 个只认 Apple Silicon 上导出的 numpy argsort 结果，1 个是测速。
  - **真实录像金标准**：用当前代码重新导出了两段录像，在模拟器上补跑：
    - 自动标定：`export_golden.py autocal-real`，IMG_8923_stab 和 jay_cdl_stab 各 6 个时间点。**通过**：12 个点里 11 个标记点误差 0.000 px，置信度差 1e-10 量级；jay_cdl 的 141.7 s 那个点误差 0.010 px，置信度差 3e-7，在容差内。在模拟器上跑的是 debug 版，每个点约 40 秒，不能代表真机速度。
    - 找球后续：`export_golden_shuttle.py real`，jay_cdl，包括击球、截片段、击球类型、回合得分。**通过。**
  - 所以 CLapack 走空实现，对这两段录像的标定结果没有影响：拟合直线的符号问题没有在结果里出现。不过这只是两段录像，不能保证所有录像都一样。
- CLapack：只在 Apple 平台上连 Accelerate 的 dgesdd。在 Android 上（和 Linux 一样）走 `#else` 分支，返回 0，调用方改用自己算的特征向量。所以 Android 上拟合直线的**方向符号可能和 iPhone、numpy（macOS）不同**。想做到逐位一致，Android 需要一个 LAPACK：
  - 交叉编译 reference LAPACK 或 OpenBLAS 的 dgesdd，静态链接。
  - 要先确认它给出的符号和 Accelerate 一样。不一样的话，就在调用处把符号统一，例如让第一个非零分量为正。但这会改变 iOS 的结果，所以只能在 Android 分支里做。
  - iOS 的行为没有改动。
- 包体积：
  - AnalysisKit 用了 `NSRegularExpression`、`String(format:)`、`JSONSerialization` 和 `Bundle.module`，所以要带完整的 Foundation。
  - 这样 aarch64 上的 Swift 运行库大约 70 MB（未压缩）：libswiftCore 11 MB、FoundationEssentials 10 MB、_FoundationICU 44 MB 等，APK 压缩后会小很多。
  - 以后把这几处换成 FoundationEssentials 能用的写法，可以省掉 ICU 和 Foundation 大约 50 MB。

## 下一步

1. 你配好 AI Hub token → 跑 `aihub_profile.py`，补上真机数字（第 2 节）。
2. 补其余真实录像金标准（match、review、technique、coach）：需要同一段录像的完整 Mac 分析输出，这次没导出。
