import AuthenticationServices
import CryptoKit
import SwiftUI

/// 「通过 Apple 登录」and「用 Google 登录」, shown as a sheet (LoginSheet) when the person wants an AI report.
struct LoginView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.webAuthenticationSession) private var webAuth
    @Environment(\.colorScheme) private var scheme
    @State private var appleNonce = Nonce.make()
    private var court: Bool { Theme.isCourt }

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22))
            Text("Badminton Analysis").font(.title.bold())
                .foregroundStyle(court ? Color.white : Color.primary)
            Text("登录只用来在 App 里生成 AI 报告（测试功能，要管理员给账号开通）。App 只把统计摘要（文字）、球员名字和你的提问发给服务器，录像和结果不出手机。")
                .font(.subheadline)
                .foregroundStyle(court ? Color.white.opacity(0.8) : Color.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            SignInWithAppleButton(.signIn) { req in
                appleNonce = Nonce.make()
                req.requestedScopes = [.fullName, .email]
                req.nonce = Nonce.sha256(appleNonce)
            } onCompletion: { result in
                Task { await apple(result) }
            }
            .signInWithAppleButtonStyle(court || scheme == .dark ? .white : .black)
            .frame(height: 50)

            Button { Task { await google() } } label: {
                HStack(spacing: 8) {
                    Text("G").font(.system(size: 20, weight: .bold)).foregroundStyle(.blue)
                    Text("用 Google 登录").font(.system(size: 19, weight: .medium))
                }
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(court ? Color.black : Color.primary)
                .background(court ? Color.white : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            if app.busy { ProgressView("正在登录…").tint(court ? Color.white : nil) }
            if let e = app.error {
                Text(e).font(.footnote).foregroundStyle(court ? Theme.yellow : .red).multilineTextAlignment(.center)
            }
            HStack(spacing: 16) {
                Link("服务条款", destination: APIClient.site.appendingPathComponent("terms.html"))
                Link("隐私政策", destination: APIClient.site.appendingPathComponent("privacy.html"))
            }
            .font(.footnote)
            .tint(court ? Color.white.opacity(0.85) : Color.accentColor)
            .padding(.top, 8)
            DemoLoginButton(tint: court ? Color.white.opacity(0.85) : Color.accentColor)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { if court { Theme.heroGradient.ignoresSafeArea() } }
        .disabled(app.busy)
    }

    private func apple(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case .failure(let e):
            if (e as? ASAuthorizationError)?.code == .canceled { return }
            app.error = "通过 Apple 登录没有成功：" + e.localizedDescription
        case .success(let auth):
            guard let c = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = c.identityToken, let token = String(data: tokenData, encoding: .utf8) else {
                app.error = "Apple 没有给出登录凭证"
                return
            }
            var body: [String: Any] = ["identityToken": token, "nonce": appleNonce]
            if let code = c.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) { body["authorizationCode"] = code }
            // Apple gives the name only the first time.
            if let n = c.fullName {
                let name = PersonNameComponentsFormatter.localizedString(from: n, style: .default).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { body["name"] = name }
            }
            await app.signIn(path: "/auth/apple", body: body)
        }
    }

    private func google() async {
        app.error = nil
        do {
            guard let idToken = try await GoogleLogin.idToken(webAuth: webAuth) else { return }
            await app.signIn(path: "/auth/google/native", body: ["idToken": idToken.token, "nonce": idToken.nonce])
        } catch {
            app.error = "用 Google 登录没有成功：" + error.localizedDescription
        }
    }
}

enum Nonce {
    static func make() -> String {
        var b = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        return Data(b).base64URL
    }
    static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
