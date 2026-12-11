# 上架 App Store：资料和步骤（Badminton Analysis）

写于 2026-12-08（线程「准备 App 上架 App Store」，HANDOFF 的 T5），2026-12-09 按用户定的分工改过：**App 是个人独立使用**——不用登录，录像和结果只在手机上，不上传、不共享；只有要 AI 报告时才可选用 Apple / Google 登录。网站 ba.llmat.dev 是给群组共用 Mac、上传和共享的。App Store Connect 里要填的东西都在这里，照抄即可。

> 下面的描述和备注写的是改完以后的 App。App 里「不用登录、去掉上传」这些代码改动由线程「把剩下的处理全部移到手机」做，送审前确认已经合并。

| 项目 | 值 |
| --- | --- |
| App 名称 | Badminton Analysis |
| 副标题（30 字以内） | 中文：羽毛球比赛录像分析　English: Badminton match video analysis |
| Bundle ID | `dev.llmat.badmintonanalysis` |
| SKU | `badmintonanalysis` |
| 主要语言 | 简体中文（另加英文本地化） |
| 类别 | 主要：体育（Sports）；次要：健康健美（Health & Fitness），可不填 |
| 价格 | 免费，无 App 内购买 |
| 隐私政策网址 | https://ba.llmat.dev/privacy |
| 支持网址 | https://ba.llmat.dev/support |
| 营销网址（可选） | https://ba.llmat.dev |
| 版权 | 2026 Ke Li |
| 版本 | 1.0（`MARKETING_VERSION`）；每次上传构建版本号 `CURRENT_PROJECT_VERSION` 加 1 |
| 截图 | 6.9 英寸（1320 × 2868），在 Mac 的 iPhone 17 Pro Max 模拟器上拍，见下面「截图」 |
| 图标 | `Assets.xcassets/AppIcon.appiconset`（1024，没有透明通道） |

## 描述

### 简体中文

**宣传文本（170 字以内，可以随时改，不用重新审核）**

用 iPhone 拍下你的羽毛球比赛，不用注册，App 直接在手机上看出跑动、站位、每一拍和每个回合。录像不出手机。

**描述**

Badminton Analysis 把一段普通的比赛录像变成能看懂的数据。

把 iPhone 架在底线后面拍完一场单打或双打，在 App 里选这段录像：
• 自动找到球场，认出场上的球员，跟住羽毛球
• 跑动：每个人跑了多远、多快，热区在哪里
• 站位：双打两人的前后、左右站位和常见的空当
• 逐拍：每一拍是谁打的、什么类型（高远、杀球、吊球、平抽、挑球、放网……），和职业比赛比一比（手机分析暂时还没有「和职业比」这一栏，送审时没做好就删掉后半句）
• 回合：一共多少回合、每回合多长、谁赢了
• AI 报告（可选）：复制提示词给你自己的 AI，或者登录并批准后由 App 生成：根据统计数字写一段总结和建议，还可以接着追问

不用注册，打开就能用。分析全部在手机上完成，录像和结果都留在你的手机里，不上传、不共享。想要 AI 报告时，可以复制提示词给自己常用的 AI，也可以登录后由我们生成（需要批准，只发送统计数字，不发视频）。

拍摄建议：从底线后方约 3 米高拍，整片场地都在画面里，4K 60 帧最好；拍的时候关掉 HDR 视频和空间音频。

建议用 iPhone 12 或更新的机型。分析结果和 AI 报告仅供参考，不是专业教练建议。

**关键词（100 字节以内，逗号分隔，不要空格）**

羽毛球,比赛分析,录像,跑动,站位,双打,单打,击球,杀球,教练,训练,数据

### English

**Promotional text**

Film your badminton match on iPhone. No sign-up: the app works out movement, positioning, every shot and every rally right on your phone. Your video never leaves it.

**Description**

Badminton Analysis turns an ordinary match recording into numbers you can use.

