"""Command line: `badminton <command> ...`  (run `badminton -h`)."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(prog="badminton", description="羽毛球视频分析工具")
    sub = p.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("info", help="查看视频参数（分辨率、帧率、是否 HDR）和可用的推理后端")
    s.add_argument("video")

    s = sub.add_parser("sdr", help="把 iPhone 的 HDR 视频转成 SDR（颜色不发灰）")
    s.add_argument("video")
    s.add_argument("output")
    s.add_argument("--height", type=int, help="同时缩放到这个高度，例如 4K 转 1080")

    s = sub.add_parser("calibrate", help="在画面上点球场标记点，保存成 court.json")
    s.add_argument("video")
    s.add_argument("-o", "--output", default=None, help="默认是视频同名的 .court.json")
    s.add_argument("--time", type=float, default=1.0, help="用第几秒的画面来点（秒）")
    s.add_argument("--points", help="不开窗口，直接给点：name=x,y;name=x,y;...")
    s.add_argument("--auto", action="store_true", help="自动标定：检测白色球场线并拟合标准球场，不用手点")
    s.add_argument("--hint", help="自动标定时指定要哪片场地：场地内任意一点的像素坐标 x,y（画面里有多片场地时用）")
    s.add_argument("--frames", type=int, default=5, help="自动标定取几帧做中值（去掉走动的人），默认 5；1 = 只用一帧")
    s.add_argument("--every", type=float, help="自动标定后每隔这么多秒再对一次线，报告机位漂移")
    s.add_argument("--lens", default="auto",
                   help="镜头畸变（0.5x 超广角会把直线拍弯）：auto = 从球场线估计，只有明显改善时才采用（默认）；"
                        "none = 不校正；k1 或 k1,k2 = 直接给参数；也可以给同一台手机、同一镜头之前标定出的 court.json，沿用它的镜头参数")

    s = sub.add_parser("skeleton", help="第 1 步：输出叠加骨架的视频和每帧的姿态数据")
    s.add_argument("video")
    s.add_argument("-o", "--output", help="输出视频，默认是 <视频名>.skeleton.mp4")
    s.add_argument("--court", help="calibrate 生成的 court.json；不给就不滤掉场外的人")
    s.add_argument("--singles", action="store_true", help="单打：每边只保留 1 人")
    s.add_argument("--start", type=float, default=0.0, help="从第几秒开始")
    s.add_argument("--duration", type=float, help="只处理这么多秒")
    s.add_argument("--stride", type=int, default=2, help="每 N 帧跑一次模型（默认 2，60fps 视频即 30 次/秒）")
    _model_args(s)
    s.add_argument("--no-court", action="store_true", help="不画球场线")
    s.add_argument("--show-roi", action="store_true", help="画出检测区域")
    s.add_argument("--full-frame", action="store_true", help="在整幅画面上检测，不裁到球场区域")
    s.add_argument("--encoder", default="libx264", help="ffmpeg 编码器，Mac 上可用 h264_videotoolbox")
    s.add_argument("--region", help="分析区域 JSON（网页上画的）：脚不在区域里的人不算")

    s = sub.add_parser("bench", help="测速：比较不同推理后端的速度")
    s.add_argument("video")
    s.add_argument("--court")
    s.add_argument("--frames", type=int, default=120)
    s.add_argument("--devices", default="auto,cpu", help="逗号分隔：auto, coreml, cuda, tensorrt, cpu")
    s.add_argument("--mode", default="balanced", choices=["lightweight", "balanced", "performance"])

    s = sub.add_parser("profile", help="分段计时：时间花在模型推理还是前后处理、解码编码上")
    s.add_argument("video")
    s.add_argument("--court")
    s.add_argument("--frames", type=int, default=120)
    s.add_argument("--start", type=float, default=0.0, help="从第几秒开始取帧")
    s.add_argument("--mode", default="balanced", choices=["lightweight", "balanced", "performance"])
    s.add_argument("--device", default="auto", help="分段计时用的后端")
    s.add_argument("--devices", help="单模型测试要比较的后端，逗号分隔；默认 CPU 加几种 Core ML 设置")
    s.add_argument("--runs", type=int, default=100, help="单模型测试每种设置跑几次")
    s.add_argument("--singles", action="store_true")
    s.add_argument("--json", help="把结果另存成 JSON")

    for name, helptext in (("label", "第 2 步：给跟踪到的球员起名字（每局一次）"),
                           ("movement", "第 2 步：跑动卡片和统计 JSON；双打同时出第 3 步的站位报告"),
                           ("positioning", "第 3 步：双打站位报告（前后/左右站位、轮转、搭档间距、空当）")):
        s = sub.add_parser(name, help=helptext)
        s.add_argument("video")
        s.add_argument("--court", required=True, help="calibrate 生成的 court.json")
        s.add_argument("--data", help="skeleton 生成的 .npz，默认 <视频名>.skeleton.npz")
        s.add_argument("--players", help="球员名字文件，默认 <视频名>.players.json")
        s.add_argument("--singles", action="store_true", help="单打：每边 1 人（默认从数据里判断）")
        s.add_argument("--points", help="points 生成的 .points.json：回合就用它的（从第一拍到最后一拍），和得失分表、回合视频是同一套；"
                                        "不给就按球员的跑动猜回合")
        s.add_argument("--no-appearance", action="store_true", help="不读视频比对球衣颜色（更快，双打交叉换位时容易换错编号）")
        s.add_argument("--cuts", help="剪辑过的视频：剪辑点的时间（秒），逗号分隔；跑动不跨这些点计算。换镜头会自动识别，同一机位拼接要手动给")
        s.add_argument("--start", type=float, default=0.0, help="从第几秒开始统计（跳过开头还在摆手机的部分）")
        if name == "label":
            s.add_argument("--names", help='直接给名字："1=小王,2=小李"；不给就在终端里逐个输入')
            s.add_argument("--time", type=float, help="用第几秒的画面标编号，默认找所有人都在场的第一帧")
        else:
            s.add_argument("-o", "--out-dir", help="输出目录，默认和视频同目录")
            s.add_argument("--shuttle", help="可选：TrackNetV3 的 _ball.csv，只用来对照回合切分")

    s = sub.add_parser("shuttle", help="羽毛球轨迹（TrackNetV3，原生 Core ML），输出每帧球的位置 CSV")
    s.add_argument("video")
    s.add_argument("-o", "--output", help="输出 CSV，默认 <视频名>.shuttle.csv")
    s.add_argument("--tracknet-dir", help="TrackNetV3 文件夹（只在第一次转换模型时需要），也可用环境变量 TRACKNETV3_DIR")
    s.add_argument("--model-dir", help="用这个文件夹里的 Core ML 模型（比如微调后的，见 docs/tracknet_finetune.md），默认用缓存里的")
    s.add_argument("--compute-units", default="ALL", choices=["ALL", "CPU_AND_NE", "CPU_AND_GPU", "CPU_ONLY"])
    s.add_argument("--no-inpaint", action="store_true", help="不用 InpaintNet 补短暂丢失")
    s.add_argument("--max-frames", type=int, help="只处理前 N 帧（试跑）")
    s.add_argument("--overlay", action="store_true", help="同时输出画了轨迹的视频 <视频名>.shuttle.mp4")
    s.add_argument("--court", help="球场标定：给了就用改进的选点（去掉静止干扰点、场地上方空间、按轨迹连续性挑点）")
    s.add_argument("--raw-output", help="另存 TrackNetV3 原版逐帧选点的结果（用来对比）")
    s.add_argument("--skeleton", help="和 --court 一起用：skeleton 的 .npz（本场球员）。从来没靠近本场球员手腕的飞行算别的场地的")
    s.add_argument("--region", help="分析区域 JSON（网页上画的，见 region.py）：区域外的候选点直接丢掉")
    s.add_argument("--no-tracks", action="store_true",
                   help="和 --court 一起用：不按整段飞行挑本场的球（每帧只看 0.3 以上的候选，旧的选法）")
    s.add_argument("--frame-step", type=int, default=1,
                   help="每 N 帧送一帧给模型；60fps 视频建议 2（TrackNetV3 是用 30fps 训练的），跳过的帧用插值补")
    s.add_argument("--resize", default="pil", choices=["pil", "area"],
                   help="缩小画面的方法：pil 和 TrackNetV3 原版一样（默认）；area 稍快但位置稍有偏差")
    s.add_argument("--zoom", type=float, default=1.0,
                   help="分块放大：除了整帧，再把画面切成每块为整帧 1/N 大小的小块分别找球（远处的球在整帧里不到 1 像素时用，"
                        "4K 0.5x 建议 3）。给了 --court 就只切球场上方的空间。会启用按轨迹选点")
    s.add_argument("--window-step", type=int, default=1,
                   help="每 N 个窗口跑一次 TrackNet（1 = 和原版一样，每帧 8 个窗口取平均；4 = 每帧 2 个窗口，计算量降到 1/4）")

    s = sub.add_parser("overlay", help="把羽毛球轨迹画到视频上（通常是 skeleton 输出的骨架视频），得到球场线+骨架+球轨迹的合成视频")
    s.add_argument("video", help="底图视频，例如 <视频名>.skeleton.mp4")
    s.add_argument("--shuttle", required=True, help="badminton shuttle 输出的 CSV")
    s.add_argument("-o", "--output", help="默认 <视频名>.combined.mp4")
    s.add_argument("--tail", type=int, default=15, help="轨迹尾巴保留几帧")

    s = sub.add_parser("stabilize", help="手持或晃动的视频：把每一帧对齐到参考帧，之后才能用一次标定")
    s.add_argument("video")
    s.add_argument("output")
    s.add_argument("--ref-time", type=float, required=True, help="参考帧在第几秒（选一帧球场线清楚、人少挡线的）")
    s.add_argument("--start", type=float, default=0.0)
    s.add_argument("--duration", type=float)
    s.add_argument("--floor-from", type=float, help="只用画面这个高度比例以下的特征点（地面），例如 0.45")

    s = sub.add_parser("cut", help="剪掉死球时间：输出只有回合的精简视频和最长回合集锦")
    s.add_argument("video")
    s.add_argument("--rallies", help="只按这个 movement 生成的 .movement.json 剪（不看 points.json）。默认 <视频名>.movement.json（先在输出目录找，再在视频旁边找）")
    s.add_argument("-o", "--out-dir", help="输出目录，默认和视频同目录")
    s.add_argument("--pre", type=float, default=2.0, help="每个回合开头往前多留几秒（回合切分的开头会晚 1–2 秒）")
    s.add_argument("--points", help="points 生成的 .points.json：有它就按它的回合剪（和得失分表是同一套回合），默认在 movement.json 旁边找")
    s.add_argument("--post", type=float, help="每个回合结尾多留几秒（默认：按 points.json 剪时 2 秒，按 movement.json 剪时 1 秒）")
    s.add_argument("--merge-gap", type=float, default=1.0, help="留白后相隔不到这么多秒的两段直接连起来")
    s.add_argument("--top", type=int, default=3, help="集锦取最长的几个回合；0 表示不出集锦")
    s.add_argument("--no-label", action="store_true", help="不在画面左上角标「回合 3/7 · 36 秒」")
    s.add_argument("--encoder", default="libx264", help="ffmpeg 编码器，Mac 上可用 h264_videotoolbox（更快）")

    s = sub.add_parser("analyze", help="一键处理：标定（已有就沿用）→ 骨架 → 跑动卡片 → 双打站位报告")
    s.add_argument("video")
    s.add_argument("--court", help="court.json，默认 <视频名>.court.json；没有就先打开窗口点标记点")
    s.add_argument("-o", "--out-dir", help="输出目录，默认 <视频名>_analysis/")
    s.add_argument("--singles", action="store_true")
    s.add_argument("--names", help='球员名字："1=小王,2=小李,3=老张,4=老刘"（编号见 players.png）')
    s.add_argument("--force", action="store_true", help="骨架数据已存在也重新跑")
    s.add_argument("--no-skeleton-video", action="store_true", help="不输出骨架视频（快一些）")
    s.add_argument("--stride", type=int, default=2)
    s.add_argument("--duration", type=float, help="只处理前多少秒（试跑）")
    s.add_argument("--cuts")
    s.add_argument("--no-cut", action="store_true", help="不剪精简视频和最长回合集锦")
    s.add_argument("--points", help="points 生成的 .points.json：跑动统计的回合用它的（得失分表的回合）。第一次分析还没有它，"
                                    "击球和得失分算完后带着它再运行一次（骨架不会重跑）")
    s.add_argument("--region", help="分析区域 JSON（网页上画的）：传给骨架，脚不在区域里的人不算")
    _model_args(s)

    s = sub.add_parser("annotate", help="标注羽毛球位置（浏览器里逐帧确认或点击），为微调 TrackNetV3 准备数据")
    s.add_argument("video")
    s.add_argument("--court", help="球场标定，默认 <视频名>.court.json（有的话）；第一次运行要跑一遍 TrackNetV3 时用")
    s.add_argument("--shuttle", help="已有的预测 CSV（badminton shuttle 的输出）；不给就自己跑一遍并缓存到 <视频名>.annotate.npz")
    s.add_argument("--raw", help="和 --shuttle 一起用：TrackNetV3 原版逐帧选点的 CSV（--raw-output），两者不一致的帧优先看")
    s.add_argument("--rallies", help="回合列表：badminton movement 生成的 .movement.json，默认 <视频名>.movement.json；没有就按球出现的时段切")
    s.add_argument("--labels", help="标注文件，默认 <视频名>.labels.csv（旁边还有同名 .json 记录谁、什么时候标的）")
    s.add_argument("--annotator", help="标注人的名字，默认是系统用户名")
    s.add_argument("--port", type=int, default=8765)
    s.add_argument("--prefill", type=int, default=0, metavar="N",
                   help="把模型最没把握的 N 个回合先用模型预测填上（标成「机器预标注」，没人看过，默认不会被导出）")
    s.add_argument("--no-serve", action="store_true", help="只准备文件（预测缓存、--prefill），不启动网页")
    s.add_argument("--no-browser", action="store_true", help="不自动打开浏览器")
    s.add_argument("--tracknet-dir", help="TrackNetV3 文件夹（只在第一次转换模型时需要）")

    s = sub.add_parser("annotate-export", help="把标注好的回合导出成 TrackNetV3 训练用的目录（帧、csv、背景图，按回合分 train/val）")
    s.add_argument("videos", nargs="+", help="标注过的视频（旁边要有 <视频名>.labels.csv）")
    s.add_argument("-o", "--out-dir", default="data/tracknet_finetune", help="导出目录，默认 data/tracknet_finetune")
    s.add_argument("--val-frac", type=float, default=0.2, help="多大比例的回合留作验证集（默认 0.2，至少 1 个回合）")
    s.add_argument("--include-unreviewed", action="store_true", help="没人看过的机器预标注也导出（只用来试流程，不要拿来训练）")
    s.add_argument("--full-size", action="store_true", help="帧按视频原始分辨率保存（默认缩到模型输入的 512x288，和推理时完全一样）")

    s = sub.add_parser("annotate-pack", help="为手机网页上的标注准备材料：挑模型最没把握的几个回合，切成图片，连同预测写进一个目录")
    s.add_argument("video")
    s.add_argument("-o", "--out-dir", required=True, help="输出目录（rally-<k>.bin 和 state.json）；里面已有 state.json 时沿用上次的回合")
    s.add_argument("--court", help="球场标定，默认 <视频名>.court.json（有的话）")
    s.add_argument("--rallies", help="回合列表：badminton movement 生成的 .movement.json；没有就按球出现的时段切")
    s.add_argument("--count", type=int, default=3, help="挑几个回合（默认 3）")
    s.add_argument("--fresh", action="store_true", help="不用缓存的预测，重新跑一遍 TrackNetV3（换了权重会自动重跑）")
    s.add_argument("--tracknet-dir", help="TrackNetV3 文件夹（只在第一次转换模型时需要）")

    s = sub.add_parser("annotate-strokes", help="为手机网页上标注击球类型准备材料：每拍一段小视频（框出击球人），连同模型的判断")
    s.add_argument("video")
    s.add_argument("-o", "--out-dir", required=True, help="输出目录（strokes.mp4 和 strokes.state.json）")
    s.add_argument("--court", required=True, help="calibrate 生成的 court.json")
    s.add_argument("--analysis-dir", help="analyze 的输出目录（找 .skeleton.npz、.shuttle.csv、.players.json、.strokes.json）；默认视频所在目录")
    s.add_argument("--singles", action="store_true", help="单打：每边 1 人（默认从数据里判断）")

    s = sub.add_parser("review", help="第 4 步：AI 赛后点评（大模型只读程序算出的数字，不看视频）")
    s.add_argument("inputs", nargs="+", metavar="ANALYSIS_JSON", help="movement.json，可再加 positioning.json")
    s.add_argument("--ask", help="追问一个问题（沿用同一份数据和已有的点评）")
    s.add_argument("--previous", help="上一次的 review.summary.json，用来比较")
    s.add_argument("--model", default=None, help="Anthropic 模型，默认 claude-sonnet-5-5")
    s.add_argument("--court", help="court.json：算出相机高度和每人的位置误差，写进数据质量说明")
    s.add_argument("--shuttle", help="羽毛球轨迹 CSV：每个回合里球被检测到的比例（需要 --video 或 --fps）")
    s.add_argument("--video", help="分析用的视频，只用来读帧率")
    s.add_argument("--fps", type=float, help="羽毛球 CSV 的帧率")
    s.add_argument("--shuttle-offset", type=float, default=0.0, help="羽毛球 CSV 第 0 帧在统计时间轴上的秒数")
    s.add_argument("--shuttle-accuracy", type=float, help="人工核对过的羽毛球位置正确率（%%），写进数据质量说明")
    s.add_argument("--technique", help="badminton technique 输出的 technique.json：击球类型和每拍动作和职业的比较")
    s.add_argument("--points", help="badminton points 输出的 points.json：每个回合谁赢、每人各类击球次数和失误")
    s.add_argument("--response", help="把聊天模型的回答（文本文件）导入，生成 Markdown 和 HTML 报告")
    s.add_argument("--api", action="store_true",
                   help="通过 Anthropic API 直接出点评（需要 ANTHROPIC_API_KEY；只发送统计摘要文字）。不加就只写提示词文件，不联网")
    s.add_argument("-o", "--out-dir", help="输出目录，默认和第一个输入同目录")

    s = sub.add_parser("node", help="处理节点：从 ba.llmat.dev 取手机上传的录像，在本机分析，把结果传回去")
    s.add_argument("--url", help="网站地址，默认 https://ba.llmat.dev")
    s.add_argument("--work-dir", help="原片和结果放在哪，默认 ~/badminton_uploads")
    s.add_argument("--once", action="store_true", help="处理完排队中的录像就退出，不常驻")
    s.add_argument("--interval", type=float, default=15.0, help="没有任务时每隔多少秒查一次，默认 15")
    s.add_argument("action", nargs="?", default="run", choices=["run", "install", "uninstall", "start", "stop", "status"],
                   help="不写就是在前台运行。install：装成 macOS 的后台服务（登录后自动启动，崩溃自动重启）；"
                        "uninstall：卸载服务；start / stop / status：启动、停止、查看这个服务")

    s = sub.add_parser("dashboard", help="处理节点的面板：只在这台 Mac 上能打开的网页，看状态、队列、CPU/GPU/NPU，启动和停止节点")
    s.add_argument("--port", type=int, default=8787, help="端口，默认 8787")
    s.add_argument("--open", action="store_true", help="启动后在浏览器里打开")
    s.add_argument("action", nargs="?", default="run", choices=["run", "install", "uninstall"],
                   help="不写就是在前台运行。install：装成后台服务，登录后一直开着；uninstall：卸载")

    s = sub.add_parser("hits", help="击球时刻和击球人（球轨迹转折 + 手腕速度），输出带数据来源标记的事件 JSON")
    s.add_argument("video")
    s.add_argument("--court", required=True, help="calibrate 生成的 court.json")
    s.add_argument("--shuttle", help="badminton shuttle 输出的 CSV，默认 <视频名>.shuttle.csv")
    s.add_argument("--data", help="skeleton 生成的 .npz（建议 --stride 1 逐帧跑），默认 <视频名>.skeleton.npz")
    s.add_argument("--players", help="球员名字文件，默认 <视频名>.players.json")
    s.add_argument("--singles", action="store_true", help="单打：每边 1 人（默认从数据里判断）")
    s.add_argument("-o", "--out-dir", help="输出目录，默认和视频同目录")
    s.add_argument("--no-wrist", action="store_true", help="只用球轨迹，不用手腕速度（对比用）")
    s.add_argument("--classifier", default="bounce", choices=["bounce", "full", "off"],
                   help="击球/落地分类器（权重在 ~/.cache/badminton/hit_classifier.json，没有就不用）：bounce 只压低像落地的候选"
                        "（默认，各种画面都不变差），full 按击球概率加减分（转播画面上更准，手机录像上会漏拍），off 不用")
    s.add_argument("--no-refine", action="store_true", help="不按球轨迹折点微调击球帧")
    s.add_argument("--no-side-model", action="store_true",
                   help="不用「哪一边打的」模型（权重在 ~/.cache/badminton/hit_side_model.json，没有就不用），只靠轮流击球判断上下半场")
    s.add_argument("--labels", help="人工标注的击球 CSV（Frame, Player, Note），给了就报告准确率、召回率和 F1")
    s.add_argument("--manual", help="人工核对过的击球 CSV：不做识别，直接写成来源为「人工」的击球文件")

    s = sub.add_parser("strokes", help="每次击球的技术类型（BST 模型 + 直线/对角、平高/高远规则），单打双打都可以")
    s.add_argument("video")
    s.add_argument("--court", required=True, help="calibrate 生成的 court.json")
    s.add_argument("--shuttle", help="badminton shuttle 输出的 CSV，默认 <视频名>.shuttle.csv")
    s.add_argument("--data", help="skeleton 生成的 .npz（要 --stride 1 逐帧跑），默认 <视频名>.skeleton.npz")
    s.add_argument("--hits", help="badminton hits 输出的 hits.json（或带 frame、player 列的 CSV）；不给就当场识别")
    s.add_argument("--players", help="球员名字文件，默认 <视频名>.players.json")
    s.add_argument("--singles", action="store_true", help="单打：每边 1 人（默认从数据里判断）")
    s.add_argument("--weights", nargs="+", help="BST 不合并类别的权重 bst_CG_AP_JnB_bone*.pt，"
                   "默认 ~/codebase/third_party/BST_weights/weight/bst_CG_AP_JnB_bone.pt")
    s.add_argument("--doubles-model", default="off", help="双打类型模型（DShuttleNet 训练，scripts/train_stroke_classifier.py）："
                   "off（默认，只用 BST）、auto（缓存目录里有就用）或权重路径；单打不用它。"
                   "转播双打上比 BST 准，手机录像上还没看出更好，见 docs/stroke_types.md")
    s.add_argument("--physics", default="auto", help="按飞行判大类的模型（scripts/train_stroke_physics.py）：auto（默认，"
                   "缓存目录里有 stroke_physics.json 就用）、off 或权重路径；只用于双打。看的是击球人离网多远、对方在哪里接、"
                   "飞了多久、是不是头顶击球，不看画面，见 docs/stroke_types.md")
    s.add_argument("--no-video", action="store_true", help="不输出带类型标签的视频")
    s.add_argument("-o", "--out-dir", help="输出目录，默认和视频同目录")

    s = sub.add_parser("technique", help="按击球类型量动作：击球点、发力顺序、转体、起跳、步幅等（要先跑 strokes）")
    s.add_argument("video")
    s.add_argument("--court", required=True, help="calibrate 生成的 court.json")
    s.add_argument("--strokes", help="badminton strokes 输出的 strokes.json，默认 <视频名>.strokes.json")
    s.add_argument("--data", help="skeleton 生成的 .npz（逐帧），默认 <视频名>.skeleton.npz")
    s.add_argument("--singles", action="store_true", help="单打：每边 1 人（要和跑 strokes 时一样）")
    s.add_argument("--shuttle", help="badminton shuttle 输出的 CSV，默认 <视频名>.shuttle.csv；用来认持拍手（离球近的手）")
    s.add_argument("--sides", default="near", choices=["near", "far", "both"],
                   help="分析哪边的球员，默认 near（远端人太小，姿态不准）")
    s.add_argument("--include-review", action="store_true", help="类型没把握的击球也算")
    s.add_argument("--reference", default="auto", help="参考分布：auto（默认，自带的职业近端参考，FineBadminton 14 场）、"
                   "none（不比）或 technique-ref 生成的 JSON；偏离参考 10%%/90%% 的数写进提示")
    s.add_argument("-o", "--out-dir", help="输出目录，默认和视频同目录")

    s = sub.add_parser("points", help="每个回合谁赢、怎么结束，每人各类击球次数、制胜球和失误（要先跑 strokes）")
    s.add_argument("video")
    s.add_argument("--court", required=True, help="calibrate 生成的 court.json")
    s.add_argument("--strokes", help="badminton strokes 输出的 strokes.json，默认 <视频名>.strokes.json")
    s.add_argument("--data", help="skeleton 生成的 .npz，默认 <视频名>.skeleton.npz")
    s.add_argument("--shuttle", help="badminton shuttle 输出的 CSV，默认 <视频名>.shuttle.csv")
    s.add_argument("--players", help="球员名字文件，默认 <视频名>.players.json")
    s.add_argument("--singles", action="store_true", help="单打：每边 1 人（要和跑 strokes 时一样）")
    s.add_argument("--labels", help="结果页上人标的谁赢（frame,winner,note），默认 <视频名>.points.labels.csv，有就用")
    s.add_argument("-o", "--out-dir", help="输出目录，默认和视频同目录")

    s = sub.add_parser("technique-ref", help="把多个 technique.json 合成参考分布（每种球每个指标的百分位）")
    s.add_argument("output", help="输出的参考 JSON")
    s.add_argument("inputs", nargs="+", help="badminton technique 输出的 *.technique.json")
    s.add_argument("--min-n", type=int, default=10, help="一个指标至少要这么多拍才进参考，默认 10")

    s = sub.add_parser("findings", help="教练报告的发现：按 16 条规则从统计里挑出每位球员的 1 个优点和最多 2 个改进点")
    s.add_argument("movement", help="badminton movement 输出的 *.movement.json；同目录同名的 positioning / strokes / points / "
                   "technique / review.summary 会自动读入")
    s.add_argument("--summary", help="review 的 *.review.summary.json（里面有每人的位置误差），默认找同目录同名的")
    s.add_argument("--quiet", action="store_true", help="只列选出的发现，不列每条规则的数")
    s.add_argument("-o", "--out-dir", help="输出目录，默认和输入同目录")

    s = sub.add_parser("coach-report", help="教练报告：每位球员一份短报告（模板拼出来的，不用大模型），并写出给大模型润色用的短提示词")
    s.add_argument("findings", help="badminton findings 输出的 *.findings.json")
    s.add_argument("-o", "--out-dir", help="输出目录，默认和输入同目录")

    a = p.parse_args(argv)
    return {"info": cmd_info, "findings": cmd_findings, "coach-report": cmd_coach_report, "hits": cmd_hits, "sdr": cmd_sdr, "calibrate": cmd_calibrate,
            "skeleton": cmd_skeleton, "bench": cmd_bench, "profile": cmd_profile,
            "label": cmd_label, "movement": cmd_movement, "shuttle": cmd_shuttle,
            "stabilize": cmd_stabilize, "overlay": cmd_overlay, "annotate": cmd_annotate,
            "annotate-export": cmd_annotate_export, "annotate-pack": cmd_annotate_pack, "annotate-strokes": cmd_annotate_strokes, "positioning": cmd_positioning,
            "analyze": cmd_analyze, "review": cmd_review, "cut": cmd_cut, "node": cmd_node, "dashboard": cmd_dashboard, "strokes": cmd_strokes,
            "technique": cmd_technique, "technique-ref": cmd_technique_ref,
            "points": cmd_points}[a.cmd](a)


def _model_args(s: argparse.ArgumentParser) -> None:
    s.add_argument("--mode", default="balanced", choices=["lightweight", "balanced", "performance"],
                   help="模型大小；远端球员小、姿态不准时用 performance")
    s.add_argument("--device", default="auto", help="auto（默认）、coreml、cuda、tensorrt、cpu")
    s.add_argument("--det-model", help="自定义检测模型 .onnx 或 .zip；coco = 只用 COCO 训练的 YOLOX-m（先运行 scripts/export_yolox_coco_coreml.py）")
    s.add_argument("--pose-model", help="自定义姿态模型 .onnx 或 .zip")


def cmd_info(a) -> int:
    from .pose import available_providers, resolve_device
    from .video import probe

    info = probe(a.video)
    print(f"分辨率 {info.width}x{info.height}，{info.fps:.2f} fps，{info.frames} 帧，编码 {info.codec}")
    print(f"色彩传输 {info.color_transfer or '未知'}，{'HDR：建议先运行 badminton sdr' if info.is_hdr else 'SDR'}")
    print(f"ONNX Runtime 后端：{', '.join(available_providers())}；auto 会选 {resolve_device('auto')}")
    return 0


def cmd_sdr(a) -> int:
    from .video import to_sdr

    to_sdr(a.video, a.output, a.height)
    print(f"已写入 {a.output}")
    return 0


def cmd_calibrate(a) -> int:
    import cv2
    import numpy as np

    from .calibrate import click_points, parse_points
    from .court import CourtCalibration
    from .render import draw_court, draw_markers
    from .video import probe, read_frame

    info = probe(a.video)
    idx = int(a.time * (info.fps or 30))
    if info.frames:
        idx = min(idx, info.frames - 1)
    try:
        lens = _lens_option(a.lens)
    except ValueError as e:
        print(e)
        return 2
    if a.auto:
        return _calibrate_auto(a, info, idx, lens)
    frame = read_frame(a.video, idx)
    points = parse_points(a.points) if a.points else click_points(frame)
    if not points:
        print("已取消")
        return 1
    size = (frame.shape[1], frame.shape[0])
    if lens == "auto":
        from .autocal import estimate_lens

        try:
            lens = estimate_lens(frame, CourtCalibration(points, size))
        except (ValueError, np.linalg.LinAlgError):  # too few or degenerate points: reported below, without a lens
            lens = None
    calib = CourtCalibration(points, size, lens)
    out = Path(a.output or Path(a.video).with_suffix(".court.json"))
    calib.save(out)
    preview = frame.copy()
    draw_court(preview, calib, (0, 255, 0), 2)
    draw_markers(preview, calib)
    cv2.imwrite(str(out.with_suffix(".png")), preview)
    print(f"已保存 {out}（预览图 {out.with_suffix('.png')}）")
    print(f"平均重投影误差 {calib.reprojection_error_px:.1f} 像素")
    _print_lens(calib, a.lens)
    suspect = calib.suspect_point()
    if suspect and calib.reprojection_error_px > 3 and suspect[1] < calib.reprojection_error_px / 2:
        print(f"  {suspect[0]} 可能点偏了：去掉它后其余点的误差降到 {suspect[1]:.1f} 像素，建议重点")
    if len(points) < 6:
        print("提示：只点了 4–5 个点，远端精度会差一些，建议再加发球线交点")
    return 0


def _lens_option(spec: str):
    """--lens: 'auto', None, or a Lens (from numbers or from another court.json)."""
    from .lens import parse_lens

    if spec.strip().lower() == "auto":
        return "auto"
    if spec.endswith(".json"):
        from .court import CourtCalibration

        if not Path(spec).exists():
            raise ValueError(f"找不到 {spec}")
        return CourtCalibration.load(spec).lens
    return parse_lens(spec)


def _print_lens(calib, spec: str) -> None:
    import numpy as np

    lens = calib.lens
    if lens is None:
        if spec.strip().lower() == "auto":
            print("镜头畸变：球场线没有明显弯曲，不做校正")
        return
    w, h = calib.frame_size
    corner = float(np.hypot(*(lens.undistort([(0.0, 0.0)], (w, h))[0] - (0.0, 0.0))))
    how = "从球场线估计" if spec.strip().lower() == "auto" else "按 --lens 给定"
    print(f"镜头畸变（{how}）：k1={lens.k1:.4f}, k2={lens.k2:.4f}，画面角上的点校正 {corner:.0f} 像素；"
          f"同一台手机同一镜头的其他视频可以用 --lens {lens.k1:.4f},{lens.k2:.4f} 沿用")


def _calibrate_auto(a, info, idx: int, lens="auto") -> int:
    """calibrate --auto: fit the court to the white lines, no clicking."""
    import cv2
    import numpy as np

    from .autocal import AutoCalibrationError, auto_calibrate, intersection_distance_px, median_frame, track
    from .render import draw_court, draw_markers
    from .video import read_frame

    if a.every is not None and a.every <= 0:
        print("--every 必须大于 0 秒")
        return 2
    fps = info.fps or 30
    last = info.frames - 1 if info.frames else None
    # a few frames half a second apart: the median keeps the floor and drops the players
    wanted = [idx + int(round(k * 0.5 * fps)) for k in range(max(1, a.frames))]
    frames = [read_frame(a.video, i) for i in wanted if last is None or i <= last]
    frame = median_frame(frames)
    hint = tuple(float(v) for v in a.hint.split(",")) if a.hint else None
    out = Path(a.output or Path(a.video).with_suffix(".court.json"))
    try:
        res = auto_calibrate(frame, hint, lens=lens)
    except AutoCalibrationError as e:
        print(f"自动标定失败：{e}")
        bad = getattr(e, "result", None)
        if bad is not None:  # show what was found, but do not save it as the calibration
            preview = frames[0].copy()
            draw_court(preview, bad.calib, (0, 0, 255), 2)
            rejected = out.with_suffix(".rejected.png")
            cv2.imwrite(str(rejected), preview)
            print(f"  找到的最好结果画在 {rejected}（红线），没有保存标定")
        print("请换一个球场线清楚、少有人挡的时刻（--time），或用 --hint x,y 指定场地，"
              "或者改用手动标定：badminton calibrate 视频（不加 --auto）")
        return 2
    calib = res.calib
    calib.save(out)
    preview = frames[0].copy()
    draw_court(preview, calib, (0, 255, 0), 2)
    draw_markers(preview, calib)
    cv2.imwrite(str(out.with_suffix(".png")), preview)
    print(f"已保存 {out}（预览图 {out.with_suffix('.png')}，请看一眼绿线是否压在白线上）")
    print(f"置信度 {res.confidence:.0%}（投影的球场线落在白线上的比例），"
          f"对上 {res.lines_found}/{res.lines_visible} 条线，离白线平均 {res.mean_distance_px:.1f} 像素")
    _print_lens(calib, a.lens)
    cam_side = calib.to_image(np.array([(0.0, 0.0)]))[0]
    print(f"近端左角在画面 ({cam_side[0]:.0f}, {cam_side[1]:.0f})；如果选错了场地，用 --hint x,y 指定")
    if a.every:
        if not info.frames:
            print("不知道视频总帧数，无法检查漂移")
            return 0
        print(f"机位漂移（每 {a.every:g} 秒对一次线，和第 {a.time:g} 秒比，画面内交点的像素偏移）：")
        worst = 0.0
        t = a.time + a.every
        while int(t * fps) <= last:
            cur = track(read_frame(a.video, int(t * fps)), calib)
            if cur is None:
                print(f"  {t:7.1f}s  找不到球场（机位大幅变化或线被挡住）")
            else:
                mean, mx = intersection_distance_px(calib, cur.calib, in_frame=True)
                if not np.isfinite(mx):
                    print(f"  {t:7.1f}s  原来的球场线交点都不在画面里了（机位大幅变化）")
                    worst = mx
                    t += a.every
                    continue
                worst = max(worst, mx)
                print(f"  {t:7.1f}s  平均 {mean:5.1f}  最大 {mx:5.1f}  置信度 {cur.confidence:.0%}")
            t += a.every
        if not np.isfinite(worst):
            print("机位变化太大：建议先运行 badminton stabilize 再标定")
        elif worst > 5:
            print(f"最大漂移 {worst:.1f} 像素：建议先运行 badminton stabilize 再标定")
        else:
            print(f"最大漂移 {worst:.1f} 像素：机位稳定")
    return 0


def _estimator(a):
    from .pose import PoseEstimator

    est = PoseEstimator(mode=a.mode, device=a.device, det_model=getattr(a, "det_model", None),
                        pose_model=getattr(a, "pose_model", None))
    print(f"推理后端：{est.device}；检测 {est.providers['det'][0]}，姿态 {est.providers['pose'][0]}")
    return est


def cmd_skeleton(a) -> int:
    from .court import CourtCalibration
    from .pipeline import SkeletonOptions, print_progress, run_skeleton

    calib = CourtCalibration.load(a.court) if a.court else None
    if calib is None:
        print("提示：没有给 --court，场外的人也会画上骨架。先运行 badminton calibrate。")
    est = _estimator(a)
    out = Path(a.output or Path(a.video).with_suffix(".skeleton.mp4"))
    opts = SkeletonOptions(
        stride=a.stride, start_s=a.start, duration_s=a.duration,
        players_per_side=1 if a.singles else 2, draw_court=not a.no_court,
        draw_roi=a.show_roi, use_roi=not a.full_frame, encoder=a.encoder, region=_load_region(a.region),
    )
    res = run_skeleton(a.video, est, out, out.with_suffix(".npz"), calib, opts, print_progress)
    print(f"已写入 {out} 和 {out.with_suffix('.npz')}")
    print(f"总耗时 {res['elapsed_s']:.1f} 秒；{est.timing.summary()}")
    return 0


def cmd_bench(a) -> int:
    from .court import CourtCalibration, detection_roi
    from .players import court_box_filter
    from .pose import PoseEstimator
    from .video import read_frames

    calib = CourtCalibration.load(a.court) if a.court else None
    roi = detection_roi(calib) if calib else None
    keep = court_box_filter(calib) if calib else None
    frames = [f for _, f in read_frames(a.video, 0, a.frames)]
    results = {}
    for dev in a.devices.split(","):
        est = PoseEstimator(mode=a.mode, device=dev.strip())
        est(frames[0], roi, keep)  # warm-up: Core ML compiles the model on first run
        est.timing = type(est.timing)()
        for f in frames:
            est(f, roi, keep)
        results[f"{dev}->{est.device}"] = est.timing.summary()
        print(f"{dev}（{est.device}，{est.providers['det'][0]}）：{est.timing.summary()}")
    print(json.dumps(results, ensure_ascii=False, indent=2))
    return 0


def _model_inputs(est, video: str, frame_idx: int, calib) -> dict:
    """Real input tensors for the single-model benchmark, made with rtmlib's own
    preprocessing from one video frame (detector: the court crop; pose: the
    first person found, or the whole frame if nobody is)."""
    import numpy as np

    from .court import detection_roi
    from .video import read_frame

    frame = read_frame(video, frame_idx)
    x0, y0, x1, y1 = detection_roi(calib) if calib is not None else (0, 0, frame.shape[1], frame.shape[0])
    det_img, _ = est.det.preprocess(frame[y0:y1, x0:x1])
    res = est(frame, (x0, y0, x1, y1))
    bbox = res.bboxes[0] if len(res) else [0, 0, frame.shape[1], frame.shape[0]]
    pose_img, _, _ = est.pose.preprocess(frame, bbox)
    to_nchw = lambda im: np.ascontiguousarray(im.transpose(2, 0, 1)[None], dtype=np.float32)  # noqa: E731
    return {"检测": to_nchw(det_img), "姿态": to_nchw(pose_img)}


def cmd_profile(a) -> int:
    from .court import CourtCalibration
    from .pose import PoseEstimator
    from .profiling import bench_model, bench_native, default_device_matrix, pipeline
    from .video import probe

    calib = CourtCalibration.load(a.court) if a.court else None
    est = PoseEstimator(mode=a.mode, device=a.device)
    report: dict = {"mode": a.mode, "device": est.device, "providers": est.providers}

    print(f"== 1. 整条流程分段计时（{est.device}，{a.mode}，{a.frames} 帧）==")
    fps = probe(a.video).fps or 30
    timer, n, wall = pipeline(a.video, est, calib, a.frames, 1 if a.singles else 2,
                              start_frame=int(a.start * fps))
    rows = sorted(timer.table(n), key=lambda r: -r[1])
    measured = sum(r[1] for r in rows)
    print(f"{'阶段':<14}{'ms/帧':>8}{'占比':>8}{'ms/次':>8}{'次数':>7}")
    for name, per_frame, per_call, calls in rows:
        print(f"{name:<14}{per_frame:8.1f}{100 * per_frame / max(1e-9, 1000 * wall / max(1, n)):7.0f}%{per_call:8.2f}{calls:7d}")
    wall_ms = 1000 * wall / max(1, n)
    print(f"{'其他（未单独计时）':<14}{wall_ms - measured:8.1f}{100 * (wall_ms - measured) / max(1e-9, wall_ms):7.0f}%")
    print(f"{'合计（实测墙钟）':<14}{wall_ms:8.1f}      -> {1000 / max(1e-9, wall_ms):.1f} 帧/秒（每帧都跑模型）")
    model_ms = sum(r[1] for r in rows if "模型推理" in r[0])
    print(f"其中模型推理 {model_ms:.1f} ms/帧，占 {100 * model_ms / max(1e-9, wall_ms):.0f}%；其余是 Python/numpy/解码/编码")
    report["pipeline"] = {"frames": n, "wall_ms_per_frame": wall_ms,
                          "stages": [dict(zip(("stage", "ms_per_frame", "ms_per_call", "calls"), r)) for r in rows]}

    devices = a.devices.split(",") if a.devices else default_device_matrix()
    inputs = _model_inputs(est, a.video, int(a.start * fps), calib)
    print(f"\n== 2. 单独测模型（固定输入，每种设置 {a.runs} 次）==")
    print(f"{'模型':<10}{'后端设置':<42}{'ms/次':>8}{'Core ML 接管节点':>18}{'分段':>6}")
    report["models"] = []
    for label, tool in (("检测", est.det), ("姿态", est.pose)):
        for dev in devices:
            r = bench_model(tool.onnx_model, dev.strip(), a.runs, x=inputs[label])
            cov = f"{r.coreml_nodes}/{r.graph_nodes}" if r.graph_nodes else "-"
            part = str(r.partitions) if r.partitions is not None else "-"
            ms = f"{r.ms_per_run:8.2f}" if not r.error else "    失败"
            print(f"{label:<10}{dev:<42}{ms}{cov:>18}{part:>6}" + (f"  {r.error[:80]}" if r.error else ""))
            report["models"].append({"model": label, **r.__dict__})
        if hasattr(tool, "model"):  # native Core ML: time MLModel.predict on the same input
            r = bench_native(tool.model, inputs[label], a.runs)
            dev = f"coremlnative（{r.device}）"
            print(f"{label:<10}{dev:<42}{r.ms_per_run:8.2f}{'整图':>18}{'1':>6}")
            report["models"].append({"model": label, **r.__dict__})
    if a.json:
        Path(a.json).write_text(json.dumps(report, ensure_ascii=False, indent=2, default=str))
        print(f"\n已保存 {a.json}")
    return 0


def _tracking(a):
    import numpy as np

    from .court import CourtCalibration
    from .tracking import load_npz, player_names, track_players, video_features, write_auto_names

    video = Path(a.video)
    data_path = Path(a.data) if a.data else video.with_suffix(".skeleton.npz")
    if not data_path.exists():
        raise SystemExit(f"找不到 {data_path}：先运行 badminton skeleton，或用 --data 指定 .npz")
    data = load_npz(data_path)
    if getattr(a, "start", 0.0):
        keep = data["time_s"] >= a.start
        data = {k: (v[keep] if isinstance(v, np.ndarray) and v.ndim and len(v) == len(keep) else v)
                for k, v in data.items()}
    calib = CourtCalibration.load(a.court)
    if a.singles:
        per_side = 1
    else:  # most people seen on one half in a frame
        counts = [max(((data["side"][i] == s) & data["valid"][i]).sum() for s in (0, 1)) for i in range(len(data["valid"]))]
        per_side = int(np.percentile(counts, 90)) if counts else 2
        per_side = min(2, max(1, per_side))
    features, cuts = (None, None) if a.no_appearance else video_features(video, data)
    if a.cuts:
        cuts = np.zeros(len(data["time_s"]), bool) if cuts is None else cuts
        for c in (float(v) for v in a.cuts.split(",") if v.strip()):
            k = int(np.searchsorted(data["time_s"], c))
            if 0 < k < len(cuts):
                cuts[k] = True
    if cuts is not None and cuts.any():
        print(f"视频里有 {int(cuts.sum())} 处剪辑切换（{', '.join(f'{t:.1f}' for t in data['time_s'][cuts])} 秒），跑动不跨切换点计算")
    tracking = track_players(data, calib, per_side, features, cuts=cuts)
    names_path = Path(a.players) if a.players else video.with_suffix(".players.json")
    if tracking.identity:
        write_auto_names(tracking, names_path)
        for side, rep in tracking.identity.items():
            how = {"ok": "按衣着认人", "same_dress": "两人衣着太像，只按位置认", "no_clothes": "没看清衣着，只按位置认"}
            print(f"{'近' if side == 'near' else '远'}端：{how.get(rep['status'], rep['status'])}"
                  + (f"（{'、'.join(rep['players'])}）" if rep.get("players") else ""))
    names = player_names(names_path)
    for t in tracking.tracks:
        t.name = names.get(str(t.id), "")
    return tracking, data, names_path


def cmd_label(a) -> int:
    import cv2
    import numpy as np

    from .render import draw_text
    from .video import probe, read_frame

    tracking, data, names_path = _tracking(a)
    if not tracking.tracks:
        print("没有跟踪到球员")
        return 1
    seen = np.stack([t.seen for t in tracking.tracks], axis=1)
    if a.time is not None:
        i = int(np.argmin(np.abs(tracking.time_s - a.time)))
    else:
        i = int(np.argmax(seen.sum(1)))
    frame = read_frame(a.video, int(tracking.frame[i]))
    scale = probe(a.video).height / 1080
    for t in tracking.tracks:
        if t.det_index[i] < 0:
            continue
        x0, y0, x1, y1 = data["bbox"][i, t.det_index[i]].astype(int)
        cv2.rectangle(frame, (x0, y0), (x1, y1), (0, 255, 255), max(1, int(2 * scale)))
        # OpenCV's font has no Chinese: such names would come out as "???", the web page shows them beside
        label = f"{t.id}" + (f" {t.name}" if t.name and t.name.isascii() else "")
        cv2.putText(frame, label, (x0, max(30, y0 - 10)), cv2.FONT_HERSHEY_SIMPLEX, 1.4 * scale, (0, 0, 0),
                    int(8 * scale), cv2.LINE_AA)
        cv2.putText(frame, label, (x0, max(30, y0 - 10)), cv2.FONT_HERSHEY_SIMPLEX, 1.4 * scale, (0, 255, 255),
                    int(3 * scale), cv2.LINE_AA)
    draw_text(frame, f"{tracking.time_s[i]:.1f}s")
    png = names_path.with_suffix(".png")
    cv2.imwrite(str(png), frame)
    print(f"编号画在 {png}（第 {tracking.time_s[i]:.1f} 秒）")
    ids = [t.id for t in tracking.tracks]
    if a.names:
        names = {}
        for pair in (x.strip() for x in a.names.replace("，", ",").split(",")):
            k, sep, v = pair.partition("=")
            if not pair:
                continue
            if not sep or not k.strip().isdigit() or not v.strip():
                print(f'看不懂 "{pair}"：格式是 --names "1=小王,2=小李"')
                return 1
            names[int(k)] = v.strip()
    elif sys.stdin.isatty():
        names = {}
        for tid in ids:
            n = input(f"{tid} 号是谁（回车跳过）：").strip()
            if n:
                names[tid] = n
    else:
        print('看一眼图片，然后用 --names "1=名字,2=名字" 再运行一次')
        return 0
    unknown = set(names) - set(ids)
    if unknown:
        print(f"没有这些编号：{sorted(unknown)}；现有编号 {ids}")
        return 1
    names_path.write_text(json.dumps({str(k): v for k, v in sorted(names.items())}, ensure_ascii=False, indent=2))
    print(f"已保存 {names_path}：" + "，".join(f"{k}={v}" for k, v in sorted(names.items())))
    return 0


def _points_rallies(a) -> list | None:
    """--points: the recording's rallies as its points.json has them (None: not given, or it has none)."""
    if not getattr(a, "points", None):
        return None
    from .points import program_rallies

    try:
        return program_rallies(json.loads(Path(a.points).read_text())) or None
    except ValueError as e:
        raise SystemExit(f"{a.points} 的回合有问题：{e}")


