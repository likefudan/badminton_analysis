import AnalysisKit
import CoreVideo
import Foundation
import Metal

/// TrackNet's input picture made on the GPU: the decoded frame shrunk to 512x288 and laid out as the
/// model's three planes (R, G, B), 0...1, in the model's number type. The same integer arithmetic as
/// the CPU path (`RGBImage.modelInput` = OpenCV's block average + Pillow's bicubic, then
/// `TrackNetModel.picture`), so the bytes are identical: the steps come from `ModelInputPlan`, the
/// weights from `RGBImage.flatCoeffs` / `blockTable`, and the last step looks each byte value up in a
/// table the CPU conversion made. The GPU is otherwise idle (the models run on the Neural Engine).
///
/// `picture` returns nil when it cannot do a frame (no Metal, a frame size the plan does not cover, a
/// buffer Metal cannot read); the caller then takes the CPU path.
final class GPUShrink {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let textureCache: CVMetalTextureCache
    private let unpack, block, horizontal, vertical, planes: MTLComputePipelineState
    private let valueTable: MTLBuffer  // byte value -> the model's number (2 or 4 bytes)
    private let bytesPerValue: Int
    private var prepared: Prepared?

    /// `valueBytes`: for each byte value 0...255, its bytes as `TrackNetModel.picture` stores it
    /// (float16 or float32 of v / 255), concatenated.
    init?(valueBytes: [UInt8]) {
        guard valueBytes.count == 256 * 2 || valueBytes.count == 256 * 4,
              let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache else { return nil }
        let opts = MTLCompileOptions()
        opts.mathMode = .safe  // nothing here relies on float maths, but keep the compiler from reassociating
        guard let lib = try? device.makeLibrary(source: Self.source, options: opts) else { return nil }
        func pipe(_ name: String) -> MTLComputePipelineState? {
            lib.makeFunction(name: name).flatMap { try? device.makeComputePipelineState(function: $0) }
        }
        bytesPerValue = valueBytes.count / 256
        guard let u = pipe("unpack"), let b = pipe("block_average"), let h = pipe("horizontal"), let v = pipe("vertical"),
              let p = pipe(bytesPerValue == 2 ? "planes16" : "planes32"),
              let t = device.makeBuffer(bytes: valueBytes, length: valueBytes.count, options: .storageModeShared) else { return nil }
        self.device = device; self.queue = queue; textureCache = cache
        unpack = u; block = b; horizontal = h; vertical = v; planes = p; valueTable = t
    }

    /// One frame's picture (same bytes as `TrackNetModel.picture(RGBImage.modelInput(frame))`), or nil.
    func picture(_ pb: CVPixelBuffer) -> [UInt8]? {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        if prepared?.width != w || prepared?.height != h { prepared = Prepared(device: device, width: w, height: h) }
        guard let p = prepared, p.ok else { return nil }
        var cvTex: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, pb, nil, .bgra8Unorm, w, h, 0, &cvTex) == kCVReturnSuccess,
              let cvTex, let tex = CVMetalTextureGetTexture(cvTex),
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { return nil }

