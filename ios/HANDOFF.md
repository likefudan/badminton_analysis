# iPhone App 交接文档（Badminton Analysis）

写于 2026-12-08，来自线程「把分析网站做成 iPhone app」。每个任务（T0–T5）由一个新线程来做，按下面的步骤和验收标准完成，做完开 PR。

## 用户已经定下的事

- 做**全原生 iPhone App**，分析在**手机上本地完成**（不是网页套壳，也不是只上传给 Mac 的瘦客户端）。
- 要**上架 App Store**。
- App 名称：**Badminton Analysis**。Bundle ID：**`dev.llmat.badmintonanalysis`**。
- 用户的手机：iPhone 16 Pro Max（A18 Pro），装的是最新 iOS。Mac 是 M5，正在装 Xcode。
- 回复用户用中文；开始新阶段前先和用户确认方向（项目记忆 user-prefs）。
- 网站和后端：https://ba.llmat.dev（Cloudflare Worker，代码在 `cloud/`）。Mac 处理节点是 `badminton node`。

## 现在的状态

- 分支 `claude/project-thread-xxq49d` 上有 `ios/`：一个手写的 Xcode 工程（`objectVersion 77`，用文件夹同步组，往 `ios/BadmintonAnalysis/` 里放文件不用改 pbxproj）和第 0 步的测速 App。**还没有在 Mac 上编译过。**
- `ios/scripts/copy_models.sh` 把 Mac 上已经转好的 Core ML 模型（`~/.cache/badminton/*det_fp16*`、`*pose_fp16_b{1,2,4}*`、`tracknetv3_*_fp16_*`）拷进 App。模型不进 git。
- 工程设置：iOS 18.0 起，Swift 5 模式，只支持 iPhone、竖屏，`COREML_CODEGEN_LANGUAGE = None`（代码里用 `MLModel(contentsOf:)` 加载，不用 Xcode 自动生成的类），`DEVELOPMENT_TEAM` 为空（第一次在 Xcode 里选）。

## 所有线程通用

- 编译、装机、跑模型都必须在用户的 Mac 上做（云端容器编译不了 iOS）。要用 Mac 的线程按项目记忆的规定开 Remote Control：先在项目聊天里发一行，再用那条消息开线程；Mac 上的自动模式不接受转述的批准，要用户在那个线程里亲口说。仓库在 Mac 的 `~/codebase/badminton_analysis`。
- 不依赖 Apple 框架的纯 Swift 逻辑放进 Swift Package `ios/AnalysisKit`，这样云端 Linux 容器也能跑 `swift test`（需要先装 Linux 版 Swift 工具链）。用到 Core ML、AVFoundation、Accelerate 的部分只能在 Mac 上测。
- **搬 Python 代码的方法：金标准对比。** 先在 Mac 上用 Python 管线对 2–3 段真实录像（单打 1 段、双打 1–2 段，比如 IMG_0971、IMG_1069）把每一步的中间结果导出成 JSON 或二进制（骨架 npz、标定、跟踪、球的 CSV、击球 JSON），放到 Release 资源或 Mac 的固定目录，不进 git。Swift 版对同样的输入必须算出同样的结果（给出容差），测试里逐步对比。不要凭理解重写算法。
- 合 PR：用户允许 Claude 用管理员权限自己合（项目记忆）。合之前自己审一遍。

---

## T0 测速（先做，1–2 天，需要 Mac）

目的：拿到真机速度，决定手机上用什么分辨率分析、模型放在 GPU 还是神经引擎、能不能后台跑。

1. Mac 上：`git fetch && git checkout claude/project-thread-xxq49d`，运行 `ios/scripts/copy_models.sh`。没有缓存模型的话，先对任意一段录像跑一次 `badminton analyze`（coremlnative）。
2. 用 `xcodebuild -project ios/BadmintonAnalysis.xcodeproj -scheme BadmintonAnalysis -destination 'generic/platform=iOS' -allowProvisioningUpdates DEVELOPMENT_TEAM=<Team ID> build` 编译，修好所有编译错误（代码是在没有 Xcode 的环境里写的）。Team ID 可以从 `security find-identity -v -p codesigning` 或 Xcode 里拿到，拿到后写进 pbxproj 的 `DEVELOPMENT_TEAM`。
3. 让用户用数据线连上 iPhone，打开「开发者模式」，用 Xcode 运行装机（或者 `xcrun devicectl device install app`）。
4. 让用户依次点：「1. 测每个模型」→「2. 持续测试」选 5 分钟 →「3. 从相册选录像」选一段 4K60 球场录像 →「复制全部结果」，把结果贴回线程。
5. 把结果写成表格回复用户，并写进项目记忆 `ios-app-research.md`。要回答的问题：
   - 每个模型最快的计算单元，以及中位数耗时。
   - 持续 5 分钟后的帧率，以及 10 分钟录像需要几分钟。
   - 4K 解码速度。如果模型才是瓶颈，再测 1080p 或者「先缩小再进模型」的方案。
   - 建议：是否需要降低帧率（比如 60→30 帧检测骨架、TrackNet 仍然逐帧），并说明会影响哪些统计。