def cmd_movement(a) -> int:
    from .card import render_card
    from .movement import analyse, json_ready, shuttle_agreement

    tracking, _, _ = _tracking(a)
    result = analyse(tracking, _points_rallies(a))
    video = Path(a.video)
    out_dir = Path(a.out_dir) if a.out_dir else video.parent
    out_dir.mkdir(parents=True, exist_ok=True)
    if a.shuttle:
        result["shuttle_check"] = shuttle_agreement(a.shuttle, tracking.frame, result["_in_play"])
    how = "按击球分出" if result.get("rallies_from") == "points" else "按跑动切出"
    print(f"视频 {result['duration_s']:.0f} 秒，{how} {len(result['rallies'])} 个回合，回合内共 {result['in_play_s']:.0f} 秒")
    for p, tr, (pos, _) in zip(result["players"], tracking.tracks, result["_smoothed"]):
        png = render_card(p, pos, result["_in_play"], out_dir / f"{video.stem}.movement.{p['id']}.png")
        print(f"  {p['id']} {p['name']}（{'近端' if p['side'] == 'near' else '远端'}）：{p['distance_m']:.0f} 米，"
              f"最高 {p['max_speed_mps']:.1f} 米/秒，平均 {p['mean_speed_mps']:.1f} 米/秒，冲刺 {p['sprints']} 次，"
              f"腾空/异常 {p['airborne_frames']} 帧 -> {png}")
    if "shuttle_check" in result:
        c = result["shuttle_check"]
        print(f"和 TrackNetV3 对照：{c['agreement_pct']:.0f}% 的帧一致（回合内球在飞 {c['in_play_shuttle_moving_pct']:.0f}%，"
              f"死球时间球在飞 {c['dead_shuttle_moving_pct']:.0f}%）")
    out_json = out_dir / f"{video.stem}.movement.json"
    out_json.write_text(json.dumps(json_ready(result), ensure_ascii=False, indent=1))
    print(f"统计已写入 {out_json}")
    _positioning(tracking, result["_in_play"], video, out_dir)
    return 0


