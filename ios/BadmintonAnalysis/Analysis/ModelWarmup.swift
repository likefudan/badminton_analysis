import Foundation
import UIKit

/// The first time a model is loaded for the Neural Engine, iOS compiles it for the chip (about 5 seconds
/// for the frame pass's models on an iPhone 16 Pro Max) and keeps the result. So that the first analysis
/// after installing the app, new models or a new iOS does not wait for that, the models are loaded once
/// in the background when the app starts (and after new models are installed), then let go.
enum ModelWarmup {
    private static let key = "modelsWarmed"
    private static var running = false

    /// What was warmed: models version, app build, iOS version.
    private static var stamp: String? {
        guard let v = ModelStore.installedVersion else { return nil }
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v)|\(build)|\(UIDevice.current.systemVersion)"
    }

    @MainActor static func startIfNeeded() {
        let args = ProcessInfo.processInfo.arguments
        // the test launches measure their own loading
        if args.contains(where: { $0.hasPrefix("-selfTest") || $0.hasPrefix("-perfTest") }) { return }
        guard !running, ModelStore.shared.isReady, let s = stamp, UserDefaults.standard.string(forKey: key) != s else { return }
        running = true
        Task.detached(priority: .utility) {
            let t0 = Date()
            let ok = (try? FrameModels()) != nil
            await MainActor.run {
                running = false
                if ok { UserDefaults.standard.set(s, forKey: key) }
            }
            print("models warmed \(ok ? "ok" : "failed") in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        }
    }
}
