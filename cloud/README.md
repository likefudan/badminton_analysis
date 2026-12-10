# cloud/：ba.llmat.dev 的后端和手机网页

手机上传录像、Mac 处理、手机看报告这条线的云端部分，跑在 Cloudflare 上（Worker + D1 + R2）。
设计见方案文档《手机上传录像、手机看报告：可复用的后端方案》。

流程：手机网页上传录像（分片、可断点续传）→ 家里的 Mac 上常驻的处理节点（`badminton node`）取走原片，云端立刻删掉原片 → Mac 跑分析，把跑动卡片、统计、精简视频传回云端 → 手机网页上点开这一局看结果。云端只留最近约 10 GB 的结果，更早的只在 Mac 上。

## 目录

- `src/index.ts`：Worker，接口都在 `/api/v1` 下，用 `Authorization: Bearer <口令>` 登录。
- `public/`：手机网页（纯 HTML + JS，不需要构建）。
- `migrations/`：D1 表结构。
- `test/`：集成测试，启动本地 `wrangler dev` 走一遍上传流程。

## 接口（阶段 0）

| 接口 | 作用 |
| --- | --- |
| `GET /me` | 检查口令 |
| `POST /videos` | 新建一个上传，返回编号、分片大小（8 MiB，超大文件会按倍数放大）和分片数 |
| `PUT /videos/{id}/parts/{n}` | 传第 n 片，可重复传 |
| `GET /videos/{id}` | 查状态和已传的片（续传用） |
| `POST /videos/{id}/complete` | 合并，核对总大小 |
| `GET /videos/{id}/file` | 下载原片，支持 Range（以后 Mac 处理节点用） |
| `GET /videos`、`DELETE /videos/{id}` | 列表、删除（结果一起删） |
| `PATCH /videos/{id}` | 改标题，请求体 `{"title": "…"}`（新建时也可以带 `title`） |
| `POST /session` | 发一个只读 cookie，网页里的图片和视频靠它读取 |
| `POST /node/claim` | 处理节点领取一个排队中的录像（节点失联 10 分钟后可被重新领取） |
| `POST /node/status` | 节点每半分钟上报一次这台 Mac 的状态（当前作业、后台任务和日志、机器负载），原样存成 JSON |
| `GET /status` | 「Mac 状态」页要的全部内容：各节点最后上报的状态，加上正在做、排队、失败的作业 |
| `POST /node/agent` | Mac 上的面板服务每 10 秒来一次：交上状态和上一批指令的结果，带走新的指令 |
| `POST /node/commands` | 网页给 Mac 下指令（`start`、`stop`、`stop-after`、`cancel-stop-after`、`restart`、`update`） |
| `POST /videos/{id}/job` | 节点汇报进度（`stage` 文字加 `progress` 步骤列表：每步状态、用时、百分比、预计剩余），或以 `done` / `failed` 结束 |
| `POST /videos/{id}/job/retry` | 重新处理，可以改单打/双打；`{"only": "cards"}` 只重新出卡片和统计，旧结果、视频和 AI 点评都不动 |
| `POST /videos/{id}/original/release` | 节点下载完原片后调用，云端删掉原片 |
| `PUT /videos/{id}/results/{name}` | 传一个结果文件；大文件用 `.../multipart` 分片传 |
| `GET /videos/{id}/results/{name}` | 读结果，支持 Range |
| `POST /videos/{id}/annot`、`DELETE /videos/{id}/annot` | 请 Mac 准备手机标注用的图片（`{"fresh": true}` 用新模型重新预测）；删掉图片（标注保留） |
| `POST /videos/{id}/annot/job` | 节点汇报准备进度，或以 `ready` / `failed` 结束 |
| `PUT/GET /videos/{id}/annot/files/{name}` | 标注用的图片包和 `state.json`（大文件用 `.../multipart`），读的时候支持 Range |
| `GET/PUT /videos/{id}/labels`、`POST /videos/{id}/labels/synced` | 读、存标注（`{items: [{frame, visibility, x, y, status}]}`，status 是 human / bulk / skip）；节点同步完后记一笔 |

## Mac 上的处理节点

