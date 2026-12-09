import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var uploads: UploadManager
    @AppStorage("uploadOnCellular") private var cellular = true
    @State private var showBench = false
    @AppStorage("uiStyle") private var style = "night"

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
                if app.me?.canUpload == true {
                    Section {
                        Toggle("用蜂窝数据上传", isOn: $cellular)
                    } header: { Text("上传") } footer: {
                        Text("4K60 原片每分钟约 600 MB。关掉后只在 Wi‑Fi 下传（下次打开 App 起生效）。")
                    }
                }
                Section("关于") {
                    Link("网页版 ba.llmat.dev", destination: APIClient.site)
                    Link("隐私政策", destination: APIClient.site.appendingPathComponent("privacy.html"))
                    Link("服务条款", destination: APIClient.site.appendingPathComponent("terms.html"))
                    Link("帮助和反馈", destination: APIClient.site.appendingPathComponent("support.html"))
                    LabeledContent("版本", value: Bundle.main.versionText)
                }
                // 测速页只给开发版和超级管理员看：上架版里普通用户（和审核员）看不到没做完的开发工具
                if Self.isDebugBuild || app.me?.isOwner == true {
                    Section("开发者") {
                        Button("测速（Core ML 模型、解码）") { showBench = true }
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

/// Name, role, sign out and delete account (App Store 5.1.1(v)); also shown while waiting for approval.
struct AccountSection: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var uploads: UploadManager
    @State private var confirmDelete = false
    @State private var error: String?

    var body: some View {
        Section {
            if let me = app.me {
                VStack(alignment: .leading, spacing: 2) {
                    Text(me.name?.isEmpty == false ? me.name! : (me.email ?? "")).font(.headline)
                    if let e = me.email { Text(e).font(.footnote).foregroundStyle(.secondary) }
                }
                LabeledContent("身份", value: me.roleLabel)
                LabeledContent("登录方式", value: me.via == "apple" ? "Apple" : me.via == "demo" ? "演示账号" : "Google")
                if me.isAnalyst { LabeledContent("能用 Mac 分析", value: "是") }
            }
            Button("退出登录") {
                Task { await uploads.cancelAll(); await app.signOut() }
            }
            Button("删除账号", role: .destructive) { confirmDelete = true }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        } header: { Text("账号") }
        .confirmationDialog("删除账号？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("永久删除账号", role: .destructive) {
                Task {
                    do {
                        await uploads.cancelAll()
                        try await app.deleteAccount()
                    } catch { self.error = "删除失败：" + error.localizedDescription }
                }
            }
        } message: {
            Text("会删除你的账号、登录记录和你自己传的录像和结果；你标过的球和击球会改成匿名保留。删除后不能恢复。")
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