def _positioning(tracking, in_play, video: Path, out_dir: Path) -> list:
    from .positioning import analyse_pairs, json_ready, render_pair_card, summary_lines

    reports = analyse_pairs(tracking, in_play)
    if not reports:
        return []
    print("双打站位：")
    for n, rep in enumerate(reports, 1):
        for line in summary_lines(rep):
            print("  " + line)
        png = out_dir / f"{video.stem}.positioning.{rep['side']}.png"
        render_pair_card(rep, png)
        print(f"  -> {png}")
    out_json = out_dir / f"{video.stem}.positioning.json"
    out_json.write_text(json.dumps([json_ready(r) for r in reports], ensure_ascii=False, indent=1))
    print(f"站位统计已写入 {out_json}")
    return reports


def cmd_positioning(a) -> int:
    from .movement import analyse

    tracking, _, _ = _tracking(a)
    video = Path(a.video)
    out_dir = Path(a.out_dir) if a.out_dir else video.parent
    out_dir.mkdir(parents=True, exist_ok=True)
    reports = _positioning(tracking, analyse(tracking, _points_rallies(a))["_in_play"], video, out_dir)
    if not reports:
        print("没有哪一边正好有两名球员，站位报告只用于双打")
        return 1
    return 0


def cmd_analyze(a) -> int:
    """Chain the steps through the same CLI entry points, reusing what exists."""
    video = Path(a.video)
    out_dir = Path(a.out_dir or video.parent / f"{video.stem}_analysis")
    out_dir.mkdir(parents=True, exist_ok=True)
    court = Path(a.court or video.with_suffix(".court.json"))
    if not court.exists():
        if not sys.stdin.isatty():
            raise SystemExit(f"没有 {court}：先运行 badminton calibrate {video}（在窗口里点球场标记点）")
        print("== 1/4 标定球场 ==")
        if main(["calibrate", str(video), "-o", str(court)]) != 0:
            return 1
    else:
        print(f"== 1/4 沿用球场标定 {court} ==")
    data = out_dir / f"{video.stem}.skeleton.npz"
    stale = data.exists() and court.stat().st_mtime > data.stat().st_mtime
    if stale:
        print(f"球场标定 {court} 比骨架数据新，骨架重新跑（球场坐标要用新标定）")
    if data.exists() and not a.force and not stale:
        print(f"== 2/4 沿用骨架数据 {data}（--force 重新跑）==")
    else:
        print("== 2/4 骨架 ==")
        args = ["skeleton", str(video), "--court", str(court), "-o", str(data.with_suffix(".mp4")),
                "--stride", str(a.stride), "--mode", a.mode, "--device", a.device]
        if a.singles:
            args.append("--singles")
        if a.duration:
            args += ["--duration", str(a.duration)]
        if a.region:
            args += ["--region", a.region]
        if a.det_model:
            args += ["--det-model", a.det_model]
        if a.pose_model:
            args += ["--pose-model", a.pose_model]
        if main(args) != 0:
            return 1
        if a.no_skeleton_video:
            data.with_suffix(".mp4").unlink(missing_ok=True)
    _ensure_clothes(video, data, court)
    players = out_dir / f"{video.stem}.players.json"
    common = [str(video), "--court", str(court), "--data", str(data), "--players", str(players)]
    if a.singles:
        common.append("--singles")
    if a.cuts:
        common += ["--cuts", a.cuts]
    if players.exists() and not a.names:
        print(f"== 3/4 沿用球员名字 {players} ==")
    else:
        print("== 3/4 球员编号 ==")
        if main(["label", *common] + (["--names", a.names] if a.names else [])) != 0:
            return 1
    print("== 4/4 跑动卡片和站位报告 ==")
    if main(["movement", *common, "-o", str(out_dir)] + (["--points", a.points] if a.points else [])) != 0:
        return 1
    if not a.no_cut:
        import shutil

        if shutil.which("ffmpeg"):
            print("== 剪掉死球时间 ==")
            main(["cut", str(video), "-o", str(out_dir)])  # a failed cut does not fail the analysis
        else:
            print("没有装 ffmpeg，跳过精简视频和集锦（brew install ffmpeg 之后运行 badminton cut）")
    report = {"video": str(video), "court": str(court)}
    for key, name in (("movement", "movement"), ("positioning", "positioning")):
        f = out_dir / f"{video.stem}.{name}.json"
        if f.exists():
            report[key] = json.loads(f.read_text())
    out = out_dir / f"{video.stem}.report.json"
    out.write_text(json.dumps(report, ensure_ascii=False, indent=1))
    print(f"\n全部结果在 {out_dir}/；汇总给 AI 点评用的数据：{out}")
    if not players.exists():
        print(f'看 {players.with_suffix(".png")} 里的编号，用 --names "1=...,2=..." 再运行一次就能带上名字（骨架不会重跑）')
    return 0


