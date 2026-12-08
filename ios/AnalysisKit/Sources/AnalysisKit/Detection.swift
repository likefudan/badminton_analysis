// Pre- and post-processing around the Core ML person detector (YOLOX cut before NMS,
// detector.py) and pose model (RTMPose SimCC, rtmlib), so that the phone gets the same boxes
// and keypoints as the Mac from the same model outputs.
import Foundation

public enum Detector {
    public static let graphIoUThr = 0.65  // NonMaxSuppression iou_threshold in the rtmlib YOLOX graphs
    public static let graphMaxDet = 100
    public static let scoreThr = 0.3  // rtmlib's filter on the NMS model's output

    /// Greedy NMS, IoU as ONNX NonMaxSuppression computes it. Indices kept, highest score first.
    public static func nms(_ boxes: [Box], _ scores: [Double], iouThr: Double) -> [Int] {
        var order = scores.indices.sorted { scores[$0] > scores[$1] || (scores[$0] == scores[$1] && $0 < $1) }
        let area = boxes.map { max(0, $0[2] - $0[0]) * max(0, $0[3] - $0[1]) }
        var keep: [Int] = []
        while let i = order.first {
            keep.append(i)
            let a = boxes[i]
            order = order.dropFirst().filter { j in
                let b = boxes[j]
                let w = max(0, min(a[2], b[2]) - max(a[0], b[0]))
                let h = max(0, min(a[3], b[3]) - max(a[1], b[1]))
                let inter = w * h, union = area[i] + area[j] - inter
                let iou = union > 0 ? inter / max(union, 1e-12) : 0
                return iou <= iouThr
            }
        }
        return keep
    }

    /// Raw per-anchor outputs (boxes in model-input pixels, person scores) -> person boxes in
    /// the pixels of the image that was letterboxed with `ratio`.
    public static func personBoxes(_ boxes: [Box], _ scores: [Double], ratio: Double,
                                   scoreThr: Double = scoreThr, iouThr: Double = graphIoUThr,
                                   maxDet: Int = graphMaxDet) -> [Box] {
        let idx = scores.indices.filter { scores[$0] > scoreThr }
        let b = idx.map { boxes[$0] }, s = idx.map { scores[$0] }
        return nms(b, s, iouThr: iouThr).prefix(maxDet).map { b[$0] / ratio }
    }

    /// rtmlib YOLOX.preprocess: the image is resized by `ratio` (cv2 INTER_LINEAR) into the
    /// top-left corner of an input filled with 114; returns the ratio and the resized size.
    public static func letterbox(imageWidth w: Int, imageHeight h: Int, inputWidth: Int = 640,
                                 inputHeight: Int = 640) -> (ratio: Double, width: Int, height: Int) {
        if w == inputWidth && h == inputHeight { return (1, w, h) }
        let ratio = min(Double(inputHeight) / Double(h), Double(inputWidth) / Double(w))
        return (ratio, Int(Double(w) * ratio), Int(Double(h) * ratio))
    }
}

public enum PoseModel {
    public static let inputWidth = 192, inputHeight = 256
    public static let simccSplitRatio = 2.0
    /// rtmlib normalises the BGR crop with these, in this order (the RGB means applied to BGR).
    public static let mean = (123.675, 116.28, 103.53)
    public static let std = (58.395, 57.12, 57.375)

    /// bbox -> centre and (aspect-fixed) scale, as rtmlib's bbox_xyxy2cs(padding=1.25) + top_down_affine.
    public static func centerScale(_ box: Box, inputWidth: Int = inputWidth, inputHeight: Int = inputHeight)
        -> (center: Point, scale: Point) {
        let c = Point(box[0] + box[2], box[1] + box[3]) * 0.5
        let s = Point(box[2] - box[0], box[3] - box[1]) * 1.25
        let aspect = Double(inputWidth) / Double(inputHeight)
        let scale = s.x > s.y * aspect ? Point(s.x, s.x / aspect) : Point(s.y * aspect, s.y)
        return (c, scale)
    }

    /// 2x3 affine matrix that maps frame pixels into the model input (rtmlib get_warp_matrix,
    /// rot 0), with the float32 rounding of the three source/destination points cv2 sees.
    public static func warpMatrix(center: Point, scale: Point, inputWidth: Int = inputWidth,
                                  inputHeight: Int = inputHeight) -> [[Double]] {
        let f = { (v: Double) in Double(Float(v)) }
        let srcW = scale.x, dstW = Double(inputWidth), dstH = Double(inputHeight)
        let src0 = Point(f(center.x), f(center.y))
        let src1 = Point(f(center.x), f(center.y + srcW * -0.5))
        let d = Point(f(src0.x - src1.x), f(src0.y - src1.y))
        let src2 = Point(f(src1.x - d.y), f(src1.y + d.x))
        let dst0 = Point(dstW * 0.5, dstH * 0.5)
        let dst1 = Point(dstW * 0.5, dstH * 0.5 + dstW * -0.5)
        let dd = dst0 - dst1
        let dst2 = Point(dst1.x - dd.y, dst1.y + dd.x)
        return affineFrom3(src: [src0, src1, src2], dst: [dst0, dst1, dst2])
    }

    /// cv2.getAffineTransform: the affine map sending 3 points onto 3 points.
    static func affineFrom3(src: [Point], dst: [Point]) -> [[Double]] {
        var A = Matrix(6, 6); var b = [Double](repeating: 0, count: 6)
        for i in 0..<3 {
            A[2 * i, 0] = src[i].x; A[2 * i, 1] = src[i].y; A[2 * i, 2] = 1
            A[2 * i + 1, 3] = src[i].x; A[2 * i + 1, 4] = src[i].y; A[2 * i + 1, 5] = 1
            b[2 * i] = dst[i].x; b[2 * i + 1] = dst[i].y
        }
        let x = A.solve(b) ?? [0, 0, 0, 0, 0, 0]
        return [[x[0], x[1], x[2]], [x[3], x[4], x[5]]]
    }

    /// SimCC decode for one person: simccX (K, Wx), simccY (K, Wy) as flat row-major arrays.
    /// Returns keypoints in frame pixels and scores (mean of the two axis maxima).
    public static func decode(simccX: [Float], simccY: [Float], keypoints K: Int, center: Point, scale: Point,
                              inputWidth: Int = inputWidth, inputHeight: Int = inputHeight) -> ([Point], [Double]) {
        let wx = simccX.count / K, wy = simccY.count / K
        var kps: [Point] = [], scores: [Double] = []
        for k in 0..<K {
            var bx = 0, mx = -Float.infinity
            for j in 0..<wx where simccX[k * wx + j] > mx { mx = simccX[k * wx + j]; bx = j }
            var by = 0, my = -Float.infinity
            for j in 0..<wy where simccY[k * wy + j] > my { my = simccY[k * wy + j]; by = j }
            // rtmlib: vals = 0.5 * (max_x + max_y) in the model's float32
            let v = Float(0.5) * (mx + my)
            var loc = Point(Double(Float(bx)), Double(Float(by)))
            if v <= 0 { loc = Point(-1, -1) }
            // float32 locs / 2.0 (float32) / input size * scale + center - scale / 2 (float64)
            let l = Point(Double(Float(loc.x) / Float(simccSplitRatio)), Double(Float(loc.y) / Float(simccSplitRatio)))
            let p = l / Point(Double(inputWidth), Double(inputHeight)) * scale + center - scale / 2
            kps.append(p); scores.append(Double(v))
        }
        return (kps, scores)
    }
}
