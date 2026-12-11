import Foundation
import SwiftUI

/// The optional account (only the AI report needs one). The token is in the Keychain; `me` is
/// refreshed from `GET /me` on every start. Without an account the app works the same.
@MainActor
final class AppState: ObservableObject {
    enum Phase { case loading, signedOut, signedIn }

    @Published var phase: Phase = .loading
    @Published var me: Me?
    @Published var error: String?
    @Published var busy = false

    private let api = APIClient.shared

    var isSignedIn: Bool { phase == .signedIn && me != nil }

    init() {
        api.onUnauthorized = { [weak self] in self?.signedOut(message: nil) }
    }

    func start() async {
        guard api.token != nil else { phase = .signedOut; return }
        if let cached = UserDefaults.standard.data(forKey: "me"), let m = try? JSONDecoder().decode(Me.self, from: cached) {
            me = m
            phase = .signedIn // show the list right away; /me below corrects the role
        }
        await refreshMe()
    }

    func refreshMe() async {
        do {
            let m = try await api.get(Me.self, "/me")
            setMe(m)
            phase = .signedIn
        } catch let e as APIError where e.isUnauthorized {
            signedOut(message: nil)
        } catch {
            // Offline: keep the cached account if there is one.
            if me == nil { phase = .signedOut }
        }
    }

    private func setMe(_ m: Me) {
        me = m
        if let d = try? JSONEncoder().encode(m) { UserDefaults.standard.set(d, forKey: "me") }
    }

    /// Both login endpoints answer `{ token, expiresAt, …same fields as /me }`.
    func signIn(path: String, body: [String: Any]) async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            let d = try await api.data(path, method: "POST", json: body)
            let login = try JSONDecoder().decode(LoginAnswer.self, from: d)
            api.token = login.token
            Keychain.write("appToken", login.token)
            if let m = try? JSONDecoder().decode(Me.self, from: d) { setMe(m) }
            await refreshMe()
            if me != nil { phase = .signedIn }
        } catch {
            self.error = String(localized: "登录没有成功：\(error.localizedDescription)")
        }
    }

    func signOut() async {
        _ = try? await api.data("/auth/logout", method: "POST")
        signedOut(message: nil)
    }

    /// App Store 5.1.1(v): delete the account from inside the app.
    func deleteAccount() async throws {
        try await api.data("/me", method: "DELETE")
        signedOut(message: nil)
    }

    func signedOut(message: String?) {
        api.token = nil
        Keychain.write("appToken", nil)
        UserDefaults.standard.removeObject(forKey: "me")
        UserDefaults.standard.removeObject(forKey: AIConsent.key)   // 换个账号要重新同意把摘要发给第三方 AI
        me = nil
        error = message
        phase = .signedOut
    }
}
