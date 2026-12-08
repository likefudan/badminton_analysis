import AVFoundation
import CoreTransferable
import UniformTypeIdentifiers

/// A video picked from Photos, copied as the original file (no transcoding).
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let dst = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return PickedMovie(url: dst)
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
    var error: String?
}

enum DecodeBench {
    /// Decodes up to `maxSeconds` of wall time of the video's frames, in the
    /// camera's own YUV format (what the analysis would read).
    static func run(url: URL, maxSeconds: Double = 60) async -> DecodeResult {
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
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            ])
            out.alwaysCopiesSampleData = false
            reader.add(out)
            reader.startReading()
            let start = now()
            while let sb = out.copyNextSampleBuffer() {
                if CMSampleBufferGetImageBuffer(sb) != nil { r.frames += 1 }
                if now() - start > maxSeconds * 1000 { reader.cancelReading(); break }
            }
            r.seconds = (now() - start) / 1000
            if reader.status == .failed { r.error = reader.error?.localizedDescription }
        } catch {
            r.error = error.localizedDescription
        }
        return r
    }
}