Put your iPhone behind the baseline, record a singles or doubles match, then pick the video in the app:
• Finds the court, recognises the players and tracks the shuttle
• Movement: how far and how fast each player ran, and where they spent their time
• Positioning: front/back and left/right positions of doubles partners and the gaps they leave
• Shot by shot: who hit each shot and what kind (clear, smash, drop, drive, lift, net shot…), compared with professional matches
• Rallies: how many, how long, and who won them
• AI report (optional): copy the prompt to your own AI assistant, or sign in (approval needed) and let the app write it — a short summary and tips based on the statistics, with follow-up questions

No sign-up needed. Analysis runs entirely on your iPhone: your videos and results stay on your phone and are never uploaded or shared. For an AI report, copy a ready-made prompt into your own AI assistant, or sign in and, once approved, let the app write it (only statistics are sent, never the video).

Tips: record from about 3 m high behind the baseline with the whole court in view, ideally 4K 60 fps, with HDR video and spatial audio turned off.

iPhone 12 or later recommended. Analysis and AI reports are for information only and are not professional coaching advice.

**Keywords**

badminton,match analysis,video,footwork,positioning,doubles,singles,shuttle,smash,coach,training

**What's New（1.0）**：中文「第一个版本。」 English "First release."

> 写进描述的功能要和送审的版本一致（审核规则 2.3）。如果送审时手机分析还没接进正式 App、击球类型或 AI 追问还没有，就删掉对应的句子。iPhone 12 起是按 HANDOFF 的推荐，真机只测过 iPhone 16 Pro Max。

## App 审核信息（App Review Information）

- **登录信息**：勾「需要登录」并填审核员演示账号（AI 报告要登录 + 批准，审核员自己注册的账号不会被批准）：用户名 `appreview@ba.llmat.dev`，密码在网站「设置 › App 审核员账号」点「生成新密码」得到（只显示一次）。演示账号是已批准的只读账号，能用 AI 报告（每月 10 次）。App 登录页要保留「演示账号登录」入口（`POST /auth/demo`，只在网站开了演示账号时显示）。
- **联系信息**：你的名字、电话、邮箱（只给 Apple 看）。
- **附件**：强烈建议附一段 30–60 秒的屏幕录像（模拟器录：选录像 → 分析进度 → 结果几个标签 → 登录后出 AI 报告），以及一段可以下载的示例比赛录像链接，因为审核员手上一般没有从底线后拍的羽毛球录像。
- **备注（Notes）**，英文照抄：

```
Thank you for reviewing Badminton Analysis.

No account is needed. The app analyses a badminton match video entirely on the device (Core ML) and keeps the video and the results on the device; nothing is uploaded.

To try it:
1. Tap "选一段录像来分析" (Pick a video to analyse; "分析新录像" once there are recordings) and pick a badminton match recorded from behind the baseline with the whole court visible. A sample video (1 minute, 89 MB): https://ba.llmat.dev/api/v1/models/files/review-sample/badminton-sample.mov. Open the link in Safari on the iPhone and download it, then in the Files app open it, tap Share and choose "Save Video" so it appears in Photos.
2. The first run downloads the analysis models (about 200 MB), then shows progress. A 1-minute clip takes about 3 minutes on a recent iPhone; analysis can continue in the background.
3. Open the result: the rally video is at the top with a timeline of the rallies under it, then four tabs: 概览 (overview), 击球 (shot by shot), 跑位 (movement & positioning), AI 教练 (AI report).

AI report (optional): AI reports cost us money, so they need a signed-in account approved by the operator. Please use the demo account from the Sign-In Information: on the sign-in screen tap "演示账号登录" (Demo account sign-in). It is already approved. Only a text summary of the statistics (with the player names the user typed and their question) is sent to our server, never the video; the server forwards it to a third-party AI model service (Microsoft Azure or Anthropic). The app says so and asks for the user's consent before the first report. Without signing in, "复制提示词" (Copy prompt) copies the same summary as a prompt for the user's own AI assistant. Account deletion: the profile button at the top right of the first screen (我) › 账号 (Account) › 删除账号 (Delete Account).

The app uses no third-party analytics or advertising SDKs.
```

