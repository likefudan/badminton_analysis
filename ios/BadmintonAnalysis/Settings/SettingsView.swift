import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @State private var showBench = false
    @AppStorage("uiStyle") private var style = "night"
    @AppStorage("detectorOnGPU") private var detectorOnGPU = false

    #if DEBUG
    static let isDebugBuild = true
    #else
    static let isDebugBuild = false
    #endif

    var body: some View {
        NavigationStack {
            List {
                AccountSection()
                Section {
                    Picker("界面风格", selection: $style) {
                        Text("夜场").tag("night")
                        Text("球场绿").tag("court")
                        Text("苹果原生").tag("native")
                    }
                    .pickerStyle(.segmented)
                } header: { Text("界面风格") } footer: { Text("夜场是新设计：深色、视频放最上面。另外两种是旧界面，夜场做完后会去掉。") }
                Section("关于") {
                                        Link("隐私政策", destination: APIClient.site.appendingPathComponent("privacy.html"))
                    Link("服务条款", destination: APIClient.site.appendingPathComponent("terms.html"))
                    Link("帮助和反馈", destination: APIClient.site.appendingPathComponent("support.html"))
                    LabeledContent("版本", value: Bundle.main.versionText)
                }
                // 测速页只给开发版和超级管理员看：上架版里普通用户（和审核员）看不到没做完的开发工具
                if Self.isDebugBuild || app.me?.isOwner == true {
                    Section {
                        Button("测速（Core ML 模型、解码）") { showBench = true }
                        Toggle("试验：人体检测用 GPU", isOn: $detectorOnGPU)
                    } header: { Text("开发者") } footer: {
                        Text("检测放到 GPU，和神经引擎上的找球、骨架同时跑。从下一段新分析起生效；耗时写在结果的「处理」页。")
                    }
                }
            }
            .navigationTitle("设置")
            .fullScreenCover(isPresented: $showBench) {
                BenchmarkView()
                    .overlay(alignment: .topLeading) {
                        Button { showBench = false } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                            .padding(.leading, 16).padding(.top, 4)
                    }
            }
        }
    }
}

/// The optional account: only the AI report needs one. Sign in, sign out, delete account (App Store 5.1.1(v)).
struct AccountSection: View {
    @EnvironmentObject var app: AppState
    @State private var confirmDelete = false
    @State private var showLogin = false
    @State private var error: String?

    var body: some View {
        Section {
            if app.isSignedIn, let me = app.me {
                VStack(alignment: .leading, spacing: 2) {
                    Text(me.name?.isEmpty == false ? me.name! : (me.email ?? "")).font(.headline)
                    if let e = me.email { Text(e).font(.footnote).foregroundStyle(.secondary) }
                }
                LabeledContent("登录方式", value: me.via == "apple" ? "Apple" : me.via == "demo" ? "演示账号" : "Google")
                Button("退出登录") { Task { await app.signOut() } }
                Button("删除账号", role: .destructive) { confirmDelete = true }
            } else {
                Button("登录") { showLogin = true }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        } header: { Text("账号") } footer: {
            Text(app.isSignedIn ? "账号只用来生成 AI 报告。录像和分析结果都在这台手机里，退出登录或删除账号不会动它们。"
                 : "不登录就能用。只有在 App 里生成 AI 报告（测试功能）要登录，并且要管理员给账号开通：那时 App 只把统计摘要（文字）、球员名字和你的提问发给服务器。")
        }
        .sheet(isPresented: $showLogin) { LoginSheet() }
        .confirmationDialog("删除账号？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("永久删除账号", role: .destructive) {
                Task {
                    do { try await app.deleteAccount() } catch { self.error = "删除失败：" + error.localizedDescription }
                }
            }
        } message: {
            Text("会删除你的账号和登录记录，删除后不能恢复。手机里的录像和分析结果不受影响。")
        }
    }
}

extension Bundle {
    var versionText: String {
        let v = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}
