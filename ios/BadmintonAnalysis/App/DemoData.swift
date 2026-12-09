import Foundation

/// 界面开发用（只在 Debug 构建里）：不登录、不联网，用本地文件夹里的示例数据显示所有页面。
///
///     xcrun simctl launch booted dev.llmat.badmintonanalysis -demoData /path/to/demo
///
/// 文件夹里：`me.json`（GET /me）、`videos.json`（GET /videos）、`ai.json`（GET /ai）、
/// `videos/<id>/<结果文件名>`（GET /videos/<id>/results/<name>）。其他请求回 404，写操作回 `{}`。
enum DemoData {
    #if DEBUG
    static let dir: URL? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demoData"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }()
    #else
    static let dir: URL? = nil
    #endif

    /// 截图用：`-demoOpen <录像 id>` 直接打开结果页，`-demoTab <overview|strokes|cards|review|videos|process>` 选标签，
    /// `-demoRoot settings` 打开「设置」，`-demoSheet upload` 打开「分析录像」。
    static func arg(_ name: String) -> String? {
        guard dir != nil else { return nil }
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func resultFile(_ videoId: String, _ name: String) -> URL? {
        dir?.appendingPathComponent("videos").appendingPathComponent(videoId).appendingPathComponent(name)
    }
}

#if DEBUG
final class DemoProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { DemoData.dir != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let dir = DemoData.dir, let url = request.url else { return }
        let path = url.path.replacingOccurrences(of: "/api/v1", with: "")
        let parts = path.split(separator: "/").map(String.init)
        var body: Data?
        if request.httpMethod ?? "GET" != "GET" {
            body = Data("{}".utf8)
        } else if path == "/me" {
            body = try? Data(contentsOf: dir.appendingPathComponent("me.json"))
        } else if path == "/videos" {
            body = try? Data(contentsOf: dir.appendingPathComponent("videos.json"))
        } else if path == "/ai" {
            body = try? Data(contentsOf: dir.appendingPathComponent("ai.json"))
        } else if parts.count >= 4, parts[0] == "videos", parts[2] == "results" {
            let name = parts[3...].joined(separator: "/").removingPercentEncoding ?? parts[3]
            body = DemoData.resultFile(parts[1], name).flatMap { try? Data(contentsOf: $0) }
        } else if parts.count == 3, parts[0] == "videos", parts[2] == "rally-labels" {
            body = Data(#"{"labels":{}}"#.utf8)
        }
        let res = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data(#"{"error":"示例数据里没有"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
