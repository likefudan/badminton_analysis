// The "people" half of `badminton analyze` (pipeline.run_skeleton + cli._tracking +
// cmd_movement + _positioning) without the pixels and models: the app feeds it each processed
// frame's detections (and the frame itself for the torso colours), then asks for the results.
import Foundation

public final class PeopleAnalysis {
    public struct Options {
        public var singles = false
        public var stride = 2  // models on every 2nd frame, as the Mac node runs `analyze`
        public var startFrame = 0
        public var maxPersons = 4
        public var useROI = true
        public var appearance = true  // torso colours and edit cuts from the frames
        public var region: Region? = nil
        public init() {}
    }

    public let calib: CourtCalibration?
    public let fps: Double
    public let frameSize: (Int, Int)
    public let options: Options
    public private(set) var skeleton: SkeletonData
    let selector: PlayerSelector
    var features: [[[Float]?]] = []
    var thumbs: [[Float]] = []

    public init(calib: CourtCalibration?, fps: Double, frameSize: (Int, Int), options: Options = Options()) throws {
        if let calib, calib.frameSize != frameSize {
            throw CalibrationError(description: "球场标定的画面尺寸 \(calib.frameSize) 和视频 \(frameSize.0)x\(frameSize.1) 不一致")
        }
        self.calib = calib
        self.fps = fps > 0 ? fps : 30
        self.frameSize = frameSize
        self.options = options
        let perSide = options.singles ? 1 : 2
        selector = PlayerSelector(calib: calib, playersPerSide: perSide)
        skeleton = SkeletonData(fps: self.fps, frameSize: frameSize, slots: max(options.maxPersons, 2 * perSide))
    }

    /// Image rectangle the detector should look at (nil = the whole frame).
    public var roi: (Int, Int, Int, Int)? { calib.flatMap { options.useROI ? detectionROI($0) : nil } }

    public func shouldProcess(frameIndex i: Int) -> Bool { (i - options.startFrame) % options.stride == 0 }

    /// Filter for detector boxes before the pose model runs (court + jumpers + drawn region).
    public func boxFilter() -> BoxFilter? {
        combineFilters(selector.boxFilter(), options.region?.boxFilter(size: frameSize))
    }

    /// One processed frame: everyone the pose model saw (after `boxFilter`). `image`, when
    /// given, is the full frame, used for the players' shirt colours and to find edit cuts.
    public func add(frameIndex i: Int, pose: PoseResult, image: PixelImage? = nil) {
        if let job = select(frameIndex: i, pose: pose) { addAppearance(job, image: image) }
    }

    /// The players of one frame, as `add` records them, without the picture: what `addAppearance`
    /// needs from this frame (nil when appearance is off).
    public struct AppearanceJob {
        let keypoints: [[Point]], scores: [[Double]], valid: [Bool]
    }

    /// The first half of `add`: pick the players and record them. The box filter of the next frame
    /// depends on this (jumpers), so it must run before that frame's detections are filtered.
    public func select(frameIndex i: Int, pose: PoseResult) -> AppearanceJob? {
        let players = selector(pose, timeS: Double(i) / fps)
        skeleton.record(frameIndex: i, players: players)
        guard options.appearance else { return nil }
        let row = skeleton.count - 1
        return AppearanceJob(keypoints: skeleton.keypoints[row], scores: skeleton.scores[row], valid: skeleton.valid[row])
    }

    /// The second half of `add`: shirt colours and thumbnail of the frame `select` recorded. Calls must
    /// come in frame order, one at a time; they may run while `select` records later frames (they touch
    /// nothing `select` does).
    public func addAppearance(_ job: AppearanceJob, image: PixelImage?) {
        if let image {
            let f = Appearance.features(image, keypoints: job.keypoints, scores: job.scores, valid: job.valid)
            let t = Appearance.thumbnail(image)
            appearanceLock.lock(); features.append(f); thumbs.append(t); appearanceLock.unlock()
        } else {
            appearanceLock.lock()
            features.append(Array(repeating: nil, count: job.valid.count)); thumbs.append([])
            appearanceLock.unlock()
        }
    }
    private let appearanceLock = NSLock()

