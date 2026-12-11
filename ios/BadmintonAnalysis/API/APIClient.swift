import Foundation

/// Error with a Chinese message for the user; `status` is the HTTP status (0 = no answer).
struct APIError: LocalizedError {
    var status: Int
    var message: String
    var errorDescription: String? { message }
    var isUnauthorized: Bool { status == 401 }
}

/// Talks to https://ba.llmat.dev/api/v1. Only two things use it: the model download (no account,
/// `open: true`) and the optional AI report, with the app token (`Authorization: Bearer bas_…`).
final class APIClient: @unchecked Sendable {
    static let shared = APIClient()
    static let site = URL(string: "https://ba.llmat.dev")!
    static let base = site.appendingPathComponent("api/v1")

    /// Read by the background upload session too, so kept here rather than in the view model.
    var token: String? {
        get { lock.withLock { _token } }
        set { lock.withLock { _token = newValue } }
    }
    private var _token: String? = DemoData.dir != nil ? (DemoData.arg("-demoLogin") != nil ? "demo" : nil) : Keychain.read("appToken")
    private let lock = NSLock()

    /// Called on the main actor when the server says the token is no longer valid.
    var onUnauthorized: (@MainActor () -> Void)?

    let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.waitsForConnectivity = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        #if DEBUG
        if DemoData.dir != nil { c.protocolClasses = [DemoProtocol.self] }
        #endif
        return URLSession(configuration: c)
    }()

    func url(_ path: String) -> URL {
        URL(string: APIClient.base.absoluteString + path)!
    }

    var authHeaders: [String: String] {
        guard let t = token else { return [:] }
        return ["Authorization": "Bearer " + t]
    }

    /// `open`: without the account's token (the model download must not say who is asking).
    func request(_ path: String, method: String = "GET", json body: Any? = nil, open: Bool = false) -> URLRequest {
        var r = URLRequest(url: url(path))
        r.httpMethod = method
        if !open { for (k, v) in authHeaders { r.setValue(v, forHTTPHeaderField: k) } }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return r
    }

    @discardableResult
    func data(_ path: String, method: String = "GET", json body: Any? = nil) async throws -> Data {
        try await send(request(path, method: method, json: body))
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String, method: String = "GET", json body: Any? = nil) async throws -> T {
        let d = try await data(path, method: method, json: body)
        do { return try JSONDecoder().decode(T.self, from: d) }
        catch { throw APIError(status: 200, message: String(localized: "服务器的回答看不懂：\(error.localizedDescription)")) }
    }

    func send(_ r: URLRequest) async throws -> Data {
        let (d, res): (Data, URLResponse)
        do { (d, res) = try await session.data(for: r) }
        catch let e as URLError { throw APIError(status: 0, message: Self.networkMessage(e)) }
        let status = (res as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return d }
        let msg = Self.errorMessage(d, status: status)
        if status == 401, r.url?.path.contains("/auth/") == false, r.value(forHTTPHeaderField: "Authorization") != nil {
            if let cb = onUnauthorized { await MainActor.run { cb() } }
        }
        throw APIError(status: status, message: msg)
    }

    static func errorMessage(_ d: Data, status: Int) -> String {
        if let j = JSONValue.parse(d), let e = j["error"].string { return e }
        switch status {
        case 401: return String(localized: "登录已过期，请重新登录")
        case 403: return String(localized: "没有权限")
        case 404: return String(localized: "找不到（可能已经删除）")
        case 500...: return String(localized: "服务器出错了（\(status)），请稍后再试")
        default: return String(localized: "请求失败（\(status)）")
        }
    }

    static func networkMessage(_ e: URLError) -> String {
        switch e.code {
        case .notConnectedToInternet: return String(localized: "没有网络")
        case .timedOut: return String(localized: "网络超时，请再试一次")
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return String(localized: "连不上服务器")
        case .networkConnectionLost: return String(localized: "网络断了，请再试一次")
        case .cancelled: return String(localized: "已取消")
        default: return String(localized: "网络出错：\(e.localizedDescription)")
        }
    }
}