def _ensure_clothes(video: Path, data: Path, court: Path) -> None:
    """Older skeleton data has no clothes (what each player wears): look them up once, so that
    player ids can be fixed over the whole video (identity.py)."""
    import zipfile

    try:
        with zipfile.ZipFile(data) as z:
            if "clothes.npy" in z.namelist():
                return
    except (OSError, zipfile.BadZipFile):
        return
    from .clothes import add_to_npz
    from .court import CourtCalibration

    print("骨架数据里还没有衣着颜色，补看一遍视频（每 3 帧一次）")
    add_to_npz(data, video, CourtCalibration.load(court) if court.exists() else None)


def cmd_cut(a) -> int:
    from .cut import cut_match

    video = Path(a.video)
    out_dir = Path(a.out_dir) if a.out_dir else video.parent
    candidates = [Path(a.rallies)] if a.rallies else [d / f"{video.stem}.movement.json" for d in (out_dir, video.parent)]
    src = next((c for c in candidates if c.exists()), None)
    if src is None:
        print(f"找不到回合切分结果 {candidates[0]}：先运行 badminton movement {video} --court ...")
        return 1
    from .cut import rallies_for_cut

    points_path = Path(a.points) if a.points else src.with_name(f"{video.stem}.points.json")
    points = json.loads(points_path.read_text()) if points_path.exists() and (a.points or not a.rallies) else None
    try:
        rallies, post = rallies_for_cut(json.loads(src.read_text()), points)
    except ValueError as e:
        print(f"回合切分有问题，没有剪：{e}")
        return 1
    if not rallies:
        print(f"{src} 里没有切出回合，没有可剪的内容")
        return 1
    if a.post is None:
        a.post = post
    from .video import probe

    if probe(video).is_hdr:
        print("注意：这是 HDR 视频，直接剪出来颜色会发灰；建议先 badminton sdr 转成 SDR，再剪转好的那个（时间轴不变）")
    try:
        res = cut_match(video, rallies, out_dir, a.pre, a.post, a.merge_gap, a.top, not a.no_label, a.encoder)
    except RuntimeError as e:
        print(e)
        return 1
    r = res["rallies"]
    saved = f"，原视频 {r['source_s']:.0f} 秒，剪掉 {r['source_s'] - r['duration_s']:.0f} 秒" if r["source_s"] else ""
    print(f"精简视频：{len(rallies)} 个回合，{r['duration_s']:.0f} 秒{saved} -> {r['path']}")
    if "longest" in res:
        g = res["longest"]
        print(f"最长回合集锦：回合 {'、'.join(str(n) for n in g['numbers'])}，{g['duration_s']:.0f} 秒 -> {g['path']}")
    return 0