节点用自己的钥匙连网站，和登录口令分开：`~/.config/badminton/node.json` 里的 `token` 要和仓库 secret `BA_NODE_TOKEN` 一致（部署时写成 Worker 的 `NODE_TOKEN`）。也可以直接填登录口令。

```bash
umask 077; mkdir -p ~/.config/badminton
python3 -c 'import json,secrets; print(json.dumps({"token": secrets.token_hex(32)}))' > ~/.config/badminton/node.json
python3 -c 'import json,sys,pathlib; sys.stdout.write(json.loads((pathlib.Path.home()/".config/badminton/node.json").read_text())["token"])' | gh secret set BA_NODE_TOKEN
# 然后重新运行一次部署流程
badminton node            # 常驻：每 15 秒查一次有没有新录像
badminton node --once     # 处理完排队中的就退出
```

原片和结果放在 `~/badminton_uploads/<录像编号>/`。每一局依次做：下载原片（断了接着下）→ 通知云端删原片 → HDR 转 SDR → 自动标定球场（`calibrate --auto`，在录像的几个时刻各试一次，取线条重合度最高的）→ `badminton analyze` → 羽毛球追踪（`badminton shuttle --court` 加 `overlay`，画在骨架视频上；失败不影响其它结果）→ 写出 AI 报告要用的统计摘要和提示词（`badminton review`，不联网）→ 结果视频转成手机能放的 1080p H.264 → 上传（另外截一帧 `cover.jpg` 作为列表里的封面）→ 让网站出 AI 报告。
网页上能看到每一步的状态、用时和预计剩余时间。预计时间来自这台 Mac 之前处理的记录（`~/badminton_uploads/timings.json`，按录像时长折算），第一次处理时只有下载和骨架识别这两步有预计。网页还显示 Mac 是否在线（节点最后一次联系的时间）和排队位置。

自动标定失败时这一局标为失败，网页上能看到原因；在 Mac 上手动标定（把 `court.json` 放在原片旁边）之后，在网页上点“重新处理”即可。

### Mac 状态页

网页首页下面那行「家里的 Mac 在线」后面的「看它在做什么」（`#/mac`，`public/status.js`）每 10 秒刷新一次，显示：

- 处理程序在不在线、正在做哪个录像的哪种作业、启动时间和代码版本、CPU 负载、内存、磁盘剩余，以及它最近打印的几十行日志（含正在跑的那一步的输出）。
- 后台任务：不经过网站、直接在 Mac 上跑的程序（微调训练、手动跑的 `badminton` 命令）。不用登记，节点每半分钟用 `ps` 和 `lsof` 找出工作目录在本仓库下的 Python 进程（存活 20 秒以上，子进程算在父进程里），读它标准输出指向的日志文件的最后 25 行，并从里面认进度（`Epoch [3 / 10]`、tqdm 进度条、`600/1200 帧`）。任务结束后保留一天，日志结尾有 Traceback 之类的会标成「日志里有报错」。输出没有重定向到文件的任务只能看到命令和运行时间。
- 网站交给 Mac 的作业：正在做的、排队的、失败的（带原因）。

要看别的目录下的任务，在 `~/.config/badminton/node.json` 里加 `"watch": ["~/codebase/badminton_analysis", "~/codebase/third_party"]`（写了就以它为准）。日志里像口令、token、API key 的值上传前会换成 `***`。实现在 `src/badminton/node_status.py`。

### 本机面板：启动、停止和 CPU / GPU / NPU

`#/mac` 是从手机上远远地看；坐在 Mac 前用本机面板，每秒刷新，还能启停节点：

```bash
brew install macmon            # 读 CPU / GPU 利用率和 NPU 功耗，不需要 sudo；不装也能用，只是少了 NPU
badminton node install         # 节点装成后台服务：登录后自动启动，崩溃自动重启
badminton dashboard install    # 面板也装成后台服务，然后打开 http://localhost:8787
```

