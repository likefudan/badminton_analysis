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

`src/badminton/coreml_native.py` 转换前改写 ONNX 图，数学上不变：

* `chain_spp_pools`：SPP 里并排的 5×5、9×9、13×13 最大池化改成三个 5×5 串起来（SPPF）。Core ML 把 9×9、13×13 放在 CPU 上，整张图被切成「神经引擎 → CPU → 神经引擎」三段。
* `split_wide_convs`：RTMPose-m 最后那层 7×7、768 → 17 的卷积在 2 人、4 人版本里落到 CPU，按输入通道拆成两个卷积再相加。

`scripts/export_yolox_coco_coreml.py` 另外把 YOLOX 的 Focus（四个隔行隔列切片拼起来再卷积）换成一个 6×6、步长 2 的卷积。

M5 Mac 上的神经引擎耗时（毫秒，交替测，中位数）：

| 模型 | 改之前 | 改之后 |
| --- | --- | --- |
| YOLOX-m 640 | 32.6 | 7.9 |
| RTMPose-m 1 人 | 2.4 | 0.7 |
| RTMPose-m 2 人 | 4.4 | 1.1 |
| RTMPose-m 4 人 | 7.9 | 1.7 |

缓存里模型的文件名带着改写的名字（`REWRITES`），所以改写变了就会重新转换，不会拿到旧的。
