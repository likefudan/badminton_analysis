import Foundation

/// 界面开发用（只在 Debug 构建里）：不联网，用本地文件夹里的示例数据显示所有页面。
///
///     xcrun simctl launch booted dev.llmat.badmintonanalysis -demoData /path/to/demo
///
/// 文件夹里（`ios/scripts/make_demo_data.py` 生成）：`jobs/jobs.json` 是这台手机上的录像（DeviceJobs 的格式），
/// `jobs/<id>/results/` 是每段的结果文件。示例模式下不会开始分析，也不往文件夹里写。
/// 账号默认没登录；加 `-demoLogin 1` 当作已登录（`me.json` 回答 GET /me，`ai.json` 回答 GET /app/review）。
/// `-demoLogin owner` 当作超级管理员：GET /app/review 用 `ai-owner.json`（带能选的模型）。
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

    /// 截图用：`-demoOpen <录像 id>` 直接打开结果页（没分析完的打开进度页），`-demoTab <overview|strokes|cards|review>` 选标签，
    /// `-demoSheet <new|me|manage|label|consent>`（`-demoSheet me -demoMe account -demoLoginSheet 1` 打开登录页） 打开「新分析」「我」、结果页的「…」菜单、补标回合，`-demoScroll <bottom|点数>` 滚动。
    static func arg(_ name: String) -> String? {
        guard dir != nil else { return nil }
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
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
        if path == "/app/review", request.httpMethod == "POST" {
            body = try? Data(contentsOf: dir.appendingPathComponent("answer.json"))
            // 核对用：交上去的是哪个模型、是不是追问（URLProtocol 里请求体在流里）
            var sent = request.httpBody ?? Data()
            if sent.isEmpty, let s = request.httpBodyStream {
                s.open()
                var buf = [UInt8](repeating: 0, count: 65536)
                while case let n = s.read(&buf, maxLength: buf.count), n > 0 { sent.append(buf, count: n) }
                s.close()
            }
            let j = JSONValue.parse(sent)
            NSLog("demo POST /app/review model=%@ question=%@ coach=%d", j?["model"].string ?? "(没交)", j?["question"].string ?? "(没有)", j?["coach"].array.count ?? 0)
        } else if request.httpMethod ?? "GET" != "GET" {
            body = Data("{}".utf8)
        } else if path == "/me" {
            body = try? Data(contentsOf: dir.appendingPathComponent("me.json"))
        } else if path == "/app/review" {
            body = try? Data(contentsOf: dir.appendingPathComponent(DemoData.arg("-demoLogin") == "owner" ? "ai-owner.json" : "ai.json"))
        }
        let res = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        // `-demoSlow <秒>`：写报告和追问的回答晚这么久才回来（核对等的时候切走再回来）
        let wait = path == "/app/review" && request.httpMethod == "POST" ? DemoData.arg("-demoSlow").flatMap(Double.init) ?? 0 : 0
        DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [self] in
            client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body ?? Data(#"{"error":"示例数据里没有"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
#endif
