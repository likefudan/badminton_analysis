import Foundation
import XCTest
@testable import AnalysisKit

/// The letterbox resize and the pose crop against cv2 (export_golden.py units, "image_ops").
final class ImageOpsTests: XCTestCase {
    lazy var g: JSON = try! Golden.load("units")["image_ops"]!

    func bytes(_ j: JSON) -> [UInt8] { [UInt8](Data(base64Encoded: j.string!)!) }

    /// (largest difference, number of differing values)
    func compare(_ a: [UInt8], _ b: [UInt8]) -> (Int, Int) {
        XCTAssertEqual(a.count, b.count)
        var worst = 0, n = 0
        for (x, y) in zip(a, b) where x != y { worst = max(worst, abs(Int(x) - Int(y))); n += 1 }
        return (worst, n)
    }

    func testResizeAndWarp() {
        let size = g["size"]!.ints, W = size[0], H = size[1]
        let src = lcgBytes(W * H * 3, seed: g["seed"]!.int!)
        // the same picture as BGRA (what the app reads from the video) must give the same bytes
        var bgra = [UInt8](repeating: 255, count: W * H * 4)
        for i in 0..<(W * H) { for c in 0..<3 { bgra[i * 4 + c] = src[i * 3 + c] } }
        for (name, buf, order, bpp) in [("bgr", src, PixelImage.Order.bgr, 3), ("bgra", bgra, .bgra, 4)] {
            buf.withUnsafeBufferPointer { p in
                let img = PixelImage(width: W, height: H, bytesPerRow: W * bpp, order: order, data: p)
                for c in g["resize"]!.array! {
                    let r = c["roi"]!.ints, s = c["size"]!.ints
                    let out = ImageOps.resizeLinear(img, roi: (r[0], r[1], r[2], r[3]), width: s[0], height: s[1])
                    let (worst, n) = compare(out, bytes(c["bgr"]!))
                    // OpenCV 5.0's INTER_LINEAR for 3 channels rounds most scales a little differently from
                    // its classic fixed-point kernel (see ImageOps): never by more than 2 grey levels
                    XCTAssertLessThanOrEqual(worst, 2, "\(name) resize \(r) -> \(s)")
                    XCTAssertLessThan(n, out.count * 2 / 5, "\(name) resize \(r) -> \(s)")
                    print("resize \(name) \(r) -> \(s): \(n) of \(out.count) differ, at most \(worst)")
                }
                let ws = g["warp_size"]!.ints
                for c in g["warp"]!.array! {
                    let m = PoseModel.warpMatrix(center: c["center"]!.point, scale: c["scale"]!.point,
                                                 inputWidth: ws[0], inputHeight: ws[1])
                    let out = ImageOps.warpAffineLinear(img, m, width: ws[0], height: ws[1])
                    let (worst, n) = compare(out, bytes(c["bgr"]!))
                    XCTAssertLessThanOrEqual(worst, 1, "\(name) warp \(c["box"]!.ds)")
                    XCTAssertLessThan(n, out.count / 200, "\(name) warp \(c["box"]!.ds)")
                    print("warp \(name) \(c["box"]!.ds): \(n) of \(out.count) differ, at most \(worst)")
                }
            }
        }
    }

    func testCenterScaleMatchesRtmlib() {
        for c in g["warp"]!.array! {
            let b = c["box"]!.ds
            let (center, scale) = PoseModel.centerScale(Box(b[0], b[1], b[2], b[3]), inputWidth: 96, inputHeight: 128)
            assertClose([center, scale], [c["center"]!.point, c["scale"]!.point], 1e-9, "center/scale")
        }
    }
}

final class MedianTests: XCTestCase {
    /// The histogram median gives the bytes of sorting each column, for odd and even counts.
    func testHistogramMedianMatchesSort() {
        var rng = SystemRandomNumberGenerator()
        for n in [1, 2, 3, 4, 7, 300, 301] {
            let w = 37, h = 29
            let imgs = (0..<n).map { k in
                RGBImage(width: w, height: h, data: (0..<(w * h * 3)).map { i in
                    // a mix of smooth values, repeats and the extremes
                    i % 5 == 0 ? UInt8.random(in: 0...255, using: &rng) : UInt8((i * 7 + k * 13) % (i % 3 == 0 ? 2 : 256))
                })
            }
            XCTAssertEqual(RGBImage.median(imgs), RGBImage.medianSorted(imgs), "n=\(n)")
        }
    }
}
