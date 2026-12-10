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

    /// ModelInputPlan (what the app's GPU shrink runs) gives modelInput's picture, step by step.
    func testModelInputPlan() {
        var rng = SystemRandomNumberGenerator()
        for (w, h) in [(3840, 2160), (1920, 1080), (1280, 720), (1080, 1920), (2160, 3840), (512, 288), (640, 360), (3072, 1728)] {
            let img = RGBImage(width: w, height: h, data: (0..<(w * h * 3)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            guard let plan = ModelInputPlan(width: w, height: h) else { return XCTFail("\(w)x\(h)") }
            XCTAssertEqual(plan.run(img), img.modelInput(), "\(w)x\(h) \(plan.steps)")
        }
        XCTAssertEqual(ModelInputPlan(width: 3840, height: 2160)?.steps, [.block(k: 3), .horizontal(outW: 512), .vertical(outH: 288)])
        XCTAssertEqual(ModelInputPlan(width: 1080, height: 1920)?.steps, [.vertical(outH: 288), .horizontal(outW: 512)])
        XCTAssertNil(ModelInputPlan(width: 2100, height: 1201))  // k = 2, odd height: OpenCV's generic area resampling
        for k in 2...4 {
            let t = RGBImage.blockTable(k)
            XCTAssertEqual(t.count, 255 * k * k + 1)
            XCTAssertEqual(t.last, 255)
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