- 面板（`src/badminton/dashboard.py` 和 `dashboard.html`）只监听 127.0.0.1，别的机器打不开，所以不用登录。显示：节点状态和按钮、正在做的录像每一步的进度和预计剩余、网站上的队列（失败的分析可以点「重试」）、CPU / GPU / NPU / 内存的读数和最近 10 分钟的曲线、后台任务、节点日志。
- 服务是当前用户的 LaunchAgent（`src/badminton/service.py`，`~/Library/LaunchAgents/dev.llmat.badminton.*.plist`），日志在 `~/Library/Logs/badminton/`。命令行也能管：`badminton node start | stop | status | uninstall`。还没装服务时点面板上的「启动」会自动装。
- 「做完这个再停」：面板在工作目录里写一个 `stop_after_job` 文件，节点做完手上的作业看到它就退出。
- 「立即停」：launchd 发 SIGTERM，节点结束正在跑的那一步，告诉网站把作业退回队列（不用等 10 分钟租约过期），30 秒内退出。下次启动这一局从头重做（原片已经在 Mac 上，不用重新下载）。
- 「更新代码并重启」：`git pull --ff-only` 成功后重启节点和面板；拉不下来时节点不动。
- 利用率来自 `macmon`（`src/badminton/metrics.py`）；没装时 CPU 用 `top`、GPU 用 `ioreg`。macOS 不公开 NPU（神经引擎）的利用率，只有功耗，所以 NPU 显示的是瓦数。节点每半分钟也把一份读数报给网站，`#/mac` 上能看到。
- 手机上远程看和启停：面板服务每 10 秒向网站报一次它看到的状态（`POST /node/agent`：节点在不在跑、每一步的进度、利用率和最近 10 分钟的曲线），顺便取走网页上点的指令（`POST /node/commands` 记在 D1 的 `node_commands` 表里）并执行，所以 `#/mac` 上也有同样的按钮，点了之后最多等 10 秒生效。Mac 只往外发请求，不对外开端口；指令只能是面板上那几个按钮。节点停着时面板服务还在，所以手机上也能「启动」。面板服务 45 秒没消息时网页不让下指令；指令 90 秒没被取走算失败。
- 节点把自己的状态写在 `~/badminton_uploads/node_state.json`，面板从这里读，不经过网站。

## 手机上标注球的位置

录像页的「标注」里点「准备标注」：节点领到 `annotate` 任务（只有没有录像要分析时才领），运行 `badminton annotate-pack`，挑模型最没把握的 3 个回合（优先 20 秒以内的，最多 3600 帧），每个回合的帧切成 1920 宽的 JPEG 拼成一个文件（4K 视频另外每帧在预测的球附近切一块 768×768 的原图，`rally-<k>.hd.bin`，给放大镜用），`state.json` 记每帧在文件里的位置和模型的预测，传到 R2 的 `annot/` 下（不算在 10 GB 结果里）。网页（`public/label.js`，`#/label/<编号>`）一次用 Range 取 8 帧。

在上一帧附近找球：这帧还没标、上一帧标了有球，而模型说没球或者模型的点离推算的位置太远时，网页按上两帧的速度推算球该在哪，先在附近找模型热图上的弱信号（`state.json` 每帧的 `weak`：热图上 0.05 以上的局部峰值，最多 6 个，去掉不动的亮点），找不到再比较前后两帧的图，找附近新变亮的小块：两帧的原图局部都盖住要找的范围就用原图局部，否则用整帧图（模型丢了球时，原图局部停在模型上次看到球的地方，球可能在局部外面）。试过拿上一帧球的样子做模板比对，不如找变亮的准（球太小，模板里大半是背景），没有采用。找到的点作为蓝色十字和虚线圈预填，点「对」才保存。旧的标注材料没有 `weak`，要点「重新准备」（已标的帧保留；会重新跑一遍模型）。
每标一帧存进 D1 的 `labels` 表；停手一分钟后节点领到 `labels` 任务，写回录像旁边的 `<视频名>.labels.csv`（网页回合里的帧以网站为准，其它帧保留 Mac 上原来的标注），之后 `badminton annotate-export` 照常用。
再次准备时沿用同样的回合，所以微调后点「用新模型重新预测」，标注页上的准确率就是同一批帧上微调前后的对比。

## 手机上标注击球类型