def cmd_overlay(a) -> int:
    import csv

    from .render import draw_shuttle_video

    with open(a.shuttle) as f:
        rows = [(int(r["Frame"]), int(r["Visibility"]), int(float(r["X"])), int(float(r["Y"]))) for r in csv.DictReader(f)]
    video = Path(a.video)
    stem = video.stem[: -len(".skeleton")] if video.stem.endswith(".skeleton") else video.stem
    out = Path(a.output or video.with_name(f"{stem}.combined.mp4"))
    draw_shuttle_video(video, rows, out, tail=a.tail)
    print(f"已写入 {out}")
    return 0


def cmd_stabilize(a) -> int:
    import numpy as np

    from .pipeline import print_progress
    from .stabilize import stabilize

    log = stabilize(a.video, a.output, a.ref_time, a.start, a.duration, progress=print_progress,
                    floor_from=a.floor_from)
    segs = log["still_segments"]
    still = sum(b - a + 1 for a, b in segs)
    n = len(log["H"])
    print(f"已写入 {a.output}：{n} 帧，镜头静止的 {len(segs)} 段共 {still} 帧（{100 * still / max(1, n):.0f}%），"
          f"其余 {n - still} 帧是镜头被碰动的过渡")
    return 0


def _load_region(path):
    if not path:
        return None
    from .region import Region

    region = Region.load(path)
    if region is None:
        print(f"分析区域 {path} 里没有有效的多边形，按整个画面分析")
    return region


