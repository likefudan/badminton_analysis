import XCTest
@testable import AnalysisKit

/// The shortcuts the app takes must give exactly what the reference path gives.
final class AppPathTests: XCTestCase {
    func testModelInputStraightFromFrame() {
        var rng = SystemRandomNumberGenerator()
        for (w, h, order) in [(3072, 1728, PixelImage.Order.bgra), (2048, 1152, .bgra), (1920, 1080, .bgra), (2100, 1200, .rgba), (640, 360, .bgr)] {
            let step = order == .bgr ? 3 : 4
            let bpr = w * step + 16  // padded rows, as CVPixelBuffers have
            let bytes = (0..<(bpr * h)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            bytes.withUnsafeBufferPointer { buf in
                let px = PixelImage(width: w, height: h, bytesPerRow: bpr, order: order, data: buf)
                let ref = RGBImage(px).modelInput()
                let fast = RGBImage.modelInput(px)
                XCTAssertEqual(fast, ref, "\(w)x\(h) \(order)")
                XCTAssertEqual(fast.width, ShuttleNet.width)
            }
        }
    }

    func testRGBCopyOrder() {
        let bytes: [UInt8] = [1, 2, 3, 255, 4, 5, 6, 255]
        bytes.withUnsafeBufferPointer { buf in
            XCTAssertEqual(RGBImage(PixelImage(width: 2, height: 1, bytesPerRow: 8, order: .bgra, data: buf)).data, [3, 2, 1, 6, 5, 4])
            XCTAssertEqual(RGBImage(PixelImage(width: 2, height: 1, bytesPerRow: 8, order: .rgba, data: buf)).data, [1, 2, 3, 4, 5, 6])
        }
    }
}