录像页「标注」里的「准备击球类型标注」：节点领到 `strokes` 任务，运行 `badminton annotate-strokes`（要有 `court.json`；没有 `<视频名>.strokes.json` 时先跑 `badminton strokes`，需要 BST 权重），把每一拍前 0.8 秒、后 0.6 秒剪成一样长的一段，首尾相接成 `strokes.mp4`（每段开头是关键帧，击球人有黄框，击球那一帧有红边），`strokes.state.json` 记每拍的帧号和模型的判断，传到 R2 的 `strokes/` 下。
网页（`public/stroke.js`，`#/strokes/<编号>`）循环慢放当前这一段，主类型单选（模型错把别的动作当成一拍时选「不是击球」）、附加标记多选（直线和对角互斥）、击球人、备注，模型没把握的排在前面。每拍存进 D1 的 `stroke_labels` 表；停手一分钟后节点领到 `stroke-labels` 任务，写成录像旁边的 `<视频名>.strokes.labels.csv`（列 `frame,player_id,type,tags,note`，tags 用 `;` 分隔）。网页上也能直接下载这个 CSV（`GET /videos/<编号>/stroke-labels?format=csv`）。

## 本地运行

```bash
cd cloud
npm install
echo 'ACCESS_TOKEN=随便一个口令' > .dev.vars
npm run migrate:local
npm run dev        # http://localhost:8787
npm test           # 集成测试
npm run typecheck
```

## 自动部署（GitHub Actions）

`.github/workflows/deploy-cloud.yml` 在 `cloud/` 的改动合并到 main 时自动发布，也可以在 Actions 页面手动运行。
它会按需创建 R2 桶和 D1 数据库、设置 7 天清理未完成分片上传的规则、跑迁移、发布、设置登录口令，最后检查线上首页和 `/api/v1/me`。

需要在仓库 Settings → Secrets and variables → Actions 里加三个 secret：

| secret | 内容 |
| --- | --- |
| `CLOUDFLARE_API_TOKEN` | Cloudflare 令牌，权限：Workers Scripts 编辑、Workers R2 Storage 编辑、D1 编辑、llmat.dev 的 Workers Routes 编辑 |
| `CLOUDFLARE_ACCOUNT_ID` | Cloudflare 账号 ID |
| `BA_ACCESS_TOKEN` | 网站登录口令，自己定 |

## 手动部署

需要 `llmat.dev` 在同一个 Cloudflare 账号下。

```bash
npx wrangler login
npx wrangler r2 bucket create ba-files
npx wrangler d1 create ba-db          # 把输出的 database_id 填进 wrangler.toml
npm run migrate:remote
npx wrangler secret put ACCESS_TOKEN  # 设置登录口令
npm run deploy                        # 发布到 https://ba.llmat.dev
```

没传完就放弃的分片会占 R2 空间，建议给桶加一条生命周期规则，自动清理 7 天前未完成的分片上传：

```bash
npx wrangler r2 bucket lifecycle add ba-files abort-stale-uploads --abort-multipart-days 7
```

## AI 报告

Mac 上不放 API key。处理节点只上传 `review.request.json`（`badminton review` 写的统计摘要和提示词，只有数字和文字，没有视频和图片）。网站（Worker）用自己的 key 调模型：

- `POST /api/v1/videos/{id}/review`，请求体 `{"model": "…"}`（可以不填）：生成报告，存成结果 `review.md`。节点上传完会自动调一次（用默认模型），结果页可以换模型重新生成。
- `POST /api/v1/videos/{id}/review/ask`，请求体 `{"question": "…", "model": "…"}`：追问，带上摘要、报告和之前的问答，回答追加到 `review.qa.md`。
- `GET /api/v1/ai`：可选的模型和单价、默认模型、按模型汇总的累计用量。
- `PUT /api/v1/ai/settings`，请求体 `{"defaultModel": "…", "prices": {"<模型>": {"in": 2, "out": 10}}}`：改默认模型和单价（美元 / 100 万 token）。

配置：

