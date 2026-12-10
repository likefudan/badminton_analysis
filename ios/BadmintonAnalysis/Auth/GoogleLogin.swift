import AuthenticationServices
import CryptoKit
import Foundation
import SwiftUI

/// Google sign-in without the GoogleSignIn SDK: the standard OAuth flow for an iOS client
/// (authorization code + PKCE in the system browser sheet, `ASWebAuthenticationSession`),
/// then the code is exchanged for an ID token, which the server checks (`POST /auth/google/native`).
/// The iOS client ID comes from the server (`GET /auth/config` → `googleIosClientId`), so it is not
/// baked into the app and no URL scheme needs to be registered in Info.plist.
enum GoogleLogin {
    struct IDToken { var token: String; var nonce: String }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    @MainActor
    static func idToken(webAuth: WebAuthenticationSession) async throws -> IDToken? {
        let config = try await APIClient.shared.get(AuthConfig.self, "/auth/config")
        guard let clientId = config.googleIosClientId, !clientId.isEmpty else {
            throw Failure(message: String(localized: "服务器还没有配置 App 的 Google 登录"))
        }
        // 123-abc.apps.googleusercontent.com → com.googleusercontent.apps.123-abc
        let scheme = clientId.split(separator: ".").reversed().joined(separator: ".")
        let redirect = scheme + ":/oauth2redirect"
        let verifier = Nonce.make() + Nonce.make()
        let challenge = Data(SHA256Hex.digest(verifier)).base64URL
        let state = Nonce.make()
        let nonce = Nonce.make()

        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientId),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "openid email profile"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "nonce", value: nonce),
            .init(name: "prompt", value: "select_account"),
        ]
        let back: URL
        do {
            back = try await webAuth.authenticate(using: c.url!, callbackURLScheme: scheme, preferredBrowserSession: .shared)
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            return nil
        }
        let q = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (k: String) in q.first { $0.name == k }?.value }
        if let e = value("error") { throw Failure(message: e == "access_denied" ? String(localized: "没有同意授权") : String(localized: "Google 返回错误：\(e)")) }
        guard value("state") == state, let code = value("code") else { throw Failure(message: String(localized: "Google 的回调不对，请再试一次")) }

        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let form = [
            "client_id": clientId, "code": code, "code_verifier": verifier,
            "grant_type": "authorization_code", "redirect_uri": redirect,
        ]
        r.httpBody = form.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? v)"
        }.joined(separator: "&").data(using: .utf8)
        let (d, res) = try await URLSession.shared.data(for: r)
        let j = JSONValue.parse(d) ?? .null
        guard (res as? HTTPURLResponse)?.statusCode == 200, let idToken = j["id_token"].string else {
            throw Failure(message: String(localized: "换 Google 令牌失败：\(j["error_description"].string ?? j["error"].string ?? String(localized: "未知错误"))"))
        }
        return IDToken(token: idToken, nonce: nonce)
    }
}

enum SHA256Hex {
    static func digest(_ s: String) -> [UInt8] { Array(SHA256.hash(data: Data(s.utf8))) }
}
