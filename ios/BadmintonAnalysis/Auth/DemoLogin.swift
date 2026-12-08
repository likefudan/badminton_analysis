import SwiftUI

/// 「演示账号登录」：App Store 审核员用的账号（邮箱 + 密码）。新账号要管理员批准，审核员等不了，所以留了这个入口。
/// 只有服务器开了演示账号（`GET /auth/config` → `demoLogin: true`，超级管理员在网站「设置 › App 审核员账号」里生成密码）
/// 才显示。演示账号只读，只看得到超级管理员勾了「给 App 审核员看」的录像。接口：`POST /auth/demo`（cloud/src/app.ts）。
struct DemoLoginButton: View {
    @EnvironmentObject var app: AppState
    var tint: Color
    @State private var available = false
    @State private var showSheet = false

    var body: some View {
        Group {
            if available {
                Button("演示账号登录") { showSheet = true }
                    .font(.footnote)
                    .tint(tint)
            }
        }
        .task {
            struct Config: Decodable { var demoLogin: Bool? }
            available = (try? await APIClient.shared.get(Config.self, "/auth/config"))?.demoLogin == true
        }
        .sheet(isPresented: $showSheet) { DemoLoginSheet() }
    }
}

struct DemoLoginSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("邮箱", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                } footer: {
                    Text("Demo account for App Review. 演示账号只能看示例录像的分析结果。")
                }
                if let e = app.error {
                    Section { Text(e).font(.footnote).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        Task {
                            await app.signIn(path: "/auth/demo", body: ["email": email.trimmingCharacters(in: .whitespaces), "password": password])
                            if app.phase == .signedIn { dismiss() }
                        }
                    } label: {
                        if app.busy { ProgressView() } else { Text("登录 Sign In") }
                    }
                    .disabled(email.isEmpty || password.isEmpty || app.busy)
                }
            }
            .navigationTitle("演示账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