| 名字 | 放在哪 | 含义 |
|---|---|---|
| `AI_API_KEY` | 仓库的 Actions secret（`AI_API_KEY` 或 `AZURE_API_KEY`），部署时写进 Worker | Azure AI Foundry 的 API key，只发给下面两个 `AI_ENDPOINT_` 地址 |
| `ANTHROPIC_API_KEY` | 仓库的 Actions secret（同名），部署时写进 Worker；也可以直接 `wrangler secret put` | Anthropic 自己的 API key，只发给 `api.anthropic.com`。用 Azure 的模型还是 Anthropic 直连的模型，在网站「设置 › AI 报告 › 用哪里的模型」里选（App 里的 AI 报告跟着这个设置）。两个 key 都没有就不出报告（处理步骤里「AI 报告」显示跳过），网站其它功能照常 |
| `AI_ENDPOINT_ANTHROPIC` | `wrangler.toml` 的 `[vars]` | Claude 模型的地址（Messages 接口，头 `x-api-key`），会补上 `/v1/messages`。现在是 Azure AI Foundry 资源的 `…services.ai.azure.com/anthropic` |
| `AI_ENDPOINT_OPENAI` | `[vars]` | GPT、Grok 等模型的地址（Chat Completions 接口，头 `api-key`），会补上 `/chat/completions`。现在是 `…openai.azure.com/openai/v1` |
| `AI_MODELS` | `[vars]`，可选 | JSON 数组 `[{"id": "部署名", "label": "显示名", "format": "anthropic" 或 "openai", "in": 单价, "out": 单价}]`，替换 `src/index.ts` 里内置的模型列表（Azure 上部署的 8 个） |

**用量和价格。** 每次调用模型，接口返回的输入、输出 token 数记在 D1 的 `ai_usage` 表里，同时按当时的单价算出估算价格。结果页显示每份报告、每次追问的用量，设置页显示累计。单价默认是公开的标价，可以在设置页改成账单上的数字（存在 `settings` 表）；没有单价的模型只记 token 数。价格只是估算，以 Azure 账单为准。

报告在网页上只按标题、列表、引用、粗体、行内代码渲染，里面的 HTML 不会被执行。

## 多人标注：Google 登录和领任务

代码在 `src/team.ts`（后端）和 `public/team.js`。

网站分成两边，顶部导航切换：
- **分析**（`#/` 我的录像、`#/upload`、`#/v/<id>`）：上传录像、看结果。上传、重新处理、删除、改标题、AI 报告和追问、标回合胜负、
  分析区域只有超级管理员能用（要用家里的 Mac 处理、要花 token），设置和 Mac 状态也只有它能看；让 Mac 准备标注材料也只有它能点。
  别的成员只能看：我的录像里已经有结果的录像，和每段录像的概览（含 AI 报告和已有的问答）、视频、卡片，可以播放和保存。
- **标注**（`#/tasks` 任务、`#/materials` 素材、`#/review` 审核）：任务所有成员都能用；素材（每段录像的标注材料、进度、CSV，
  接口 `GET /labeling/videos`）和审核只有管理员能看。
- 账号菜单（右上角头像）：成员 `#/team`（管理员）、设置、Mac 状态、退出。

- **登录**：网站用 Google 登录（OAuth 授权码流程，只要 `openid email profile`）。登录后发一个随机的会话 cookie `ba_sid`
  （库里只存 SHA-256，30 天过期）；带 cookie 的写请求必须有 `x-ba: 1` 头。口令（`ACCESS_TOKEN`）仍然有效：Mac 节点用它，
  管理员也可以在登录页的「用口令登录」里用它。没有配置 Google 时网站只有口令登录。
- **成员**：白名单。不用邀请：谁都可以用 Google 登录，登录后是 `pending`，页面提示「需要管理员批准」，出现在「成员」页的「等待批准」里，管理员点一下批准。
  超级管理员：仓库 secret `ADMIN_GOOGLE_EMAIL` 里的邮箱，用它登录直接是管理员，别人不能停用、降级或删除它。
  没有设置时，第一个管理员：用 Google 登录后在「我是管理员」里输一次口令（以前没署名的标注记到这个账号名下）。
  标注员只能读自己领过任务的录像的标注材料。
