import AVFoundation
import Foundation
import UserNotifications

/// A recording picked from the photo library: a copy of the original in our temporary directory
/// (moved into the job's folder by DeviceJobs).
struct PickedClip {
    var url: URL
    var filename: String
    var title: String
    var mode: String? = nil      // singles | doubles; nil: the one given to DeviceJobs.add
}

enum Clips {
    /// Length, size, frame rate and shooting date of a recording.
    static func probe(_ url: URL) async -> [String: Double] {
        let asset = AVURLAsset(url: url)
        var m: [String: Double] = [:]
        if let d = try? await asset.load(.duration), d.seconds.isFinite { m["duration"] = (d.seconds * 100).rounded() / 100 }
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let size = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) {
                let r = CGRect(origin: .zero, size: size).applying(t)
                m["width"] = abs(r.width).rounded()
                m["height"] = abs(r.height).rounded()
            }
            if let fps = try? await track.load(.nominalFrameRate), fps > 0 { m["fps"] = (Double(fps) * 10).rounded() / 10 }
        }
        if let item = try? await asset.load(.creationDate), let date = try? await item.load(.dateValue) {
            m["lastModified"] = (date.timeIntervalSince1970 * 1000).rounded()
        } else if let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.creationDate] as? Date {
            m["lastModified"] = (date.timeIntervalSince1970 * 1000).rounded()
        }
        return m
    }
}

/// Local notifications (analysis finished, failed, needs the court placed by hand).
enum Notices {
    static func ask() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