## App 隐私（App Privacy 问卷）

和 `BadmintonAnalysis/PrivacyInfo.xcprivacy`、https://ba.llmat.dev/privacy 一致。

- 「你或你的第三方合作伙伴是否从此 App 收集数据？」→ **是**（只在用户登录用 AI 报告时；「复制提示词」只进剪贴板，不算收集）
- 收集的数据类型（每一项都是：**用于 App 功能**，**与用户身份关联**，**不用于跟踪**）：
  - 联系信息 › **姓名**、**电子邮件地址**（Apple / Google 登录）
  - 标识符 › **用户 ID**
  - 用户内容 › **其他用户内容**（统计摘要和报告草稿、录像标题、球员名字、问 AI 的问题）
- 问到「是否与第三方共享」时：统计摘要、球员名字和提问经我们的服务器转给第三方 AI 模型服务（Microsoft Azure 或 Anthropic）生成报告，只用于 App 功能。App 在第一次生成前弹出说明并征求同意（审核规则 5.1.2(i)，`AIConsent`，在 `Results/ReviewTab.swift`）。
- **不**收集：照片或视频（录像和结果都不上传）、位置、通讯录、健康、财务、浏览和搜索记录、诊断、使用数据、设备 ID。
- 跟踪：**否**。
- 模型下载只是普通的 HTTPS 下载，不带账号，不算收集数据。

## 年龄分级

按 2025 年的新问卷如实回答：没有暴力、色情、赌博、药物等内容；没有用户之间互相聊天或公开分享的社交功能；**有 AI 功能**（AI 报告和追问，只回答这段比赛的统计，问卷问到「AI 助手 / 聊天机器人」时选「有」，敏感内容频率选「无」）；没有网页浏览器；不是医疗 App。预计 **4+**。

## 出口合规（加密）

`BadmintonAnalysis-Info.plist` 里已经有 `ITSAppUsesNonExemptEncryption = NO`（只用 iOS 自带的 HTTPS 和 CryptoKit 的 SHA-256），所以上传构建版本后不会再问加密问题，也不用上传出口文件。

## 账号删除（审核规则 5.1.1(v)）

登录过（为了 AI 报告）的人在 App 里「首页右上角头像（我）› 账号 › 删除账号」，二次确认后调 `DELETE /api/v1/me`：删账号和所有登录；用 Apple 登录的会向 Apple 撤销授权（**要先配好 3 个 APPLE_* secret**，见下面第 1 步，不然 `appleRevoked: false`）。超级管理员不能删自己（审核员不会碰到）。

## 截图

在 Mac 上用 iPhone 17 Pro Max 模拟器（6.9 英寸，1320 × 2868）拍，**不要用真机截屏**。在模拟器里分析一段示例录像（App 的 `-selfTestVideo` 启动参数可以不点界面就跑完），然后拍 5 张：

1. 首页（最新一段录像的大卡片，App 里分析过的）
2. 结果页「概览」（视频、回合时间条、比分、跑动）
3. 结果页「跑位」（跑动热区和站位）
4. 结果页「击球」（打了什么球、和职业比）
5. 结果页「AI 教练」

命令（在自己的 worktree 里，不要动 `~/codebase/badminton_analysis` 主目录，那里跑着处理节点）：

```sh
xcrun simctl boot "iPhone 17 Pro Max"
xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcodebuild -project ios/BadmintonAnalysis.xcodeproj -scheme BadmintonAnalysis -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' -derivedDataPath /tmp/ba-shots build
xcrun simctl install booted /tmp/ba-shots/Build/Products/Debug-iphonesimulator/BadmintonAnalysis.app
xcrun simctl launch booted dev.llmat.badmintonanalysis
xcrun simctl io booted screenshot 01-list.png   # 只截模拟器屏幕
```

PNG 不能带透明通道（模拟器截图没有）。英文版可以用同一组截图。

## TestFlight