- **角色**一层包一层：普通用户（`viewer`，只能看分析结果）< 标注员（`annotator`，另外能领标注任务）< 管理员（`admin`，另外能管成员、
  看素材、审核）< 超级管理员。批准时选「只能看」或「标注员」。只读是后端管的：超级管理员以外的人，
  分析这一边只放行四个读接口（`readOnlyApi`：`GET /videos`、`/videos/{id}`、`/videos/{id}/results/{name}`、`/videos/{id}/rally-labels`），
  回答里不带 AI 的 token 用量和 Mac 的名字；别的接口一律 403，网页上只是把按钮藏起来。
- **任务**（表 `tasks`）：标注材料准备好之后自动生成。球位置一个回合一个任务；击球类型约 20 拍一个任务。
  `open` → `claimed`（领取，2 小时没有保存自动放回，每次保存续期；标注员同时最多领 3 个）→ `submitted` → `approved`，
  管理员可以收回、退回重标。重新准备材料时，有人领过的任务保留，没人领的按新材料重新分。
- **标注归属**：`labels.annotator`、`stroke_labels.annotator` 记邮箱。标注员只能写自己手上任务范围里的帧；管理员不能写别人正在标的帧。
  网页下载的 CSV（`/videos/{id}/labels?format=csv`、`/videos/{id}/stroke-labels?format=csv`）多两列 `annotator,updated_at`；
  Mac 节点读到的 JSON 和它写的 `.labels.csv`、`.strokes.labels.csv` 没有变。
- **配置**：仓库 secret `GOOGLE_CLIENT_ID`、`GOOGLE_CLIENT_SECRET`、`ADMIN_GOOGLE_EMAIL`（部署流程写进 Worker）。在 Google Cloud 的 Google Auth Platform 里建
  「Web 应用」客户端，已获授权的重定向 URI 填 `https://ba.llmat.dev/api/v1/auth/google/callback`，
  隐私权政策和服务条款填 `https://ba.llmat.dev/privacy`、`https://ba.llmat.dev/terms`。
- **测试**：`test/team.test.mjs` 用一个假的 Google 把整个流程走一遍。

## iPhone App 接口

代码在 `src/app.ts`（登录、删除账号）和 `src/index.ts`（手机分析的录像）。迁移 `0015_app_login.sql`。测试 `test/app.test.mjs`（自己签 token，假的 Apple / Google 公钥服务）。

> 2026-12-09 起 App 是独立的：不登录就能用，录像和结果只在手机里，不上传。App 现在只用下面三样：
> 不用登录的模型下载（`GET /models/manifest`、`GET /models/files/<版本>/<路径>`，按 IP 限速，见 `src/models.ts`）、
> 登录和删除账号、以及「App 的 AI 报告」。「手机分析的录像」那些接口（`source: "device"`、`device-status`、`device-redo`）App 已经不用，暂时留着，以后清理。

### App 的 AI 报告（可选，要登录）

`src/index.ts` 的 `appReviewApi`，测试在 `test/models.test.mjs`。这是「测试功能」，要花模型的钱：只给超级管理员在「成员」页单独开通过的账号（`users.app_ai`，迁移 `0017_app_ai.sql`；和批准成为成员无关，等批准的账号也能开）和审核员的演示账号，别的账号 `POST` 回 403、`GET` 回 `approved: false`；每人每月的次数和网站成员一样（报告 10 次、追问 30 次）。

- `GET /api/v1/app/review` → `{ available, approved, status, quota: { reports: {used, limit}, asks: {used, limit} } }`（超级管理员 `quota` 是 `null`）。
- `POST /api/v1/app/review`，body `{ summary, question? }` → `{ text, model, note, quota }`。`summary` 是 App 里 `review.request.json` 的 `user`（统计摘要的文字，里面有用户填的球员名字，最长 12 万字符）；带 `question` 就是追问，只根据摘要回答，不带上一份报告。系统提示和追问模板在服务器上（`src/review-prompt.ts`，和 `ios/AnalysisKit/.../Review.swift` 一字不差，测试会核对），App 交上来的别的字段不看。
- 摘要和回答都不存。`ai_usage` 里记一行用量（账号、report / ask、模型、token 数、估算价格），`video_id` 固定是 `app`，用来算每月次数和总花费。

### 登录