        // frame -> packed RGB bytes, then the plan's steps, ping-ponging between two buffers
        enc.setComputePipelineState(unpack)
        enc.setTexture(tex, index: 0)
        enc.setBuffer(p.bufs[0], offset: 0, index: 0)
        var dims = SIMD4<Int32>(Int32(w), Int32(h), 0, 0)
        enc.setBytes(&dims, length: MemoryLayout<SIMD4<Int32>>.size, index: 1)
        dispatch(enc, unpack, w, h)
        var cur = 0, cw = w, ch = h
        for s in p.steps {
            let src = p.bufs[cur], dst = p.bufs[1 - cur]
            switch s.kind {
            case .block(let k):
                enc.setComputePipelineState(block)
                var d = SIMD4<Int32>(Int32(cw), Int32(ch), Int32(k), 0)
                enc.setBuffer(src, offset: 0, index: 0); enc.setBuffer(dst, offset: 0, index: 1)
                enc.setBytes(&d, length: MemoryLayout<SIMD4<Int32>>.size, index: 2)
                enc.setBuffer(s.table, offset: 0, index: 3)
                cw /= k; ch /= k
                dispatch(enc, block, cw, ch)
            case .horizontal(let outW):
                enc.setComputePipelineState(horizontal)
                var d = SIMD4<Int32>(Int32(cw), Int32(ch), Int32(outW), Int32(s.maxTaps))
                enc.setBuffer(src, offset: 0, index: 0); enc.setBuffer(dst, offset: 0, index: 1)
                enc.setBytes(&d, length: MemoryLayout<SIMD4<Int32>>.size, index: 2)
                enc.setBuffer(s.start, offset: 0, index: 3); enc.setBuffer(s.taps, offset: 0, index: 4)
                enc.setBuffer(s.weights, offset: 0, index: 5)
                cw = outW
                dispatch(enc, horizontal, cw, ch)
            case .vertical(let outH):
                enc.setComputePipelineState(vertical)
                var d = SIMD4<Int32>(Int32(cw), Int32(ch), Int32(outH), Int32(s.maxTaps))
                enc.setBuffer(src, offset: 0, index: 0); enc.setBuffer(dst, offset: 0, index: 1)
                enc.setBytes(&d, length: MemoryLayout<SIMD4<Int32>>.size, index: 2)
                enc.setBuffer(s.start, offset: 0, index: 3); enc.setBuffer(s.taps, offset: 0, index: 4)
                enc.setBuffer(s.weights, offset: 0, index: 5)
                ch = outH
                dispatch(enc, vertical, cw, ch)
            }
            cur = 1 - cur
        }
        precondition(cw == ShuttleNet.width && ch == ShuttleNet.height)
        enc.setComputePipelineState(planes)
        enc.setBuffer(p.bufs[cur], offset: 0, index: 0)
        enc.setBuffer(p.out, offset: 0, index: 1)
        enc.setBuffer(valueTable, offset: 0, index: 2)
        var n = Int32(cw * ch)
        enc.setBytes(&n, length: 4, index: 3)
        dispatch(enc, planes, cw * ch, 1)
        enc.endEncoding()
        let c0 = PerfTrace.on ? now() : 0
        cmd.commit()
        cmd.waitUntilCompleted()
        CVMetalTextureCacheFlush(textureCache, 0)  // let go of the decoded frame
        if PerfTrace.on {  // the performance test: the time the GPU spent on it (GPUStartTime/GPUEndTime, seconds)
            PerfTrace.mark("gpu.shrink", c0, now(), extra: max(0, cmd.gpuEndTime - cmd.gpuStartTime) * 1000)
        }
        guard cmd.status == .completed else { return nil }
        let bytes = 3 * cw * ch * bytesPerValue
        return [UInt8](UnsafeRawBufferPointer(start: p.out.contents(), count: bytes))
    }

    private func dispatch(_ enc: MTLComputeCommandEncoder, _ pso: MTLComputePipelineState, _ w: Int, _ h: Int) {
        let tw = pso.threadExecutionWidth
        let th = max(1, pso.maxTotalThreadsPerThreadgroup / tw)
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: tw, height: h == 1 ? 1 : th, depth: 1))
    }

    /// Buffers and weights for one frame size.
    private struct Prepared {
        enum Kind { case block(Int), horizontal(Int), vertical(Int) }
        struct Step {
            let kind: Kind
            var table: MTLBuffer?, start: MTLBuffer?, taps: MTLBuffer?, weights: MTLBuffer?
            var maxTaps = 0
        }
        let width: Int, height: Int
        var steps: [Step] = []
        var bufs: [MTLBuffer] = []
        var out: MTLBuffer!
        var ok = false

        init(device: MTLDevice, width: Int, height: Int) {
            self.width = width; self.height = height
            guard let plan = ModelInputPlan(width: width, height: height) else { return }
            var cw = width, ch = height
            for s in plan.steps {
                switch s {
                case .block(let k):
                    var st = Step(kind: .block(k))
                    let t = RGBImage.blockTable(k)
                    st.table = device.makeBuffer(bytes: t, length: t.count, options: .storageModeShared)
                    steps.append(st)
                    cw /= k; ch /= k
                case .horizontal(let outW):
                    steps.append(Self.pass(device, .horizontal(outW), cw, outW)); cw = outW
                case .vertical(let outH):
                    steps.append(Self.pass(device, .vertical(outH), ch, outH)); ch = outH
                }
            }
            let size = width * height * 3
            guard let a = device.makeBuffer(length: size, options: .storageModePrivate),
                  let b = device.makeBuffer(length: size, options: .storageModePrivate),
                  let o = device.makeBuffer(length: 3 * ShuttleNet.width * ShuttleNet.height * 4, options: .storageModeShared)
            else { return }
            bufs = [a, b]; out = o
            ok = steps.allSatisfy { st in
                if case .block = st.kind { return st.table != nil }
                return st.start != nil && st.taps != nil && st.weights != nil
            }
        }

        static func pass(_ device: MTLDevice, _ kind: Kind, _ inSize: Int, _ outSize: Int) -> Step {
            let c = RGBImage.flatCoeffs(inSize, outSize)
            precondition(c.precision == 22)  // the shader's shift
            var st = Step(kind: kind)
            st.start = device.makeBuffer(bytes: c.start, length: c.start.count * 4, options: .storageModeShared)
            st.taps = device.makeBuffer(bytes: c.taps, length: c.taps.count * 4, options: .storageModeShared)
            st.weights = device.makeBuffer(bytes: c.weights, length: c.weights.count * 4, options: .storageModeShared)
            st.maxTaps = c.maxTaps
            return st
        }
    }

    // Integer sums wrap as in Swift's &+ / &* (uint arithmetic, then the signed shift of clip8).
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // BGRA frame -> packed RGB bytes (the texture reads the bytes as v / 255; rint gives v back)
    kernel void unpack(texture2d<float, access::read> src [[texture(0)]], device uchar *dst [[buffer(0)]],
                       constant int4 &d [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
        if ((int)g.x >= d.x || (int)g.y >= d.y) return;
        float4 c = src.read(g);
        uint o = (g.y * (uint)d.x + g.x) * 3;
        dst[o] = (uchar)rint(c.r * 255.0f); dst[o + 1] = (uchar)rint(c.g * 255.0f); dst[o + 2] = (uchar)rint(c.b * 255.0f);
    }

    // OpenCV INTER_AREA k x k block average: sum the block, look the sum up (RGBImage.blockTable)
    kernel void block_average(device const uchar *src [[buffer(0)]], device uchar *dst [[buffer(1)]],
                              constant int4 &d [[buffer(2)]], device const uchar *table [[buffer(3)]],
                              uint2 g [[thread_position_in_grid]]) {
        int w = d.x, k = d.z, ow = d.x / k, oh = d.y / k;
        if ((int)g.x >= ow || (int)g.y >= oh) return;
        uint r = 0, gg = 0, b = 0;
        for (int dy = 0; dy < k; dy++) {
            device const uchar *s = src + (((int)g.y * k + dy) * w + (int)g.x * k) * 3;
            for (int dx = 0; dx < k; dx++) { r += s[0]; gg += s[1]; b += s[2]; s += 3; }
        }
        uint o = (g.y * (uint)ow + g.x) * 3;
        dst[o] = table[r]; dst[o + 1] = table[gg]; dst[o + 2] = table[b];
    }

    static inline uchar clip8(uint ss) {
        int v = as_type<int>(ss) >> 22;
        return (uchar)clamp(v, 0, 255);
    }

    // Pillow's horizontal pass: d = (inW, h, outW, maxTaps)
    kernel void horizontal(device const uchar *src [[buffer(0)]], device uchar *dst [[buffer(1)]],
                           constant int4 &d [[buffer(2)]], device const int *start [[buffer(3)]],
                           device const int *taps [[buffer(4)]], device const int *wts [[buffer(5)]],
                           uint2 g [[thread_position_in_grid]]) {
        int x = (int)g.x, y = (int)g.y;
        if (x >= d.z || y >= d.y) return;
        uint half_ = 1u << 21;
        uint r = half_, gg = half_, b = half_;
        device const uchar *s = src + (y * d.x + start[x]) * 3;
        device const int *k = wts + x * d.w;
        for (int i = 0; i < taps[x]; i++) {
            uint wt = as_type<uint>(k[i]);
            r += (uint)s[0] * wt; gg += (uint)s[1] * wt; b += (uint)s[2] * wt;
            s += 3;
        }
        uint o = (y * d.z + x) * 3;
        dst[o] = clip8(r); dst[o + 1] = clip8(gg); dst[o + 2] = clip8(b);
    }

    // Pillow's vertical pass: d = (w, inH, outH, maxTaps)
    kernel void vertical(device const uchar *src [[buffer(0)]], device uchar *dst [[buffer(1)]],
                         constant int4 &d [[buffer(2)]], device const int *start [[buffer(3)]],
                         device const int *taps [[buffer(4)]], device const int *wts [[buffer(5)]],
                         uint2 g [[thread_position_in_grid]]) {
        int x = (int)g.x, y = (int)g.y;
        if (x >= d.x || y >= d.z) return;
        uint half_ = 1u << 21;
        uint r = half_, gg = half_, b = half_;
        device const int *k = wts + y * d.w;
        for (int i = 0; i < taps[y]; i++) {
            device const uchar *s = src + ((start[y] + i) * d.x + x) * 3;
            uint wt = as_type<uint>(k[i]);
            r += (uint)s[0] * wt; gg += (uint)s[1] * wt; b += (uint)s[2] * wt;
        }
        uint o = (y * d.x + x) * 3;
        dst[o] = clip8(r); dst[o + 1] = clip8(gg); dst[o + 2] = clip8(b);
    }

    // packed RGB -> three planes of the model's numbers (looked up per byte value)
    kernel void planes16(device const uchar *src [[buffer(0)]], device ushort *dst [[buffer(1)]],
                         device const ushort *table [[buffer(2)]], constant int &n [[buffer(3)]],
                         uint2 g [[thread_position_in_grid]]) {
        int i = (int)g.x;
        if (i >= n) return;
        dst[i] = table[src[3 * i]]; dst[n + i] = table[src[3 * i + 1]]; dst[2 * n + i] = table[src[3 * i + 2]];
    }
    kernel void planes32(device const uchar *src [[buffer(0)]], device uint *dst [[buffer(1)]],
                         device const uint *table [[buffer(2)]], constant int &n [[buffer(3)]],
                         uint2 g [[thread_position_in_grid]]) {
        int i = (int)g.x;
        if (i >= n) return;
        dst[i] = table[src[3 * i]]; dst[n + i] = table[src[3 * i + 1]]; dst[2 * n + i] = table[src[3 * i + 2]];
    }
    """
}