def cmd_shuttle(a) -> int:
    from .pipeline import print_progress
    from .shuttle import row_sources, track_shuttle, write_csv

    from .video import probe

    video = Path(a.video)
    info = probe(video)
    if info.is_hdr:
        print("注意：这是 HDR 视频，颜色会发灰，球更难找。建议先运行 badminton sdr 转成 SDR")
    if a.frame_step == 1 and info.fps and info.fps > 45:
        print(f"提示：视频是 {info.fps:.0f} fps，TrackNetV3 是用 30 fps 训练的，可以试试 --frame-step 2")
    out = Path(a.output or video.with_suffix(".shuttle.csv"))
    calib = None
    if a.court:
        from .court import CourtCalibration

        calib = CourtCalibration.load(a.court)
    views = None
    if a.zoom > 1:
        from .shuttle import tile_views
        from .shuttle_path import far_roi

        size = (info.width, info.height)
        roi = far_roi(calib, size) if calib else None
        if calib and roi is None:
            print("分块：按球场标定，球在整帧里处处都够大，不需要分块")
        else:
            views = tile_views(size, a.zoom, roi)
            print(f"分块：整帧加 {len(views) - 1} 块（每块 {views[1][2] - views[1][0]}x{views[1][3] - views[1][1]}，"
                  f"{'只切球离镜头远、在整帧里太小的那部分画面' if roi else '没有球场标定，切整个画面'}），"
                  f"TrackNet 的计算量是不分块、窗口步长 1 时的 {len(views) / a.window_step:.1f} 倍")
    pick_path = bool(a.court or views)
    from .shuttle_tracks import judges_courts

    by_tracks = bool(judges_courts(calib) and not views and not a.no_tracks)  # needs the full frame's peaks
    debug = ({"weak": []} if by_tracks else {}) if pick_path else None
    rows, tm = track_shuttle(video, a.tracknet_dir, a.compute_units, inpaint=not a.no_inpaint,
                             max_frames=a.max_frames, progress=print_progress, resize=a.resize,
                             frame_step=a.frame_step, debug=debug, model_dir=a.model_dir, views=views,
                             window_step=a.window_step)
    measured = list(tm.measured)
    region = _load_region(a.region)
    if region is not None:
        if debug:
            for key in ("weak", "candidates"):
                if isinstance(debug.get(key), list):
                    debug[key] = region.filter_points(debug[key], (512, 288))  # heatmap pixels of the full frame
        if not pick_path:  # the reference per-frame choice: just blank the frames whose shuttle is outside
            size = (info.width, info.height)
            rows = [(f, 0, 0, 0) if vis and not region.contains_px(x, y, size) else (f, vis, x, y)
                    for f, vis, x, y in rows]
            measured = [m and r[1] for m, r in zip(measured, rows)]
        print(f"分析区域：{len(region.keep)} 块只看、{len(region.drop)} 块抹掉，区域外的球不算")
    if a.raw_output:
        write_csv(rows, a.raw_output, row_sources(rows, measured))
    if by_tracks:
        from .shuttle_tracks import rows_from_peaks

        hands = None
        if a.skeleton:
            from .shuttle_tracks import hands_from_skeleton

            hands = hands_from_skeleton(a.skeleton, calib, len(rows))
        rows = rows_from_peaks(debug["weak"], (info.width, info.height), calib, measured=measured,
                               fps=info.fps, frame_step=a.frame_step, n_frames=len(rows), hands=hands)
    elif pick_path:
        from .shuttle_path import rows_from_candidates

        rows = rows_from_candidates(debug["candidates"], (info.width, info.height), calib, measured=measured,
                                    fps=info.fps, frame_step=a.frame_step, n_frames=len(rows))
    write_csv(rows, out, row_sources(rows, measured))
    seen = sum(r[1] for r in rows)
    filled = seen - sum(1 for r, m in zip(rows, measured) if r[1] and m)
    print(f"已写入 {out}：{len(rows)} 帧，{seen} 帧有球（{100 * seen / max(1, len(rows)):.1f}%），"
          f"其中 {filled} 帧是插值补出来的（Source 列）")
    print(tm.summary())
    if a.overlay:
        from .render import draw_shuttle_video

        ov = out.with_suffix(".mp4")
        draw_shuttle_video(video, rows, ov)
        print(f"轨迹视频 {ov}")
    return 0


def cmd_hits(a) -> int:
    from . import hits as H
    from .court import CourtCalibration

    video = Path(a.video)
    out_dir = Path(a.out_dir) if a.out_dir else video.parent
    data_path = Path(a.data) if a.data else video.with_suffix(".skeleton.npz")
    shuttle_path = Path(a.shuttle) if a.shuttle else video.with_suffix(".shuttle.csv")
    for path, how in ((data_path, "badminton skeleton --stride 1"), (shuttle_path, "badminton shuttle --court")):
        if not path.exists():
            raise SystemExit(f"找不到 {path}：先运行 {how}")
    names_path = Path(a.players) if a.players else video.with_suffix(".players.json")
    from .tracking import player_names

    names = player_names(names_path)
    per_side = 1 if a.singles else _players_per_side(data_path)
    hits, ctx = H.run(shuttle_path, data_path, CourtCalibration.load(a.court), per_side,
                      H.Options(use_wrist=not a.no_wrist, classifier=a.classifier, refine=not a.no_refine,
                                use_side=not a.no_side_model), names)
    fps = ctx["fps"]
    if a.classifier != "off" and ctx["model"] is None:
        print(f"没有击球分类器权重（{H.HIT_MODEL_FILE}），按不用分类器识别；训练方法见 scripts/train_hit_classifier.py")
    if ctx["stride"] > 1:
        print(f"注意：骨架数据是每 {ctx['stride']} 帧一次，手腕速度不准；建议用 badminton skeleton --stride 1 重跑")
    if a.labels:
        labels = H.load_labels(a.labels)
        n = sum(l["note"] != "ignore" for l in labels)
        print(f"对照 {a.labels}（{n} 拍）：")
        for tol_s in (0.1, 0.2):
            r = H.score_hits(hits, labels, int(round(tol_s * fps)))
            who = f"，击球人 {r['hitter_right']}/{r['hitter_checked']} 正确" if r["hitter_checked"] else ""
            print(f"  误差 ±{tol_s} 秒内算对：准确率 {100 * r['precision']:.1f}%，召回率 {100 * r['recall']:.1f}%，"
                  f"F1 {100 * r['f1']:.1f}%（对 {r['tp']}，多 {r['fp']}，漏 {r['fn']}）{who}")
    if a.manual:
        side_of = {p.id: ("near", "far")[p.side] for p in ctx["players"]}
        hits = H.manual_hits(H.load_labels(a.manual), side_of)
    doc = H.hits_json(hits, fps, str(video), {"shuttle": str(shuttle_path), "skeleton": str(data_path),
                                              "manual": a.manual or None,
                                              "classifier": a.classifier if ctx["model"] is not None else "off",
                                              "refine": not a.no_refine}, names)
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{video.stem}.hits.json"
    H.save(out, doc)
    H.write_csv(hits, fps, out.with_suffix(".csv"))
    H.review_page(doc, out.with_suffix(".html"), names)
    by_player: dict = {}
    for h in hits:
        by_player[h.get("player_id")] = by_player.get(h.get("player_id"), 0) + 1
    who = "，".join(f"{names.get(str(k), f'球员 {k}')} {v} 拍" for k, v in sorted(by_player.items(), key=lambda t: str(t[0])))
    print(f"{'人工核对的' if a.manual else '识别出'} {len(hits)} 次击球（{who}）")
    print(f"已写入 {out}（每个数值带来源标记）、{out.with_suffix('.csv').name}、"
          f"{out.with_suffix('.html').name}（用浏览器打开可逐拍核对并导出标注）")
    return 0