两个接口都不用先登录，成功后返回 App 用的令牌，和 `GET /me` 一样的字段：

```json
{ "token": "bas_…64 位十六进制", "expiresAt": "2027-03-08T…Z",
  "email": "…", "name": "…", "picture": "…", "role": "viewer", "status": "pending", "via": "apple", "owner": false, "canAnalyze": false }
```

App 把 `token` 存进 Keychain，以后每个请求带 `Authorization: Bearer bas_…`（不需要 cookie，也不需要 `x-ba` 头；图片和视频也一样，AVPlayer 用 `AVURLAssetHTTPHeaderFieldsKey` 带头）。令牌 90 天有效，用着就自动续期（剩不到 60 天时延长回 90 天）。权限和网页上的 Google 登录完全一样：新账号是 `status: "pending"`，要管理员在「成员」里批准；等批准时除了 `GET /me`、`DELETE /me` 和退出，别的接口都是 403「需要管理员批准…」。

- **`POST /api/v1/auth/apple`** `{ identityToken, nonce, authorizationCode?, name? }`
  - `nonce`：App 生成的随机串**原文**。发给 Apple 的 `ASAuthorizationAppleIDRequest.nonce` 要设成它的 SHA-256（小写十六进制）；服务器核对 token 里的 `nonce` 等于 `sha256(原文)`。
  - 服务器用 Apple 的公钥（`https://appleid.apple.com/auth/keys`）验签名，检查 `iss = https://appleid.apple.com`、`aud = dev.llmat.badmintonanalysis`（wrangler.toml 的 `APPLE_BUNDLE_ID`）、`exp`。
  - 按 Apple 的 `sub` 认人（存在 `users.apple_sub`）。第一次登录用 token 里的邮箱（可能是 `…@privaterelay.appleid.com` 中继邮箱）建成员；邮箱和已有成员（比如用 Google 登录过的同一个 Gmail）一样就接上那个成员。
  - `name`：Apple 只在第一次登录时给名字（`credential.fullName`），App 拿到就带上；以后不带也不会清掉。
  - `authorizationCode`：带上的话，服务器换一个 refresh token 存起来，删除账号时向 Apple 撤销授权（需要配置 `APPLE_TEAM_ID`、`APPLE_KEY_ID`、`APPLE_PRIVATE_KEY`，没配置就跳过）。
- **`POST /api/v1/auth/google/native`** `{ idToken, nonce? }`
  - GoogleSignIn iOS SDK 拿到的 `user.idToken.tokenString`。服务器用 Google 的公钥验签名，`aud` 必须是 `GOOGLE_IOS_CLIENT_ID`（iOS 客户端）或者网页的 `GOOGLE_CLIENT_ID`（App 把 `serverClientID` 设成网页客户端时）；邮箱必须验证过。
  - token 里有 `nonce` 时，请求里的 `nonce` 必须和它一样。
- 错误：400 缺参数；401 验证没通过（签名、`aud`、`iss`、过期、nonce）；403 等批准的人太多；409 这个邮箱已经绑定了另一个 Apple 账号；503 服务器没有配置 App 的 Google 登录。错误都是 `{ "error": "中文说明" }`。
- **退出**：`POST /api/v1/auth/logout`，带 `Authorization: Bearer bas_…`，作废这个令牌。
- `GET /api/v1/auth/config` 多了 `apple: true`、`googleNative: true/false`，配了 iOS 客户端时还有 `googleIosClientId`（App 用它在系统浏览器里走 Google 的 OAuth + PKCE，拿到 `id_token` 再交给上面的接口；App 里不写死客户端 ID）。

### 删除账号（App Store 5.1.1(v)）

**`DELETE /api/v1/me`**（Bearer 或网页 cookie）。等批准和停用的账号也能删。返回 `{ deleted: true, videos: <删掉几段录像>, appleRevoked: true/false }`。

- 删掉：成员记录、这个人所有的登录会话（网页和 App）、他自己传的录像和结果（R2 里的文件一起删）。
- 改成匿名：他标过的球和击球、交过的标注任务、AI 用量记录，署名改成 `(deleted)`；手上没交的任务放回大厅。
- 用 Apple 登录过而且服务器有 refresh token 时，向 Apple 撤销授权。
- 不能删：超级管理员（409「超级管理员不能删除自己的账号」）；最后一个管理员（409）；用口令登录的（400，没有账号）。
- 删完以后同一个 Apple / Google 账号再登录就是一个新的、等批准的账号。

