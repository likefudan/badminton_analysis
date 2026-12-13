# Android 可行性：第 0 步

2026-12-12，Mac（M5）上做。iOS App、项目 `.venv`、Mac 处理节点都没动。

一句话：三个模型都能用 litert-torch 转成 TFLite，转换前后结果一致。AnalysisKit 不用改源代码，就能用官方的 Swift SDK for Android 编译，在 Android 15 arm64 模拟器上测试全部通过，包括两段真实录像的标定和找球金标准。高通真机测速也做了，见第 2 节：8 Elite Gen 5 浮点模型的速度约为 iPhone 16 Pro Max 的 1.4 倍，8 Gen 3 约 0.8 倍，7 Gen 4 只能用 8 位量化模型。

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

## 2. 高通 AI Hub 真机测速（2026-12-13）

token 是你自己配置的。脚本是 `scripts/android/aihub_profile.py`，结果在 `android/aihub_results.{json,md}`，其中 md 里是全部 94 个组合的明细。第一次正式跑时等结果的进程中断了，后来用 `--collect` 收回了已经跑完的任务。另外有两个补测脚本：`aihub_w8a8.py` 和 `aihub_accuracy.py`。

### 用到的设备
- 8 Elite Gen 5：Galaxy S26
- 8 Elite：Galaxy S25
- 8 Gen 3：Galaxy S24
- 7 Gen 4：高通参考机 QRD

### 名词说明
- **NPU**：高通的神经网络加速器。
- **QNN**：高通自己的运行库。
- **TFLite**：Google 的通用运行库。
- 每个模型都试了几种跑法：
  - 浮点：qnn 和 tflite，由 AI Hub 编译。
  - litert_fp16：我们自己用 litert-torch 转出的 fp16 模型。
  - 量化：w8a16 是 8 位权重、16 位中间结果；w8a8 是全部 8 位。量化都用 clip.mov 的真实帧校准。

### 每个模型单独跑一次的时间（AI Hub 测的中位数，ms）

| | 8 Elite Gen 5 | 8 Elite | 8 Gen 3 | 7 Gen 4 | iPhone 16 Pro Max（神经引擎） |
|---|---|---|---|---|---|
| TrackNet 一次 2 窗，浮点 | **24.7**（qnn）/ 24.8（tflite）/ 25.0（litert） | 32.4 | 41.6 | 373（掉到 GPU） | 30.1 |
| TrackNet w8a16（qnn） | **17.1** | 24.2 | 30.1 | 失败 | — |
| TrackNet w8a8 | 8.6（qnn）/ 7.3（tflite） | — | — | **30.8**（tflite） | — |
| YOLOX-m 浮点 | **5.4**（qnn）/ 6.3（litert）/ 23.9（tflite） | 7.2 | 9.5 | 102（掉到 GPU） | 7.5 |
| YOLOX-m w8a16（qnn） | **3.9** | 5.0 | 6.8 | 失败 | — |
| YOLOX-m w8a8 | 2.0（qnn）/ 9.3（tflite） | — | — | **13.2**（tflite） | — |
| RTMPose-m 1 人 浮点 | 0.69 | 0.79 | 0.96 | 12.7（掉到 GPU） | 1.0 |
| RTMPose-m 4 人 浮点 | **2.0** | 2.4 | 3.0 | 33.9（掉到 GPU） | 4.5 |
| RTMPose-m 4 人 w8a16（qnn） | 1.6 | 1.9 | 2.7 | **4.9** | — |
| RTMPose-m 4 人 w8a8 | 0.8（qnn）/ 0.9（tflite） | — | — | 2.6（qnn）/ 3.2（tflite） | — |

（只测了需要的组合：w8a8 只在 8 Elite Gen 5 和 7 Gen 4 上测，RTMPose 的 w8a8 只测了 4 人版。）

### 各层跑在哪里
- **8 Elite Gen 5、8 Elite、8 Gen 3**：三个模型的浮点和 w8a16 版本，**全部层都在 NPU 上**，一层也没有退回 GPU/CPU。
- **7 Gen 4**：
  - 这块芯片的 NPU（Hexagon v73）不支持 fp16。设备属性里没有 htp-supports-fp16，而 8 系列都有。
  - 所以浮点模型要么跑不起来，要么掉到 GPU：
    - QNN 浮点版在 composeGraphs 这一步失败。
    - TFLite 浮点版大部分层在 GPU 上，比如 YOLOX 有 350 层在 GPU，速度慢 10 倍以上。
  - 7 Gen 4 只能用量化模型：
    - **TFLite w8a8 全部在 NPU 上**（RTMPose 有 4 层除外）。
    - QNN 只有 RTMPose 能跑。TrackNet 和 YOLOX 的 QNN DLC 在 7 Gen 4 上同样在 composeGraphs 失败，原因没查。