def cmd_strokes(a) -> int:
    import collections

    from . import strokes as ST
    from .court import CourtCalibration

    video = Path(a.video)
    out_dir = Path(a.out_dir) if a.out_dir else video.parent
    data_path = Path(a.data) if a.data else video.with_suffix(".skeleton.npz")
    shuttle_path = Path(a.shuttle) if a.shuttle else video.with_suffix(".shuttle.csv")
    for path, how in ((data_path, "badminton skeleton --stride 1"), (shuttle_path, "badminton shuttle --court")):
        if not path.exists():
            raise SystemExit(f"找不到 {path}：先运行 {how}")
    weights = [Path(w) for w in (a.weights or [ST.DEFAULT_WEIGHTS])]
    for w in weights:
        if not w.exists():
            raise SystemExit(f"找不到 BST 权重 {w}：下载办法见 docs/stroke_types.md")
    names_path = Path(a.players) if a.players else video.with_suffix(".players.json")
    from .tracking import player_names

    names = player_names(names_path)
    per_side = 1 if a.singles else _players_per_side(data_path)
    doubles = None
    if per_side == 2 and a.doubles_model != "off":
        from .stroke_model import STROKE_MODEL_FILE, StrokeClassifier

        doubles = StrokeClassifier.load(None if a.doubles_model == "auto" else a.doubles_model)
        if doubles is None and a.doubles_model != "auto":
            raise SystemExit(f"读不了双打类型模型 {a.doubles_model}")
        print("双打：类型用 DShuttleNet 训练的模型，BST 只在大类里细分" if doubles else
              f"没有双打类型模型（{STROKE_MODEL_FILE}），只用 BST；训练方法见 scripts/train_stroke_classifier.py")
    physics = None
    if per_side == 2 and a.physics != "off":
        physics = ST.load_physics(None if a.physics == "auto" else a.physics)
        if physics is None and a.physics != "auto":
            raise SystemExit(f"读不了按飞行判大类的模型 {a.physics}")
        if physics is not None:
            print("双打：每一拍再按飞行（离网距离、对方接球位置、飞行时间、是否头顶击球）核对大类")
    results, ctx = ST.run(shuttle_path, data_path, CourtCalibration.load(a.court), weights, a.hits, per_side, doubles, physics)
    doc = ST.strokes_json(results, ctx["fps"], str(video),
                          {"skeleton": str(data_path), "shuttle": str(shuttle_path), "hits": a.hits},
                          names, [str(w) for w in weights])
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{video.stem}.strokes.json"
    out.write_text(json.dumps(doc, ensure_ascii=False, indent=1))
    ST.write_csv(results, out.with_suffix(".csv"))
    for pid in sorted({r["player_id"] for r in results}, key=str):
        mine = [r for r in results if r["player_id"] == pid]
        kinds = collections.Counter(r["type"] for r in mine if not r["needs_review"])
        who = names.get(str(pid), f"球员 {pid}")
        print(f"  {who}：{len(mine)} 拍，有把握的 " + ("、".join(f"{k} {v}" for k, v in kinds.most_common()) or "无"))
    n_review = sum(r["needs_review"] for r in results)
    print(f"{len(results)} 次击球，其中 {n_review} 次没把握（概率低于 {ST.REVIEW_PROB:.0%}、更像未知、"
          f"或击球前后球员数据不全），需要人工看")
    print(f"已写入 {out}、{out.with_suffix('.csv').name}")
    if not a.no_video:
        mp4 = out_dir / f"{video.stem}.strokes.mp4"
        ST.draw_video(video, mp4, results, ctx["data"], ctx["tracking"])
        print(f"已写入 {mp4}（击球人头顶写类型；灰字带问号的是没把握的）")
    return 0


def cmd_technique(a) -> int:
    from . import technique as TQ
    from .court import CourtCalibration

    video = Path(a.video)
    out_dir = Path(a.out_dir) if a.out_dir else video.parent
    data_path = Path(a.data) if a.data else video.with_suffix(".skeleton.npz")
    strokes_path = Path(a.strokes) if a.strokes else out_dir / f"{video.stem}.strokes.json"
    for path, how in ((data_path, "badminton skeleton --stride 1"), (strokes_path, "badminton strokes")):
        if not path.exists():
            raise SystemExit(f"找不到 {path}：先运行 {how}")
    reference, ref_path = TQ.load_reference(a.reference)
    print(f"参考分布：{ref_path}" if ref_path else "没有参考分布：只用几条草稿规则提示")
    sides = ("near", "far") if a.sides == "both" else (a.sides,)
    per_side = 1 if a.singles else _players_per_side(data_path)
    shuttle_path = Path(a.shuttle) if a.shuttle else video.with_suffix(".shuttle.csv")
    if not shuttle_path.exists():
        print(f"没有 {shuttle_path}：持拍手只按手腕高度和速度认，低手位可能认错")
    results, fps = TQ.run(data_path, strokes_path, CourtCalibration.load(a.court), per_side, sides,
                          a.include_review, reference, shuttle_path)
    doc = TQ.technique_json(results, fps, str(video), {"skeleton": str(data_path), "strokes": str(strokes_path)},
                            Path(ref_path).name if ref_path else None, reference)
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{video.stem}.technique.json"
    out.write_text(json.dumps(doc, ensure_ascii=False, indent=1))
    TQ.write_csv(results, out.with_suffix(".csv"))
    ok = [r for r in results if r["ok"]]
    print(f"{len(results)} 拍进了分析（{'、'.join(sides)}），{len(ok)} 拍关节看得清、算出了指标")
    for g, gd in doc["summary"].items():
        print(f"  {g}：{gd['n']} 拍")
        for pid, pd in gd["players"].items():
            who = pd["name"] or f"球员 {pid}"
            parts = [f"{TQ.METRIC_NAMES[k].split('（')[0]} {pd[k]['mean']:.2f}±{pd[k]['std']:.2f}"
                     for k in ("contact_height", "wrist_speed", "turn", "jump", "stance") if k in pd]
            if "chain_order_ok_share" in pd:
                parts.append(f"发力顺序对 {pd['chain_order_ok_share']:.0%}")
            print(f"    {who}（{pd['n']} 拍）：" + "，".join(parts))
    print(f"已写入 {out}、{out.with_suffix('.csv').name}")
    return 0


def cmd_points(a) -> int:
    from . import points as PT
    from .court import CourtCalibration

    video = Path(a.video)
    out_dir = Path(a.out_dir) if a.out_dir else video.parent
    data_path = Path(a.data) if a.data else video.with_suffix(".skeleton.npz")
    strokes_path = Path(a.strokes) if a.strokes else out_dir / f"{video.stem}.strokes.json"
    shuttle_path = Path(a.shuttle) if a.shuttle else video.with_suffix(".shuttle.csv")
    for path, how in ((data_path, "badminton skeleton"), (shuttle_path, "badminton shuttle"),
                      (strokes_path, "badminton strokes")):
        if not path.exists():
            raise SystemExit(f"找不到 {path}：先运行 {how}")
    players = Path(a.players) if a.players else video.with_suffix(".players.json")
    from .tracking import player_names

    names = player_names(players)
    per_side = 1 if a.singles else _players_per_side(data_path)
    labels = Path(a.labels) if a.labels else video.with_suffix(".points.labels.csv")
    doc = PT.run(strokes_path, shuttle_path, data_path, CourtCalibration.load(a.court), per_side, names, labels)
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{video.stem}.points.json"
    out.write_text(json.dumps(doc, ensure_ascii=False, indent=1))
    print("\n".join(PT.summary_lines(doc)))
    print(f"已写入 {out}")
    return 0


def cmd_technique_ref(a) -> int:
    from . import technique as TQ

    docs = [json.loads(Path(p).read_text()) for p in a.inputs]
    ref = TQ.build_reference(docs, a.min_n)
    Path(a.output).write_text(json.dumps(ref, ensure_ascii=False, indent=1))
    for g, ms in ref["groups"].items():
        n = max((m["n"] for m in ms.values()), default=0)
        print(f"  {g}：{n} 拍，{len(ms)} 个指标")
    print(f"已写入 {a.output}")
    return 0


def _players_per_side(data_path: Path) -> int:
    import numpy as np

    from .tracking import load_npz

    data = load_npz(data_path)
    counts = [max(((data["side"][i] == s) & data["valid"][i]).sum() for s in (0, 1)) for i in range(len(data["valid"]))]
    return min(2, max(1, int(np.percentile(counts, 90)))) if counts else 2


def cmd_annotate(a) -> int:
    import numpy as np

    from . import annotate as an
    from .pipeline import print_progress
    from .video import probe

    video = Path(a.video)
    info = probe(video)
    cache = video.with_suffix(".annotate.npz")
    if a.shuttle:
        path = an.read_prediction_csv(a.shuttle, info.frames or None)
        raw = an.read_prediction_csv(a.raw, len(path)) if a.raw else None
        candidates = None
        print("用现成的预测 CSV：没有候选点和热力图分数，「没把握程度」只看两份结果是否一致和轨迹跳变")
    elif cache.exists():
        path, raw, candidates = an.load_predictions(cache)
        print(f"读入缓存的预测 {cache}")
    else:
        court = a.court or (video.with_suffix(".court.json") if video.with_suffix(".court.json").exists() else None)
        print("先跑一遍 TrackNetV3（只需一次，结果缓存下来）" + ("" if court else "；没有球场标定，选点不限制在场地上方"))
        path, raw, candidates = an.predict(video, court, a.tracknet_dir, print_progress)
        an.save_predictions(cache, path, raw, candidates)
        print(f"预测已缓存到 {cache}")
    fps = info.fps or 30.0
    n = len(path)
    rallies_file = a.rallies or (video.with_suffix(".movement.json") if video.with_suffix(".movement.json").exists() else None)
    if rallies_file:
        rallies = an.load_rallies(rallies_file, fps, n)
    else:
        rallies = an.rallies_from_predictions(path, fps) or [(0, n - 1)]
        print(f"没有回合列表（--rallies），按球出现的时段切成 {len(rallies)} 段")
    labels_csv = Path(a.labels) if a.labels else video.with_suffix(".labels.csv")
    store = an.LabelStore(labels_csv, {"file": video.name, "frames": n, "fps": fps, "size": [info.width, info.height]},
                          a.annotator, rallies)
    app = an.AnnotationApp(video, store, path, raw, candidates, rallies, fps, (info.width, info.height))
    if a.prefill:
        for i in app.order[:a.prefill]:
            k = an.prefill(store, rallies[i], path)
            print(f"回合 {i + 1}（第 {rallies[i][0]}–{rallies[i][1]} 帧）：预填 {k} 帧机器预标注（没人看过）")
    store.save()
    p = app.progress()
    print(f"{len(rallies)} 个回合共 {p['rally_frames']} 帧，已标 {p['done']} 帧，还剩 {p['left']} 帧，估计 {p['minutes_left']:.0f} 分钟")
    print(f"标注保存在 {labels_csv}（和 {store.meta_path.name}）")
    if a.no_serve:
        return 0
    try:
        server = an.make_server(app, a.port)
    except OSError as e:
        raise SystemExit(f"端口 {a.port} 用不了（{e}）：换一个 --port") from None
    url = f"http://localhost:{a.port}"
    print(f"在浏览器里打开 {url} 开始标注；标完按 Ctrl+C 结束（每一步都已自动保存）")
    if not a.no_browser:
        import webbrowser

        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print()
    finally:
        server.server_close()
        store.save()
    c = store.counts()
    print(f"已保存：确认 {c['human']} 帧，批量接受 {c['bulk']} 帧，拿不准 {c['skip']} 帧，机器预标注 {c['machine']} 帧")
    return 0