1. Xcode 打开 `ios/BadmintonAnalysis.xcodeproj`，选「Any iOS Device」，Product › Archive；或者命令行：
   ```sh
   xcodebuild -project ios/BadmintonAnalysis.xcodeproj -scheme BadmintonAnalysis -configuration Release \
     -destination 'generic/platform=iOS' -archivePath /tmp/BA.xcarchive -allowProvisioningUpdates archive
   ```
   **App 里不带模型**（2026-12-09 起）：第一次在手机上分析前从 ba.llmat.dev 下载（约 200 MB，校验 sha256、断点续传，见 `ios/README.md`）。所以送审前要先在 Mac 上运行 `python scripts/publish_app_models.py` 发布一版模型（只发能商用的，见仓库根目录 `NOTICE`：**DShuttleNet 训练的模型和 BFMD 的 hit_classifier 不能发**；脚本只取 FineBadminton 训练的 `hit_side_model_fb.json`、`hit_classifier_fb.json`，发布时改名为 `hit_side_model.json`、`hit_classifier.json`）。归档前 `ios/BadmintonAnalysis/Models/` 不应存在（以前的 copy_models.sh 拷进去的，删掉即可；工程也把它排除在 App 外）。
2. Organizer › Distribute App › App Store Connect › Upload（自动签名）。
3. 十几分钟后在 App Store Connect › TestFlight 里出现。**内部测试**（你自己，最多 100 个团队成员）不用审核，马上能装；**外部测试**（球友，用邮箱或公开链接，最多 10000 人）第一个版本要过一次 Beta 审核（一般一天内），要填「测试信息」：反馈邮箱和上面的备注。
4. 球友在 iPhone 上装 TestFlight App，点邀请链接安装。

## 只有你能做的事（按顺序，约 1 小时）

1. **建「通过 Apple 登录」的密钥**（删除账号时撤销 Apple 授权要用）
   1. https://developer.apple.com/account/resources/identifiers/list → 点 `dev.llmat.badmintonanalysis`（没有就点「+」› App IDs › App，Bundle ID 填它）→ 勾 **Sign In with Apple** → Save。
   2. https://developer.apple.com/account/resources/authkeys/list → 「+」→ 名字填 `BA Sign in with Apple`，勾 **Sign in with Apple** → Configure 选上面的 App ID → Save → Continue → Register → **Download**（`.p8` 只能下载一次）。记下 **Key ID**。
   3. Team ID：https://developer.apple.com/account 右上角「Membership details」里的 Team ID（应该是 `U7KRQHKSH9`）。
   4. GitHub 仓库 › Settings › Secrets and variables › Actions › New repository secret，加三个：`APPLE_TEAM_ID`（Team ID）、`APPLE_KEY_ID`（Key ID）、`APPLE_PRIVATE_KEY`（用文本编辑器打开 .p8，整段复制，包括 BEGIN/END 行）。
   5. Actions › 「部署 ba.llmat.dev」› Run workflow，让 Worker 拿到新 secret。