6. 验收：App 能装到用户手机上，有真机数据，项目记忆已更新。开 PR「iOS：测速 App」。

## T1 后端：给 App 用的登录和接口（只改 `cloud/`，不需要 Mac，可以和 T0 同时做）

现在 Google 登录只有网页 OAuth 回调加 cookie（`cloud/src/team.ts` 里的 `googleStart`/`googleCallback`/`identify`），Bearer 只认 `ACCESS_TOKEN` 和 `NODE_TOKEN`。App 需要：

1. **`POST /api/v1/auth/apple`**：收 App 里「通过 Apple 登录」拿到的 `identityToken`，用 Apple 的 JWKS（`https://appleid.apple.com/auth/keys`）**验签名**，并检查 `iss`、`aud = dev.llmat.badmintonanalysis`、`exp`、nonce。注意：Apple 可能给的是中继邮箱，而且只在第一次登录时给名字，所以 users 表需要一个 `apple_sub` 列（新建 D1 迁移），用 sub 来认人。
2. **`POST /api/v1/auth/google/native`**：收 GoogleSignIn iOS SDK 拿到的 `idToken`，用 Google 的 JWKS **验签名**（这和网页回调不一样：token 是客户端交上来的，必须验签），`aud` 是新建的 iOS OAuth 客户端 ID（要让用户在 Google Cloud Console 里建，记成新的 secret 或 var）。
3. 两个接口都复用现在的用户、角色、待批准流程，返回一个**App 用的会话令牌**（随机 32 字节，库里只存哈希，有效期比如 90 天，可以续期），App 放在 Keychain 里，用 `Authorization: Bearer` 带上。`identify()` 里加上对这种令牌的识别，权限和 Google 网页会话完全一样。图片和视频也走 Bearer，App 用 URLSession 可以带头，不需要 cookie。
4. **`DELETE /api/v1/me`**：删除账号（App Store 5.1.1(v) 要求在 App 里能删）。删除用户行、会话、上传的录像和结果；标注记录改成匿名。超级管理员不能删自己，要返回明确的错误。
5. **App 在手机上分析完、上传结果的接口**：建一条录像记录但不上传原片（比如 `POST /videos` 带 `{source:"device"}`），然后用现有的 `results/<name>`（大文件用 multipart）上传结果文件，状态直接变成 done。这样网页和球友也能看到手机分析的结果。
6. 测试：照现有的 `cloud/test` 写，用假的 JWKS 签 token。部署方式按 `cloud/README.md` 和项目记忆 `cloud-deploy-status.md`。
7. 验收：测试通过，已部署，在 PR 里写清楚接口文档（给 T2 用）。

## T2 App 外壳（需要 Mac，依赖 T1）

1. 代码结构：`App/`（入口、路由）、`API/`（`APIClient`，async/await，Bearer，错误中文提示）、`Auth/`（Apple 登录用 AuthenticationServices；Google 登录用 GoogleSignIn-iOS 的 SPM 包；令牌存 Keychain）、`Upload/`、`Results/`。测速页面保留在「设置 → 开发者」里。
2. 登录页：「通过 Apple 登录」和「用 Google 登录」两个按钮。待批准的用户显示「等管理员批准」。角色显示和网站一样（普通用户、标注员、管理员、owner，见项目记忆 site-roles）。
3. 录像列表：`GET /videos`，下拉刷新，显示状态（上传中、排队、处理中、完成、失败）和处理进度。
4. 结果页（原生）：照网站的 6 个标签做（数据概览、逐拍分析、跑位分析、AI 报告、视频、处理），数据来自 `results/review.summary.json` 等文件。卡片是 PNG，直接显示；视频用 AVPlayer 播 `results/*.mp4`（带 Bearer 头需要 `AVURLAsset` 的 `AVURLAssetHTTPHeaderFieldsKey`）。球员名字可以编辑（owner）。
5. 上传给 Mac（给「能用 Mac 分析」的用户，也作为手机分析不了时的后备）：用 PhotosPicker 加 `preferredItemEncoding: .current` 拿原片（不转码）；用**后台 URLSession**（`URLSessionConfiguration.background`）按现有的 `/videos` → `parts/N` → `complete` 流程分片上传，每片写成临时文件用 `uploadTask(with:fromFile:)` 发出去，锁屏和切到后台也能继续。按 `partSize`（`/me` 会返回）切片。支持多选并保持顺序（网站 PR #76 的逻辑）。
6. 本地通知：上传完成、处理完成。（推送需要 APNs，放到以后。）
7. 验收：用户在手机上用 Apple 登录和 Google 登录都能进去；锁屏状态下能传完一段 4K 录像；结果页能看到已有录像的全部 6 个标签。

