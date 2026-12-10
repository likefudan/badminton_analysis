import SwiftUI

/// 「AI 教练」标签。状态和请求都是 ReviewTab 的（run、prompt），这里只是排版：
/// 报告和追问各一张卡片；在 App 里写要登录并开通，不登录可以复制提示词拿去问自己的 AI。
extension ReviewTab {
    var night: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("只根据算出来的数字写，没有看视频", systemImage: "sparkles")
                .font(.system(size: 13)).foregroundStyle(Night.secondary)
            if let r = model.report, !r.isEmpty {
                // 旧报告很长，下面那张「正在写」要滚到底才看得到：切走再回来是在最上面，所以上面也放一张
                if busy { nightBusy }
                MarkdownView(text: NameSwap.apply(r, video)).foregroundStyle(Night.text).nightCard(padding: 16)
            }
            if let a = model.answers, !a.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("追问").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
                    MarkdownView(text: NameSwap.apply(a, video)).foregroundStyle(Night.text)
                }
                .nightCard(padding: 16)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 14)).foregroundStyle(Night.red)
            }
            if busy {
                nightBusy
            } else if !canMake {
                if model.report == nil {
                    Text("这段录像没有可以写报告的统计摘要。").font(.system(size: 15)).foregroundStyle(Night.secondary).nightCard(padding: 16, radius: 20)
                }
            } else {
                nightLevels
                nightInApp
                nightOwnAI
            }
        }
    }

    /// 每位球员的水平：报告里的训练按它换成容易些或难一些的做法，「进阶」是训练的原样。
    /// 存在这段录像的任务里；下一次写报告、复制提示词就按它来，不用重新分析。
    @ViewBuilder
    private var nightLevels: some View {
        let ids = (model.movement?["players"].array ?? []).compactMap { $0["id"].string }
        if !ids.isEmpty {
            let who = model.names(video), chosen = jobs.levels(video.id)
            VStack(alignment: .leading, spacing: 12) {
                Text("球员水平").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
                ForEach(ids, id: \.self) { id in
                    HStack(spacing: 10) {
                        Text(who[id] ?? "球员 \(id)").font(.system(size: 15)).foregroundStyle(Night.text).lineLimit(1)
                            .frame(width: 84, alignment: .leading)
                        Picker("\(who[id] ?? "球员 \(id)")的水平", selection: Binding(
                            get: { Int(id).flatMap { chosen[$0] } ?? "" },
                            set: { jobs.setLevel(video.id, player: id, level: $0.isEmpty ? nil : $0) })) {
                            Text("入门").tag("入门"); Text("进阶").tag(""); Text("熟练").tag("熟练")
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("level-\(id)")
                    }
                }
                Text("只影响报告里的训练怎么做：入门给容易些的做法，熟练给难一些的。" + (model.report == nil ? "" : "改了以后要重新写一份报告才会变。"))
                    .font(.system(size: 13)).foregroundStyle(Night.secondary)
            }
            .nightCard(padding: 16)
        }
    }

    /// 正在写报告或者正在回答哪个问题。请求在 ReviewRunner 里，切到别的标签再回来还在。
    private var nightBusy: some View {
        HStack(spacing: 10) {
            ProgressView().tint(Night.secondary)
            Text(running?.question.map { "正在回答「\($0)」，大约要一分钟…" } ?? "正在写报告，大约要一分钟…")
                .font(.system(size: 15)).foregroundStyle(Night.secondary)
            Spacer(minLength: 0)
        }
        .nightCard(padding: 16, radius: 20)
    }

    /// 在 App 里写（测试功能）：要登录，并且账号要开通。
    @ViewBuilder
    private var nightInApp: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(model.report == nil ? "让 AI 教练写一份报告" : "接着问").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
                Text("测试功能").font(.system(size: 11, weight: .semibold)).foregroundStyle(Night.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2).overlay(Capsule().stroke(Night.outline, lineWidth: 1))
            }
            if !app.isSignedIn {
                Text("要登录（Apple 或 Google），并且要管理员给你的账号开通。生成时 App 只把这场比赛的统计摘要（文字）、你填的球员名字和你的提问发给服务器，录像和其他结果不出手机；服务器不保存摘要和报告，只记你这个月用了几次。")
                    .font(.system(size: 14)).foregroundStyle(Night.secondary)
                Button("登录") { showLogin = true }.buttonStyle(NightOutlineButtonStyle())
            } else if model.ai?.approved == false {
                Text("你的账号还没有开通，要管理员单独开。可以先用下面的「复制提示词」，拿去问你自己常用的 AI。")
                    .font(.system(size: 14)).foregroundStyle(Night.secondary)
            } else if model.ai?.available == false {
                Text("服务器暂时出不了 AI 报告。").font(.system(size: 14)).foregroundStyle(Night.secondary)
            } else if model.ai != nil {
                nightControls
            } else {
                HStack(spacing: 8) { ProgressView().tint(Night.secondary); Text("正在看这个月还能用几次…").font(.system(size: 14)).foregroundStyle(Night.secondary) }
            }
        }
        .nightCard(padding: 16)
    }

    private static let starters = ["下次最该先练哪一项？", "我的失误主要出在哪？"]

    /// 选模型：只有服务器发了模型列表（超级管理员的账号）才出现。按哪一家分组；选回默认的那个就跟着网站设置走。
    private func modelPicker(_ list: [AIInfo.Model]) -> some View {
        let fallback = model.ai?.defaultModel
        let current = chosenModel ?? list.first { $0.id == fallback }
        let providers = list.reduce(into: [String]()) { r, m in if !r.contains(m.provider ?? "") { r.append(m.provider ?? "") } }
        return HStack(spacing: 8) {
            Text("模型").font(.system(size: 14)).foregroundStyle(Night.secondary)
            Spacer(minLength: 8)
            Menu {
                // 不用 Picker：菜单里的 Picker 不显示分组的标题，两家的 Claude Sonnet 就分不出来了
                ForEach(providers, id: \.self) { p in
                    Section(p) {
                        ForEach(list.filter { ($0.provider ?? "") == p }) { m in
                            Button {
                                pickedModel = m.id == fallback ? "" : m.id
                            } label: {
                                if m.id == current?.id { Image(systemName: "checkmark") }
                                Text(m.label)
                                if m.id == fallback { Text("网站设置里的默认模型") }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(current?.label ?? "默认").font(.system(size: 14, weight: .semibold)).foregroundStyle(Night.text)
                        if providers.count > 1, let p = current?.provider {
                            Text(p).font(.system(size: 11)).foregroundStyle(Night.secondary)
                        }
                    }
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Night.secondary)
                }
                .padding(.horizontal, 14).frame(minHeight: 44)
                .overlay(Capsule().stroke(Night.outline, lineWidth: 1))
            }
            .accessibilityLabel("模型：\(current?.label ?? "默认")")
        }
    }

    @ViewBuilder
    private var nightControls: some View {
        if let list = model.ai?.models, !list.isEmpty { modelPicker(list) }
        if model.report == nil {
            Text("大约要一分钟。").font(.system(size: 14)).foregroundStyle(Night.secondary)
            Button("写一份报告") { run(question: nil) }.buttonStyle(NightPrimaryButtonStyle(height: 52))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Self.starters + (video.isDoubles ? ["我和搭档的站位有什么问题？"] : []), id: \.self) { q in
                    Button { question = q } label: {
                        Text(q).font(.system(size: 14, weight: .semibold)).foregroundStyle(Night.text)
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .background(Night.surface2, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("问教练一个问题", text: $question, axis: .vertical)
                    .lineLimit(1...4)
                    .font(.system(size: 16)).foregroundStyle(Night.text)
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(Night.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Night.outline, lineWidth: 1))
                let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
                Button {
                    question = ""
                    run(question: q)
                } label: {
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(Night.onAccent)
                        .frame(width: 44, height: 44).background(Night.accent, in: Circle())
                }
                .disabled(q.isEmpty)
                .opacity(q.isEmpty ? 0.4 : 1)
                .accessibilityLabel("发送")
            }
        }
        if let q = model.ai?.quota {
            Text("这个月还能生成 \(max(0, q.reports.limit - q.reports.used)) 次报告、追问 \(max(0, q.asks.limit - q.asks.used)) 次。")
                .font(.system(size: 13)).foregroundStyle(Night.secondary)
        }
        if model.report != nil {
            Button("重新写一份报告") { run(question: nil) }.buttonStyle(NightOutlineButtonStyle())
        }
    }

    /// 不用登录：同样的提示词，拿去问自己的 AI。
    private var nightOwnAI: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("用你自己的 AI").font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text)
            Text("不用登录。把提示词（每位球员一份短报告的草稿：一个优点、最多两个改进点和对应的训练，只有文字）复制出来，粘贴到你常用的 AI 里，它会改写成更自然的教练点评，也可以接着追问。")
                .font(.system(size: 14)).foregroundStyle(Night.secondary)
            HStack(spacing: 10) {
                Button("复制提示词") {
                    Task {
                        guard let p = await prompt() else { copied = "这段录像没有可以写报告的统计摘要"; return }
                        UIPasteboard.general.string = p
                        copied = "已复制（\(p.count) 字），粘贴到你的 AI 里就行"
                    }
                }
                .buttonStyle(NightOutlineButtonStyle())
                if let shared { ShareLink("分享…", item: shared).buttonStyle(NightOutlineButtonStyle()) }
            }
            if let copied { Text(copied).font(.system(size: 13)).foregroundStyle(Night.secondary) }
        }
        .nightCard(padding: 16)
        .task(id: "\(video.result("review.request.json")?.size ?? 0) \(jobs.levels(video.id).sorted { $0.key < $1.key })") { shared = await prompt() }
    }
}