### App Store 审核员的演示账号

新账号要管理员批准，审核员等不了，所以 App 登录页下面有「演示账号登录」（只在开了的时候显示：`GET /auth/config` 返回 `demoLogin: true`）。

- **开：**超级管理员在网站「设置 › App 审核员账号」点「生成新密码」（`PUT /admin/review-demo {enabled:true}`，返回明文密码，只显示这一次；库里只存加盐 SHA-256，放在 `settings` 表的 `review_demo`）。换密码或「关掉」（`{enabled:false}`）都会让已经登录的演示令牌作废。
- **给它看哪些录像：**录像「处理」页的「给 App 审核员看」（`PUT /videos/<id>/demo {demo:true}`，只能勾超级管理员自己传的、处理完的录像）。演示账号只看得到勾了的录像，别的真人录像都看不到。
- **登录：**`POST /api/v1/auth/demo {email:"appreview@ba.llmat.dev", password}` → 和 Apple / Google 登录一样返回 `{ token, expiresAt, …/me 的字段 }`，`via: "demo"`、`demo: true`、`role: "viewer"`、`status: "active"`。演示账号永远是只读的普通用户（`users.demo = 1`），成员页改它的角色或「能用 Mac 分析」都不生效。审核员在 App 里删除它也可以，下次用密码登录会重新建。

### 手机上分析完，上传结果

谁能用：超级管理员，和开了「能用 Mac 分析」的成员（只能传到自己建的录像里）。

1. `POST /api/v1/videos` `{ source: "device", filename, size?, contentType?, title?, options: { mode: "singles"|"doubles" }, meta?, device? }` → 201，返回录像（`source: "device"`、`status: "uploaded"`、`job.status: "processing"`、`job.node` = `device`，默认 `iPhone`）。不传原片，`size` 只用来显示。手机分析的录像不占「同时最多 2 段」的名额。
2. 传结果文件，和 Mac 节点一样：小文件 `PUT /api/v1/videos/{id}/results/<name>`（body 就是文件内容）；大文件 `POST …/results/<name>/multipart` 拿 `uploadId`，`PUT …/multipart?uploadId=…&part=N`（除最后一片外每片至少 5 MiB，大小一样）记下返回的 `{partNumber, etag}`，最后 `POST …/multipart?uploadId=…` `{ parts: [...] }`。文件名和 Mac 的一样（`review.summary.json`、卡片 PNG、`combined.mp4` …），网页和 App 的结果页不用区分来源。
3. `POST /api/v1/videos/{id}/device-status` `{ status: "done" }` → 完成，网页和球友就能看到。也可以是 `{ status: "processing", stage?, progress? }`（在手机上重新分析时）或 `{ status: "failed", error }`。

这种录像 Mac 不会领；「重新处理」、准备标注材料返回 409（没有原片，要在手机上重新分析）；下载原片返回 410。

### 需要用户在外面配的

- **Google**：在网页登录用的同一个 Google Cloud 项目里建一个「iOS」类型的 OAuth 客户端，Bundle ID 填 `dev.llmat.badmintonanalysis`，把客户端 ID 加成仓库 secret `GOOGLE_OAUTH_IOS_CLIENT_ID`（部署时写进 Worker 的 `GOOGLE_IOS_CLIENT_ID`；不是秘密，但放 secret 方便部署流程统一处理）。
- **Apple**：Apple 开发者后台给 App ID `dev.llmat.badmintonanalysis` 打开「Sign in with Apple」能力（Xcode 里加 capability 也会打开）。可选（删除账号时撤销授权，Apple 要求）：Keys 里建一个勾了「Sign in with Apple」的密钥，下载 .p8，把 Team ID、Key ID、.p8 全文加成仓库 secret `APPLE_TEAM_ID`、`APPLE_KEY_ID`、`APPLE_PRIVATE_KEY`，再跑一次部署。