## T3 手机上分析「人」（需要 Mac，最大的一块，可以拆成两三个 PR）

进度（2026-12-08，线程「在 iPhone 上分析球员」）：第 1 步和第 5 步已完成——`scripts/export_golden.py` 和 `ios/AnalysisKit`（纯 Swift：球场和镜头、检测和骨架的前后处理、选球员、跟踪、跑动、站位、颜色特征、`PeopleAnalysis` 外层），在 Linux 上和 Python 的金标准逐步对比全部一致（见 `ios/AnalysisKit/README.md`）。检测和骨架隔一帧（和 Mac 一样，用户已确认）。

进度（2026-12-08，第二部分，PR「在手机上分析球员」）：第 2、3、6 步和第 9 步的跑动/站位部分完成。`ios/BadmintonAnalysis/Analysis/`：读帧（AVAssetReader BGRA，HDR 用 AVFoundation 转 BT.709 SDR，倒拍和竖拍按 preferredTransform 翻转）、YOLOX-m + RTMPose-m（CPU+神经引擎，前处理用 `AnalysisKit.ImageOps`，和 cv2 对比过）、`PeopleAnalysis`、Core Graphics 画跑动和站位卡片、开发者页面（测速页最上面）。真机 IMG_1069（1080p，9 分钟）14.7 分钟跑完，和 Mac 的对比见 PR。**还没做**：第 7 步剪辑、第 8 步后台运行。开发版装机用单独的 Bundle ID：`xcodebuild ... PRODUCT_BUNDLE_IDENTIFIER=dev.llmat.badmintonanalysis.dev INFOPLIST_KEY_CFBundleDisplayName="BA Dev"`，court.json 用 `xcrun devicectl device copy to --domain-type appDataContainer --domain-identifier dev.llmat.badmintonanalysis.dev --destination Documents/<名字>.court.json` 放进去，结果在 `Documents/results/<名字>/`，用 `devicectl device copy from` 拷回 Mac，再 `python scripts/compare_device.py <Mac 的 analysis-doubles> <拷回的目录>` 对比。

要搬的 Python 模块（行数）：`video` 234、`lens` 147、`stabilize` 213、`court` 272、`autocal` 1049、`region` 119、`detector` 149 + `pose` 256（只搬推理前后处理，模型已经是 Core ML）、`players` 217、`tracking` 478、`movement` 302、`positioning` 272、`card` 103、`render` 108、`pipeline` 139、`cut` 214、`provenance` 47。

1. 先建金标准导出脚本（Python，放 `scripts/export_golden.py`），对样例录像导出每一步的输入和输出。
2. 读帧：AVAssetReader 读 YUV，转换和缩放用 vImage 或 Core Image；HDR 录像转 SDR（Python 用 ffmpeg，这里用 AVFoundation 的色彩转换）；自动旋转（PR #71）。
3. 检测加骨架：YOLOX（切掉 NMS 的那个版本，NMS 用 Swift 自己写）和 RTMPose（SimCC 解码），按 T0 选好的计算单元跑；多个人一批（1、2、4）。
4. 球场自动标定 `autocal`：大量用到 OpenCV（形态学、Hough、单应矩阵、`findHomography`）。**建议用 OpenCV 的 iOS xcframework**（Apache-2.0，通过 SPM 或手动加），用 Objective-C++ 包一层薄的接口，不要用 Accelerate 重写 Hough。镜头畸变 `lens` 也一样。
   **已做（2026-12-08，PR「手机上自动标定球场」）**：没有用 OpenCV xcframework，`autocal.py` 用到的那几个 OpenCV 函数（灰度、形态学、距离变换、`HoughLinesP` 连它的随机数、面积缩放、相位相关、remap）在 `AnalysisKit/AutoCalImage.swift` 里用纯 Swift 逐像素复现，App 不变大，Linux 上也能测。App 里 `CourtAutoCalibration.swift` 照 Mac 节点的做法（1 秒、50%/25%/75%/10%/90% 处，每处 5 帧间隔 0.5 秒取中值，85% 以上就停，否则取最高）。BA Dev 的开发者页面默认先自动标定，也还能用「文稿」里的 court.json。对同一张中值图，Swift 和 Python 每一步（Hough 线段、线、分组、候选、置信度）完全一样（线的法向用和 numpy 同一个 Accelerate `dgesdd`）。找线原来取 B、G、R 最小值，只认白线；蓝底黄线的场地（IMG_0964/0971/0995/0998/0999）黄线大半认不出，Mac 上勉强、手机上解码颜色略不同就过不了。同一个 PR 里 Mac 和手机一起改成取 G、R 的较小值：黄线场地 6 个时刻全过（91–98%），白线场地和职业转播不变（≤0.5 像素），手机和 Mac 的结果差 0.1–0.8 像素（4K）。还剩的风险：相邻球场的线可能拼出错的球场（IMG_8923 第 1 秒，机位在两片场地之间）。