2. **签协议**：https://appstoreconnect.apple.com › 业务（Business）› 同意最新的《Apple Developer Program 许可协议》。免费 App **不用**填税务和银行信息（只有收费或内购才需要）。
3. **建 App**：App Store Connect › App › 「+」› 新建 App：平台 iOS，名称 `Badminton Analysis`（被占用就用 `Badminton Analysis – BA` 之类），主要语言简体中文，套装 ID 选 `dev.llmat.badmintonanalysis`，SKU `badmintonanalysis`，用户访问权限「完全访问」。
4. **示例录像和审核员账号**：已经准备好：IMG_1191（1 分钟，球友都同意公开）传到了 R2 的 `models/review-sample/badminton-sample.mov`，不用登录就能下载：https://ba.llmat.dev/api/v1/models/files/review-sample/badminton-sample.mov（sha256 `8ec9022d…8918`，2026-12-11 核对过能下载、和原片逐字节相同）。走的是模型下载那条不用登录的地址，所以别把 R2 的 `models/review-sample/` 删掉；要换录像就用节点钥匙 PUT 到同一个地址。再在网站「设置 › App 审核员账号」点「生成新密码」，把邮箱和密码填进「登录信息」（AI 报告要批准过的账号，审核员要用它）。
5. **填 App 信息**：按这份文档的「描述」「App 隐私」「年龄分级」「App 审核信息」填；隐私政策和支持网址照抄；上传截图（`/mnt/project-files/appstore/` 或 Mac 上的截图目录）。
6. **Apple 小型企业计划（App Store Small Business Program）**：用户决定申请（2026-12-09）。https://developer.apple.com/app-store/small-business-program/ 用账号持有人登录申请，填关联的开发者账号（没有就填「无」）。它除了把付费 App / 内购的佣金从 30% 降到 15%，更重要的是：按项目的调研（https://claude.ai/artifact/Be3EpDE8G98zXFU5b8GVyu），小型企业计划的成员（下载量 200 万以下）可以免费用 Apple 的 Private Cloud Compute 模型（`PrivateCloudComputeLanguageModel`），这是以后 AI 报告走 Apple 云端的前提。同时要申请 PCC 的 entitlement。申请不影响审核。
7. **支持邮箱**：隐私政策和支持页写的联系邮箱是 `support@llmat.dev`。在 Cloudflare › llmat.dev › 电子邮件 › 电子邮件路由里开启路由，加一条规则 `support@llmat.dev` → 你的邮箱（要点一下验证邮件）。不想用这个地址就告诉我换成别的。
8. **上传构建版本、TestFlight 自测**（见上面 TestFlight），没问题后在版本页选这个构建版本 › 提交审核。

## 送审前要注意的风险

- **AI 报告的去向（2026-12-09 用户定）**：网站生成的 AI 报告保留为「测试功能」，只给特别批准的账号（审核员演示账号要算在内）；以后计划把统计摘要发到 Apple 的 Private Cloud Compute 生成报告（用户同意）。做好之后要更新隐私政策（加 Apple 作为处理方）和 App 隐私问卷。

- **第三方 AI（审核规则 5.1.2(i)）**：把个人数据发给第三方 AI 之前要明确披露并取得同意。App 在登录页、AI 教练页写明了会转给 Microsoft Azure 或 Anthropic，第一次生成前弹出确认（2026-12-10 加）。服务器换了模型提供方时，`AIConsent.providers`、隐私政策和这份文档要一起改。
- **手机结果的上传接口已关（2026-12-10）**：`cloud/src/index.ts` 的 `deviceUser` 一律返回 false，登录账号不能再往云端写手机分析的结果；App 本来就不上传。
- **审核规则 2.1 / 4.2**：审核员要能体验到核心功能，但他们一般没有羽毛球录像：备注里给示例录像的下载链接，并附一段演示录屏。也可以考虑在 App 里内置一段 10 秒的示例录像（要用自己拍、所有人同意的画面）。
- **模型许可证**：App 下载的模型里不能有 DShuttleNet 训练的模型（侧别、物理、双打击球类型）和 BFMD 训练的 `hit_classifier.json`（见 `NOTICE`）。`hit_side_model.json` 和 `hit_classifier.json` 必须是 FineBadminton 训练的 `_fb` 版本，`publish_app_models.py` 只发这两个。人体检测已经换成只用 COCO 训练的 YOLOX-m（Megvii，Apache-2.0）。骨架 RTMPose-m（body7）的权重是 OpenMMLab 按 Apache-2.0 发的，但七个训练数据集里有几个只许非商用（MPII、CrowdPose 等）；**用户 2026-12-10 决定接受这个风险，照现在的模型上架**（记在 `NOTICE`）。以后收到权利人的要求或者准备收费时，换成只用 COCO 训练的姿态模型或 Apple Vision 自带的人体姿态。
- **示例录像里的人**：审核备注里那段示例录像会给审核员看，选一段球友都同意的。
- **开源许可**：App 的「我 › 关于 › 开源许可」显示 `ios/BadmintonAnalysis/Licenses.txt`（第三方模型和数据的版权声明、MIT 和 Apache-2.0 全文）。换了模型要一起更新。