def cmd_annotate_pack(a) -> int:
    from .annotate_pack import pack
    from .pipeline import print_progress

    video = Path(a.video)
    court = a.court or (video.with_suffix(".court.json") if video.with_suffix(".court.json").exists() else None)
    state = pack(video, a.out_dir, court, a.rallies, a.fresh, a.count, a.tracknet_dir, print_progress)
    frames = sum(len(r["offsets"]) for r in state["rallies"])
    print(f"准备好 {len(state['rallies'])} 个回合、{frames} 帧，放在 {a.out_dir}")
    return 0


def cmd_annotate_strokes(a) -> int:
    from .pipeline import print_progress
    from .stroke_pack import pack

    state = pack(a.video, a.out_dir, a.court, a.analysis_dir, True if a.singles else None, progress=print_progress)
    n = len(state["strokes"])
    print(f"准备好 {n} 拍（其中 {sum(r['needs_review'] for r in state['strokes'])} 拍没把握），放在 {a.out_dir}")
    return 0


def cmd_annotate_export(a) -> int:
    from .annotate_export import export_dataset
    from .pipeline import print_progress

    items = []
    for v in a.videos:
        video = Path(v)
        labels = video.with_suffix(".labels.csv")
        if not labels.exists():
            raise SystemExit(f"找不到 {labels}：先运行 badminton annotate {video}")
        meta = labels.with_suffix(".json")
        rallies = json.loads(meta.read_text()).get("rallies") if meta.exists() else None
        items.append((video, labels, rallies))
    try:
        manifest = export_dataset(items, a.out_dir, a.val_frac, a.include_unreviewed, a.full_size, print_progress)
    except ValueError as e:
        raise SystemExit(str(e)) from None
    print()
    for m in manifest["matches"]:
        for split in ("train", "val"):
            segs = [s for s in m["segments"] if s["split"] == split]
            print(f"  {split}/match{m['match']}（{Path(m['video']).name}）：{len(segs)} 段，{sum(s['frames'] for s in segs)} 帧，"
                  f"其中 {sum(s['visible'] for s in segs)} 帧有球")
        if not any(s["split"] == "val" for s in m["segments"]):
            print("  注意：只有一个回合有标注，验证集是空的；TrackNetV3 的 train.py 需要验证集，请至少标两个回合")
    if a.include_unreviewed:
        print("注意：里面有没人看过的机器预标注，只能用来试流程，不要拿来训练")
    print(f"已导出到 {a.out_dir}（清单 manifest.json）；微调步骤见 docs/tracknet_finetune.md")
    return 0


def _service(label: str, action: str, args: list[str]) -> int:
    """install / uninstall / start / stop / status of one of the two launchd services."""
    from . import service

    if sys.platform != "darwin":
        raise SystemExit("后台服务只支持 macOS（launchd）")
    try:
        if action == "install":
            path = service.install(label, args)
            print(f"已安装并启动：{path}\n日志在 {service.log_path(label)}，登录后会自动启动。")
        elif action == "uninstall":
            service.uninstall(label)
            print("已停止并卸载。")
        elif action == "start":
            service.start(label)
            print("已启动。")
        elif action == "stop":
            service.stop(label)
            print("已停止。下次登录或 start 时再启动。")
        else:
            s = service.state(label)
            print("没有安装成服务" if not s["installed"] else f"运行中，进程 {s['pid']}" if s["pid"]
                  else "已停止" if not s["loaded"] or not s["lastExit"] else f"上次退出码 {s['lastExit']}，系统会重启它")
    except RuntimeError as e:
        raise SystemExit(str(e)) from None
    return 0


def cmd_dashboard(a) -> int:
    from . import dashboard, service

    if a.action != "run":
        code = _service(service.DASHBOARD, a.action, ["dashboard", "--port", str(a.port)])
        if a.action == "install":
            print(f"面板：http://localhost:{a.port}")
        return code
    return dashboard.run(a.port, a.open)


def cmd_node(a) -> int:
    from . import node, service

    if a.action != "run":
        extra = [x for flag, value in (("--url", a.url), ("--work-dir", a.work_dir)) if value for x in (flag, value)]
        return _service(service.NODE, a.action, ["node", *extra])

    return node.run(node.Config.load(a.url, a.work_dir), once=a.once, interval=a.interval)


def cmd_findings(a) -> int:
    from . import findings as fd
    from .review import stem_of

    path = Path(a.movement)
    stem = stem_of(path)

    def load(suffix):
        f = path.parent / f"{stem}.{suffix}.json"
        return json.loads(f.read_text()) if f.exists() else None

    summary = json.loads(Path(a.summary).read_text()) if a.summary else load("review.summary")
    doc = fd.find(json.loads(path.read_text()), load("positioning"), load("strokes"), load("points"), load("technique"),
                  fd.sigma_from_summary(summary), source=stem)
    out_dir = Path(a.out_dir) if a.out_dir else path.parent
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{stem}.findings.json"
    out.write_text(json.dumps(doc, ensure_ascii=False, indent=1))
    print("\n".join(fd.text_lines(doc, all_checks=not a.quiet)))
    print(f"已写入 {out}")
    return 0


def cmd_coach_report(a) -> int:
    from . import coach_report as cr

    path = Path(a.findings)
    doc = json.loads(path.read_text())
    out = cr.build_document(doc)
    md = []
    for rep in out["reports"]:
        times, values = cr.allowed_numbers(doc, rep["player_id"])
        bad = cr.check_numbers(rep["text"], times, values)
        if bad:  # the template must pass its own check: a bug, not a data problem
            raise SystemExit(f"{rep['name']} 的报告里有来源不明的数字：{bad}")
        md.append(f"## {rep['name']}\n\n{rep['text']}")
    out_dir = Path(a.out_dir) if a.out_dir else path.parent
    out_dir.mkdir(parents=True, exist_ok=True)
    stem = path.name.removesuffix(".findings.json")
    (out_dir / f"{stem}.coach.json").write_text(json.dumps(out, ensure_ascii=False, indent=1))
    (out_dir / f"{stem}.coach.md").write_text("\n".join(md))
    print("\n".join(md))
    print(f"已写入 {out_dir / (stem + '.coach.json')}")
    return 0


def cmd_review(a) -> int:
    from . import review as rv

    paths = [Path(x) for x in a.inputs]
    loaded = [(x, json.loads(x.read_text())) for x in paths]
    main = next(((x, d) for x, d in loaded if rv.is_movement(d)), None)
    if main is None:
        print("输入里没有跑动统计（badminton movement 生成的 .movement.json）")
        return 1
    path, movement = main
    stem = rv.stem_of(path)
    extras = {x.name[len(rv.stem_of(x)):].strip(".").removesuffix(".json") or x.stem: d
              for x, d in loaded if x is not path}
    calib = None
    if a.court:
        from .court import CourtCalibration

        calib = CourtCalibration.load(a.court)
    shuttle = None
    if a.shuttle:
        fps = a.fps
        if not fps and a.video:
            from .video import probe

            fps = probe(a.video).fps
        if not fps:
            print("--shuttle 需要帧率：加 --video <分析用的视频> 或 --fps 30")
            return 1
        shuttle = rv.shuttle_stats(a.shuttle, fps, movement.get("rallies", []), a.shuttle_offset)
    technique = None
    if a.technique:
        from .technique import digest

        technique = digest(json.loads(Path(a.technique).read_text()))
    points = None
    if a.points:
        from .points import digest as points_digest

        points = points_digest(json.loads(Path(a.points).read_text()))
    summary = rv.build_summary(movement, source=stem, extras=extras, calib=calib, shuttle=shuttle,
                               shuttle_accuracy_pct=a.shuttle_accuracy, technique=technique, points=points)
    previous = json.loads(Path(a.previous).read_text()) if a.previous else None
    out_dir = Path(a.out_dir) if a.out_dir else path.parent
    out_dir.mkdir(parents=True, exist_ok=True)
    out = lambda suffix: out_dir / f"{stem}.review.{suffix}"  # noqa: E731
    out("summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=1))
    model = a.model or rv.DEFAULT_MODEL
    # the API is only called when asked for (--api): a key in the environment alone is not consent
    use_api = bool(a.api) and not a.response
    if use_api and not rv.have_api_key():
        print("--api 需要先设置 ANTHROPIC_API_KEY（并安装 pip install -e \".[review]\"）")
        return 1

    def paste_instructions(prompt_path: Path, then: str) -> None:
        print(f"提示词已写入 {prompt_path}（只有数字和文字，不含视频和图片）")
        print("没有调用任何模型，也没有联网。两种办法：")
        print("  1. 加 --api 通过 Anthropic API 直接生成（需要 ANTHROPIC_API_KEY，" +
              ("已设置" if rv.have_api_key() else "现在没有设置") + "；只发送这个文件里的文字）；")
        print(f"  2. 把这个文件的全部内容贴进任意聊天模型，{then}")

    if a.ask:
        report_path = out("md")
        report = report_path.read_text() if report_path.exists() else None
        system, messages = rv.build_messages(summary, previous, report, a.ask)
        prompt_path = out("ask.prompt.txt")
        prompt_path.write_text(rv.prompt_file_text(system, messages))
        if not use_api:
            paste_instructions(prompt_path, "直接看它的回答。")
            return 0
        print(f"把 {prompt_path} 里的文字（{len(rv.prompt_file_text(system, messages))} 字）发送给 {model} ……")
        try:
            answer = rv.call_anthropic(system, messages, model)
        except rv.ReviewError as e:
            print(f"{e}\n提示词在 {prompt_path}，可以贴进任意聊天模型。")
            return 1
        with open(out("qa.md"), "a") as f:
            f.write(f"## 问：{a.ask.strip()}\n\n{answer}\n\n")
        print(answer)
        print(f"\n（{model} 回答；已追加到 {out('qa.md')}）")
        return 0

    system, messages = rv.build_messages(summary, previous)
    prompt_path = out("prompt.txt")
    prompt_path.write_text(rv.prompt_file_text(system, messages))
    out("request.json").write_text(json.dumps(rv.request_json(summary, previous, model), ensure_ascii=False, indent=1))
    if a.response:
        body, origin = Path(a.response).read_text(), f"点评文字从 {Path(a.response).name} 导入（聊天模型按提示词文件生成）"
    elif use_api:
        print(f"把 {prompt_path} 里的文字（{len(prompt_path.read_text())} 字）发送给 {model} ……")
        try:
            body = rv.call_anthropic(system, messages, model)
        except rv.ReviewError as e:
            print(f"{e}\n提示词在 {prompt_path}，可以贴进任意聊天模型，再用 --response 导入回答。")
            return 1
        origin = f"由 {model} 通过 Anthropic API 生成"
    else:
        paste_instructions(prompt_path, f"把回答存成文本文件，再运行：badminton review {path} --response 回答.md")
        return 0
    missing = rv.missing_sections(body)
    md = rv.report_markdown(summary, body, origin)
    out("md").write_text(md)
    out("html").write_text(rv.report_html(md, rv.find_cards(path, summary), f"赛后点评：{stem}"))
    print(md)
    if missing:
        print(f"注意：回答里缺少这些小节：{'、'.join(missing)}")
    print(f"报告：{out('md')}、{out('html')}；摘要：{out('summary.json')}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