5. 跟踪、跑动、站位：纯数值逻辑，放进 `AnalysisKit`，用金标准逐帧对比。
6. 卡片：用 Swift Charts 或 Core Graphics 画，风格照现在的 PNG。数字必须和 Python 一样，图可以不完全一样。
7. 剪辑回合（`cut`）：用 AVMutableComposition 拼接，AVAssetExportSession 导出，不需要重新编码整段。
8. 分析在手机上跑：用 `BGContinuedProcessingTask`（iOS 26 新增，用户启动的长任务，切到后台也能继续，并显示系统进度）。先查清楚它在 iOS 26 上的限制，不行就要求用户在前台跑，并保持屏幕常亮。
9. 输出和 Mac 一样的结果文件（`review.summary.json` schema 1、movement/positioning JSON、卡片、视频），这样 T2 的结果页和 T1 的上传接口不用区分来源。
10. 验收：用户自己的一段双打录像，在手机上分析出跑动卡片和站位卡片，数字和 Mac 的结果差别在容差以内，并说明耗时。

## T4 手机上分析「球」（需要 Mac，依赖 T3）

要搬的：`shuttle` 825（TrackNet + InpaintNet 的前后处理、背景中位图、多视角 tile）、`shuttle_path` 491、`shuttle_tracks` 482、`hits` 916、`strokes` 619、`stroke_model` 317、`bst` 457（BST 模型要先在 Mac 上转成 Core ML）、`technique` 693、`points` 453、`stroke_shots` 131。

1. 同样先做金标准。TrackNet 预处理 Python 用的是 Pillow 双三次缩放，Core Image 的结果会有点不一样；要量一下 5 像素内的命中率差了多少（Python 的注释里有 `pil` 和 `area` 的对比数据）。
2. 用的模型和 Mac 一样：默认是微调过的 `tracknet-ft-v1`（GitHub Release）。BST 和双打击球类型模型的 Core ML 转换脚本放到 `scripts/`。
3. **先查模型的许可证能不能商用、上架**：TrackNetV3、BST、InpaintNet 以及各自的权重，把结论写进 PR 和 `NOTICE`。不能用的要告诉用户并给出替代方案。
4. 验收：同一段录像在手机和 Mac 上的击球数、回合数、每类击球次数差别在容差以内。

## T5 上架 App Store（需要用户配合）

进度（2026-12-08，线程「准备 App 上架 App Store」）：隐私政策、条款、支持页（ba.llmat.dev/privacy、/terms、/support）、审核员演示账号（`POST /auth/demo`，网站「设置 › App 审核员账号」，录像「给 App 审核员看」，App 登录页「演示账号登录」）、`PrivacyInfo.xcprivacy`、上架资料和用户要做的步骤都在 **`ios/APPSTORE.md`**。

1. AI 报告：继续走网站后端（`POST /videos/<id>/review`），App 里不放任何密钥。手机分析的结果要先通过 T1 的接口传上去，才能生成报告。
2. 隐私：`PrivacyInfo.xcprivacy`（用到的 Required Reason API，比如 `UserDefaults`、文件时间戳）；App Store Connect 里的隐私标签（邮箱、名字、上传的视频）；隐私政策链接用 https://ba.llmat.dev/privacy.html（内容要更新，写上 App、Apple 登录和删除账号）。
3. `ITSAppUsesNonExemptEncryption = NO`（只用 HTTPS）。
4. 审核用的演示账号：新用户要管理员批准，所以要给审核员准备一个已经批准的账号，或者一个演示模式，并带一段示例录像的结果。
5. 截图（6.9 寸），图标（已经从 logo.svg 生成了 1024 的版本），分类选「体育」，描述写中文和英文。
6. 先发 TestFlight 给用户自己和球友，再提交审核。
7. 用户要做的：在 App Store Connect 里建 App（用上面的 Bundle ID），签署协议，填写税务和银行信息（只有收费才需要），回答隐私问卷。