- **TFLite w8a16 在所有芯片上都编译失败**。报错是 TFLite 的输入量化层不能输出 uint16，所以 w8a16 只能走 QNN。

### w8a16 准不准（S26 上实际跑，和 PyTorch fp32 比，用 clip.mov 的真实帧）

| | QNN 浮点（NPU 上用 fp16 算） | QNN w8a16 |
|---|---|---|
| TrackNet | 16 帧球心位置全部相同；>0.5 的像素 297 个里变了 1 个 | 球心最多差 **1 px**（288×512 的热图上）；变了 11 个像素 |
| YOLOX-m | 人身上的框差 ≤0.37 px；3 帧里有 1 帧，有 2 个接近 0.3 门槛的候选框翻了 | 人身上的框差 ≤0.53 px；翻的候选框和浮点版是同样那 2 个 |
| RTMPose-m 4 人 | 关键点最多差 **5.5 px**，204 个点里 171 个有变化 | 最多差 8 px，191 个有变化 |

- RTMPose 在高通 NPU 上用 fp16 跑，差别比在 Mac CPU 上用 fp16 跑大得多（Mac 上最多差 0.5 px）。iPhone 神经引擎上也有类似的问题，见 memory 里「神经引擎导致的差别」。要用的话，得先拿真实录像看看对击球判断和动作分析有没有影响。
- TrackNet 用 w8a16 只差 1 px，在找球的误差范围以内。值得考虑，速度快 30%。
- w8a8 的准确度**没测**。7 Gen 4 只能用 w8a8，上线前必须先测。

### 粗算的整帧速度
算法：只算模型时间，假设 NPU 一次只跑一个模型，和 iPhone 一样。每帧算 TrackNet 0.5 次（一次 2 窗）+ 检测 1 次 + 4 人骨架 1 次。iPhone 按同样的算法、用它单独跑每个模型的时间算。这不是 App 实际能跑到的帧率，实际还要加上解码、排队和发热降频，只用来比较几款芯片之间的快慢。

| | 每帧模型时间 | 上限帧率 | 和 iPhone 16 Pro Max 比 |
|---|---|---|---|
| iPhone 16 Pro Max | 15.1 + 7.5 + 4.5 = 27.1 ms | 37 帧/秒 | 1.00 |
| 8 Elite Gen 5 浮点（qnn） | 12.3 + 5.4 + 2.0 = 19.7 ms | 51 帧/秒 | **1.37 倍** |
| 8 Elite Gen 5 w8a16 | 8.6 + 3.9 + 1.6 = 14.1 ms | 71 帧/秒 | 1.92 倍 |
| 8 Elite 浮点 | 16.2 + 7.2 + 2.4 = 25.8 ms | 39 帧/秒 | 1.05 倍 |
| 8 Gen 3 浮点 | 20.8 + 9.5 + 3.0 = 33.3 ms | 30 帧/秒 | 0.81 倍 |
| 7 Gen 4 w8a8（tflite） | 15.4 + 13.2 + 3.2 = 31.8 ms | 31 帧/秒 | 0.85 倍（准确度没测） |
| 7 Gen 4 浮点 | 186 + 102 + 34 = 322 ms | 3 帧/秒 | 不能用 |

### 结论
1. **8 Elite Gen 5 和 8 Elite 浮点就能达到或超过 iPhone 16 Pro Max，8 Gen 3 大约是它的八成**，三个模型都完整跑在 NPU 上。
2. 运行库选 QNN 或 litert-torch 转出的 TFLite，在 NPU 上一样快。只有 YOLOX 用 AI Hub 转的 TFLite 浮点版慢了 3–4 倍，原因没查，所以 YOLOX 不用它，用 QNN 或我们自己转的 litert 版。
3. 7 Gen 4 这一档（中端，NPU 没有 fp16）必须用 8 位量化模型。速度够用，大约 iPhone 的 0.85 倍，但准确度要先验证。
4. RTMPose 在 NPU 上 fp16 的误差偏大，接到 Android 之前要先在真实录像上比一比结果。
5. 首次加载模型要 0.4–3.4 秒（QNN w8a16 最慢）。可以像 iPhone 一样在后台预先加载。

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

1. 拿 RTMPose 在 NPU 上 fp16 的输出和 w8a8 的输出，在真实录像上跑完整分析，和 Mac 的结果比较。
2. 补其余真实录像金标准（match、review、technique、coach）：需要同一段录像的完整 Mac 分析输出，这次没导出。
