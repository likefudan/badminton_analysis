import AVFoundation
import CoreTransferable
import UniformTypeIdentifiers

/// A video picked from Photos, copied as the original file (no transcoding).
struct PickedMovie: Transferable {
    let url: URL
    var originalName = ""  // the file name Photos hands over (normally IMG_xxxx.MOV)
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let dst = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return PickedMovie(url: dst, originalName: received.file.lastPathComponent)
        }
    }
}

struct DecodeResult {
    var width = 0, height = 0
    var nominalFps = 0.0
    var durationS = 0.0
    var sizeMB = 0.0
    var codec = ""
    var frames = 0
    var seconds = 0.0
    var fps: Double { seconds > 0 ? Double(frames) / seconds : 0 }
    /// Second pass: decode and scale to 1920 wide in the decoder (what the
    /// analysis would do before the models, which take 640 px or less).
    var scaledFrames = 0
    var scaledSeconds = 0.0
    var scaledFps: Double { scaledSeconds > 0 ? Double(scaledFrames) / scaledSeconds : 0 }
    var error: String?
}

enum DecodeBench {
    /// Decodes up to `maxSeconds` of wall time of the video's frames, in the
    /// camera's own YUV format (what the analysis would read).
    static func run(url: URL, maxSeconds: Double = 40) async -> DecodeResult {
        var r = DecodeResult()
        do {
            r.sizeMB = Double((try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) / 1e6
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                r.error = "没有视频轨"; return r
            }
            let size = try await track.load(.naturalSize)
            r.width = Int(size.width); r.height = Int(size.height)
            r.nominalFps = Double(try await track.load(.nominalFrameRate))
            r.durationS = try await asset.load(.duration).seconds
            if let f = try await track.load(.formatDescriptions).first {
                let c = CMFormatDescriptionGetMediaSubType(f)
                r.codec = String((0..<4).map { Character(UnicodeScalar(UInt8((c >> (24 - $0 * 8)) & 0xff))) })
            }
            var settings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            ]
            (r.frames, r.seconds) = try read(asset, track, settings, maxSeconds)
            if r.width > 1920 {
                settings[kCVPixelBufferWidthKey as String] = 1920
                settings[kCVPixelBufferHeightKey as String] = r.height * 1920 / r.width
                (r.scaledFrames, r.scaledSeconds) = try read(asset, track, settings, maxSeconds)
            }
        } catch {
            r.error = error.localizedDescription
        }
        return r
    }

    private static func read(_ asset: AVAsset, _ track: AVAssetTrack, _ settings: [String: Any],
                             _ maxSeconds: Double) throws -> (Int, Double) {
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        out.alwaysCopiesSampleData = false
        reader.add(out)
        reader.startReading()
        var frames = 0
        let start = now()
        while let sb = out.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sb) != nil { frames += 1 }
            if now() - start > maxSeconds * 1000 { reader.cancelReading(); break }
        }
        if reader.status == .failed { throw reader.error ?? NSError(domain: "decode", code: 1) }
        return (frames, (now() - start) / 1000)
    }
}