    /// The shirt colours and thumbnail `add` took from the last frame's picture (for a checkpoint:
    /// `replay` puts them back without the picture).
    public var lastAppearance: (features: [[Float]?], thumb: [Float])? {
        guard options.appearance, let f = features.last, let t = thumbs.last else { return nil }
        return (f, t)
    }

    /// `add` again from what was recorded the first time (the pose and `lastAppearance`): after the
    /// app was stopped, the frames already analysed are replayed instead of decoded and run through
    /// the models again. The selection of players depends only on the poses, so the state is the same.
    public func replay(frameIndex i: Int, pose: PoseResult, features f: [[Float]?]?, thumb: [Float]?) {
        let players = selector(pose, timeS: Double(i) / fps)
        skeleton.record(frameIndex: i, players: players)
        guard options.appearance else { return }
        features.append(f ?? Array(repeating: nil, count: skeleton.slots))
        thumbs.append(thumb ?? [])
    }

    public struct Result {
        public var tracking: Tracking
        public var movement: JSON  // <video>.movement.json
        public var inPlay: [Bool]
        public var smoothed: [([Point], [Point])]
        public var positioning: [Positioning.Report]  // <video>.positioning.json (when not empty)
        public var playersPerSide: Int
    }

    /// Tracking, movement statistics and doubles positioning. `names`: player id -> name
    /// (<video>.players.json). `extraCuts`: times (s) of known edit cuts, like --cuts.
    public func finish(names: [Int: String] = [:], extraCuts: [Double] = []) -> Result {
        let perSide = options.singles ? 1 : skeleton.playersPerSide()
        var cuts: [Bool]? = nil
        if options.appearance && thumbs.count == skeleton.count && thumbs.allSatisfy({ !$0.isEmpty }) {
            cuts = Appearance.sceneCuts(thumbs)
        }
        if !extraCuts.isEmpty {
            var c = cuts ?? Array(repeating: false, count: skeleton.count)
            for s in extraCuts {
                let k = PyMath.searchSorted(skeleton.timeS, s, right: false)
                if k > 0 && k < c.count { c[k] = true }
            }
            cuts = c
        }
        let feats = options.appearance && features.count == skeleton.count ? features : nil
        var tracking = PlayerTracker.track(skeleton, calib: calib, playersPerSide: perSide, features: feats, cuts: cuts)
        for k in tracking.tracks.indices { tracking.tracks[k].name = names[tracking.tracks[k].id] ?? "" }
        let mv = Movement.analyse(tracking)
        let reps = Positioning.analysePairs(tracking, inPlay: mv.inPlay)
        return Result(tracking: tracking, movement: mv.json, inPlay: mv.inPlay, smoothed: mv.smoothed,
                      positioning: reps, playersPerSide: perSide)
    }

    /// The movement statistics and positioning again over the recording's rallies as the hits give
    /// them (`badminton movement --points`): a recording has one list of rallies, the points table's.
    /// The tracking is kept. No rallies (no hits found): the result is returned as it is.
    public static func rebase(_ r: Result, rallies: [(Double, Double)]) -> Result {
        guard !rallies.isEmpty else { return r }
        let mv = Movement.analyse(r.tracking, rallies: rallies)
        var out = r
        out.movement = mv.json
        out.inPlay = mv.inPlay
        out.smoothed = mv.smoothed
        out.positioning = Positioning.analysePairs(r.tracking, inPlay: mv.inPlay)
        return out
    }

    /// The JSON files `badminton analyze` leaves for these steps, by file name.
    public static func files(_ r: Result, stem: String, video: String, court: String) -> [String: Data] {
        var out: [String: Data] = [:]
        out["\(stem).movement.json"] = Data(r.movement.serialized(indent: 1).utf8)
        var report: [(String, JSON)] = [("video", .string(video)), ("court", .string(court)), ("movement", r.movement)]
        if !r.positioning.isEmpty {
            let pos = JSON.array(r.positioning.map(\.json))
            out["\(stem).positioning.json"] = Data(pos.serialized(indent: 1).utf8)
            report.append(("positioning", pos))
        }
        out["\(stem).report.json"] = Data(JSON.object(report).serialized(indent: 1).utf8)
        return out
    }
}
