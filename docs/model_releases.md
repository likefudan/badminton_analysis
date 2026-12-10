# App 的分析模型：发布和记录

App 本身不带模型，第一次在手机上分析前从 ba.llmat.dev 下载当前版本（`GET /api/v1/models/manifest`，见 `ios/BadmintonAnalysis/Analysis/ModelStore.swift`）。每个发布的版本在仓库里有一份发布记录 `models/releases/<版本>.json`，git 历史就是发布历史；发布时记录也传到服务器，网站的「模型管理」页（`#/models`，超级管理员和管理员）按它显示。

## 发布一个新版本

```bash
python scripts/publish_app_models.py --out ~/ba-models          # 放好文件和 manifest.json（模拟器、BA Dev 用 -modelsDir 先试）
python scripts/model_release.py compare 旧任务文件夹 新任务文件夹   # 同一段录像新旧模型在 App 里的结果比一比
python scripts/model_release.py record ~/ba-models --note "为什么发这一版" \
    --iphone yolox_m_coco=9.1 --iphone rtmpose_m=1.2 --model-note yolox_m_coco="改了什么"
git add models/releases && git commit                            # 记录先进仓库
python scripts/publish_app_models.py --from ~/ba-models          # 传文件、传记录、最后切换线上清单
```

`record` 先跑发布前检查（`check` 单独也能跑）：

* 每个 Core ML 模型用 `MLComputePlan` 看每一层落在哪个计算单元。该跑神经引擎的模型有一层不在神经引擎上就报出来（这正是 2026-12-10 发现 YOLOX-m 和 RTMPose-m 慢的原因）。
* 在这台 Mac 上测速（App 用的计算单元，加 GPU 对照）。
* 和上一版相比变了的模型：同样的随机输入，以及一段录像里几帧真实画面上的检测人数、框和关键点差多少。

模型的版本号是它第一次发布的日期加内容哈希的前 8 位，模型没变就沿用原来的版本号。发布记录里每个文件放在哪里写在 `storage`（现在是 R2 的地址模板），以后换到别处（比如 Hugging Face）只改这里和清单的地址。

## 让每一层都在神经引擎上

`src/badminton/coreml_native.py` 转换前改写 ONNX 图。只留输出和旧模型逐位相同的改写：

* `chain_spp_pools`：SPP 里并排的 5×5、9×9、13×13 最大池化改成三个 5×5 串起来（SPPF）。Core ML 把 9×9、13×13 放在 CPU 上，整张图被切成「神经引擎 → CPU → 神经引擎」三段。取最大值没有舍入，所以改写后 YOLOX-m、RTMPose-m（1/2/4 人）在 Mac 的 CPU、GPU、神经引擎上对真实画面的输出都和旧模型逐位相同（34 到 40 帧）；iPhone 16 Pro Max 上三段录像（1080p 双打、4K 双打、单打）App 的人体记录和找球记录逐字节相同。节点只在必要时挪位置，其余顺序不变：整体重排过一次，GPU 上的结果就不再逐位相同。

试过但没留下的（输出不再逐位相同）：

* YOLOX 的 Focus（四个隔行隔列切片拼起来再卷积）换成一个 6×6、步长 2 的卷积：省约 1 ms，CPU 和 GPU 上分数最大差 0.06。
* RTMPose-m 末尾 7×7、768 → 17 的卷积（2 人、4 人版本里在 CPU 上）按输入通道拆成两半再相加，留在神经引擎上：Mac 上 4 人版 1.9 → 1.7 ms，求和顺序变了，输出最大差 0.06。真机上拆不拆骨架耗时一样。

| 模型 | 真机（iPhone 16 Pro Max）改之前 | 改之后 |
| --- | --- | --- |
| YOLOX-m 检测，1080p 双打 | 51.0 ms | 9.6 ms |
| 整体逐帧速度，1080p60 双打 40 秒 | 28.6 帧/秒 | 41.7 帧/秒 |
| 整体逐帧速度，4K60 双打 20 秒 | 22.9 帧/秒 | 30.7 帧/秒 |

`check` 对变了的模型逐个计算单元比较原始输出（`bit_identical`），`compare` 比较两次 App 分析的 people.log、shuttle.log 是否逐字节相同。

缓存里模型的文件名带着改写的名字（`REWRITES`），所以改写变了就会重新转换，不会拿到旧的。
