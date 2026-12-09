// Court calibration from points a person placed by hand (calibrate.py + `badminton calibrate`
// without --auto): the clicked markers give the court, autocal.estimate_lens adds the lens.
import Foundation

public enum ManualCal {
    /// Chinese names of the markers, in the order the calibration asks for them (court.MARKER_LABELS_ZH).
    public static let labels: [String: String] = [
        "near_left_corner": "近端左角",
        "near_right_corner": "近端右角",
        "far_right_corner": "远端右角",
        "far_left_corner": "远端左角",
        "near_short_service_left": "近端前发球线 × 左边线",
        "near_short_service_right": "近端前发球线 × 右边线",
        "far_short_service_right": "远端前发球线 × 右边线",
        "far_short_service_left": "远端前发球线 × 左边线",
        "near_short_service_center": "近端前发球线 × 中线",
        "far_short_service_center": "远端前发球线 × 中线",
        "near_long_service_left": "近端双打后发球线 × 左边线",
        "near_long_service_right": "近端双打后发球线 × 右边线",
        "far_long_service_right": "远端双打后发球线 × 右边线",
        "far_long_service_left": "远端双打后发球线 × 左边线",
        "net_left": "网下 × 左边线",
        "net_right": "网下 × 右边线",
    ]

    /// The calibration `badminton calibrate --points ... --lens auto` makes: a lens is estimated from
    /// the frame's court lines when they clearly bend, otherwise none. `frame` is BGR at full size.
    public static func calibrate(_ frame: ByteImage, points: [(String, Point)]) throws -> CourtCalibration {
        let size = (frame.width, frame.height)
        let plain = try CourtCalibration(imagePoints: points, frameSize: size)
        let lens = AutoCal.estimateLens(frame, calib: plain)
        return try CourtCalibration(imagePoints: points, frameSize: size, lens: lens)
    }

    /// Points to start from: where the markers of a court (an unsure automatic one) are in the picture,
    /// only those inside the frame.
    public static func guess(_ calib: CourtCalibration) -> [(String, Point)] {
        let (w, h) = calib.frameSize
        return Court.markers.compactMap { name, xy in
            let p = calib.toImage(xy)
            return p.x >= 0 && p.y >= 0 && p.x < Double(w) && p.y < Double(h) ? (name, p) : nil
        }
    }

    /// The marker whose removal lowers the error of the others the most, and that error
    /// (CourtCalibration.suspect_point); nil with fewer than 6 points.
    public static func suspect(_ calib: CourtCalibration) -> (String, Double)? {
        let pts = calib.imagePoints
        if pts.count < 6 { return nil }
        var best: (String, Double)? = nil
        for i in pts.indices {
            var rest = pts
            rest.remove(at: i)
            guard let c = try? CourtCalibration(imagePoints: rest, frameSize: calib.frameSize, lens: calib.lens) else { continue }
            if best == nil || c.reprojectionErrorPx < best!.1 { best = (pts[i].0, c.reprojectionErrorPx) }
        }
        return best
    }
}

extension AutoCal {
    /// autocal.estimate_lens: the lens of a frame whose court is known roughly (placed by hand).
    /// nil when the lines are not clearly straighter with a lens, or cannot be seen well enough.
    public static func estimateLens(_ frameIn: ByteImage, calib: CourtCalibration) -> Lens? {
        let fullW = frameIn.width, fullH = frameIn.height
        let shrink = min(1.0, refWidth / Double(fullW))
        var frame = frameIn
        if shrink < 1 {
            frame = AutoCalImage.resizeArea(frameIn, width: Int((Double(fullW) * shrink).rounded(.toNearestOrEven)),
                                            height: Int((Double(fullH) * shrink).rounded(.toNearestOrEven)))
        }
        let w = frame.width, h = frame.height
        let mask = lineMask(frame)
        let dist = distance(mask)
        let points = centrePoints(mask)
        let start = canonical(M3.diag(shrink, shrink, 1) * M3(calib.Hinv.m))
        let Hc = canonical(refine(start, points, (w, h)))
        let s = summary(Hc, dist, 3.0 * Double(w) / refWidth)
        let plain = Found(H: Hc, lens: nil, summary: s, candidates: 1)
        guard let best = estimateLens(frame, plain, hint: nil, refineTop: 0, coarse: false), best.ok else { return nil }
        return best.lens
    }
}
