import CLiteRT
import Foundation

/// A .tflite model compiled by LiteRT (CompiledModel C API) for one set of accelerators, with its
/// input and output buffers made once (managed buffers from the model's requirements, so a GPU or NPU
/// gets the kind of memory it wants). Float32 inputs and outputs only (our three models' I/O is float32
/// also in their fp16 versions). Not thread-safe: one caller at a time.
final class LiteRTModel {
    enum Accelerator: String { case npu, gpu, cpu }

    struct Tensor {
        let name: String
        let shape: [Int]
        var isInt32 = false
        var count: Int { shape.reduce(1, *) }
    }

    let path: String
    let accelerator: Accelerator
    let inputs: [Tensor]
    let outputs: [Tensor]
    /// whether the accelerator took the whole graph (LiteRtCompiledModelIsFullyAccelerated)
    let fullyAccelerated: Bool
    private let model: LiteRtModel
    private let compiled: LiteRtCompiledModel
    private var inBufs: [LiteRtTensorBuffer?]
    private var outBufs: [LiteRtTensorBuffer?]

    /// Threads for what runs on the CPU (the whole model on a phone without NPU/GPU support, the emulator).
    nonisolated(unsafe) static var cpuThreads = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))

    init(path: String, accelerator: Accelerator) throws {
        self.path = path
        self.accelerator = accelerator
        let env = try LiteRTEnv.shared()
        var m: LiteRtModel?
        try check(LiteRtCreateModelFromFile(env, path, &m), "读模型 \(path)")
        model = m!
        var sig: LiteRtSignature?
        try check(LiteRtGetModelSignature(model, 0, &sig), "模型签名")
        var nIn: LiteRtParamIndex = 0, nOut: LiteRtParamIndex = 0
        try check(LiteRtGetNumSignatureInputs(sig, &nIn), "输入个数")
        try check(LiteRtGetNumSignatureOutputs(sig, &nOut), "输出个数")
        var opts: LiteRtOptions?
        try check(LiteRtCreateOptions(&opts), "选项")
        defer { LiteRtDestroyOptions(opts) }
        let cpu = LiteRtHwAcceleratorSet(kLiteRtHwAcceleratorCpu.rawValue)
        let hw: LiteRtHwAcceleratorSet
        switch accelerator {
        case .npu: hw = LiteRtHwAcceleratorSet(kLiteRtHwAcceleratorNpu.rawValue) | cpu
        case .gpu: hw = LiteRtHwAcceleratorSet(kLiteRtHwAcceleratorGpu.rawValue) | cpu
        case .cpu: hw = cpu
        }
        try check(LiteRtSetOptionsHardwareAccelerators(opts, hw), "选硬件")
        // XNNPACK's default is one thread; the parts on the CPU get all the big cores
        try check(BAAddCpuThreads(opts, Int32(Self.cpuThreads)), "CPU 线程数")
        var cm: LiteRtCompiledModel?
        try check(LiteRtCreateCompiledModel(env, model, opts, &cm), "编译模型（\(accelerator.rawValue)）")
        compiled = cm!
        var full = false
        _ = LiteRtCompiledModelIsFullyAccelerated(compiled, &full)
        fullyAccelerated = full

        func tensors(_ n: LiteRtParamIndex, input: Bool) throws -> ([Tensor], [LiteRtTensorBuffer?]) {
            var ts: [Tensor] = [], bufs: [LiteRtTensorBuffer?] = []
            for i in 0..<n {
                var t: LiteRtTensor?
                var name: UnsafePointer<CChar>?
                if input {
                    try check(LiteRtGetSignatureInputTensorByIndex(sig, i, &t), "输入张量")
                    _ = LiteRtGetSignatureInputName(sig, i, &name)
                } else {
                    try check(LiteRtGetSignatureOutputTensorByIndex(sig, i, &t), "输出张量")
                    _ = LiteRtGetSignatureOutputName(sig, i, &name)
                }
                var type = LiteRtRankedTensorType()
                try check(LiteRtGetRankedTensorType(t, &type), "张量类型")
                guard type.element_type == kLiteRtElementTypeFloat32 || type.element_type == kLiteRtElementTypeInt32 else {
                    throw BridgeError("模型的输入输出不是 float32 / int32")
                }
                let rank = Int(type.layout.rank)
                let shape = withUnsafeBytes(of: type.layout.dimensions) { Array($0.bindMemory(to: Int32.self).prefix(rank)).map(Int.init) }
                var req: LiteRtTensorBufferRequirements?
                if input { try check(LiteRtGetCompiledModelInputBufferRequirements(cm, 0, i, &req), "输入要求") }
                else { try check(LiteRtGetCompiledModelOutputBufferRequirements(cm, 0, i, &req), "输出要求") }
                var buf: LiteRtTensorBuffer?
                try check(LiteRtCreateManagedTensorBufferFromRequirements(env, &type, req, &buf), "张量内存")
                ts.append(Tensor(name: name.map { String(cString: $0) } ?? "\(i)", shape: shape, isInt32: type.element_type == kLiteRtElementTypeInt32))
                bufs.append(buf)
            }
            return (ts, bufs)
        }
        (inputs, inBufs) = try tensors(nIn, input: true)
        (outputs, outBufs) = try tensors(nOut, input: false)
    }

    deinit {
        for b in inBufs + outBufs { LiteRtDestroyTensorBuffer(b) }
        LiteRtDestroyCompiledModel(compiled)
        LiteRtDestroyModel(model)
    }

    func index(input name: String) -> Int? { inputs.firstIndex { $0.name == name } }
    func index(output name: String) -> Int? { outputs.firstIndex { $0.name == name } }

    /// Fill input `i` (inputs[i].count floats).
    func write<R>(input i: Int, _ body: (UnsafeMutableBufferPointer<Float>) throws -> R) throws -> R {
        var p: UnsafeMutableRawPointer?
        try check(LiteRtLockTensorBuffer(inBufs[i], &p, kLiteRtTensorBufferLockModeWrite), "写输入")
        defer { LiteRtUnlockTensorBuffer(inBufs[i]) }
        return try body(UnsafeMutableBufferPointer(start: p!.assumingMemoryBound(to: Float.self), count: inputs[i].count))
    }

    /// Fill an int32 input.
    func writeInt32(input i: Int, _ values: [Int32]) throws {
        var p: UnsafeMutableRawPointer?
        try check(LiteRtLockTensorBuffer(inBufs[i], &p, kLiteRtTensorBufferLockModeWrite), "写输入")
        defer { LiteRtUnlockTensorBuffer(inBufs[i]) }
        let dst = p!.assumingMemoryBound(to: Int32.self)
        for k in 0..<inputs[i].count { dst[k] = k < values.count ? values[k] : 0 }
    }

    /// Read output `i` after `run`.
    func read<R>(output i: Int, _ body: (UnsafeBufferPointer<Float>) throws -> R) throws -> R {
        var p: UnsafeMutableRawPointer?
        try check(LiteRtLockTensorBuffer(outBufs[i], &p, kLiteRtTensorBufferLockModeRead), "读输出")
        defer { LiteRtUnlockTensorBuffer(outBufs[i]) }
        return try body(UnsafeBufferPointer(start: p!.assumingMemoryBound(to: Float.self), count: outputs[i].count))
    }

    func run() throws {
        try check(LiteRtRunCompiledModel(compiled, 0, inBufs.count, &inBufs, outBufs.count, &outBufs), "运行模型")
    }

    /// The model on the best accelerator that takes it: NPU, then GPU, then CPU (`order`).
    static func best(path: String, order: [Accelerator] = [.npu, .gpu, .cpu]) throws -> LiteRTModel {
        var last: Error?
        for a in order {
            do {
                let m = try LiteRTModel(path: path, accelerator: a)
                if a == .cpu || m.fullyAccelerated { return m }
            } catch { last = error }
        }
        throw last ?? BridgeError("没有能跑 \(path) 的硬件")
    }
}

/// One LiteRT environment for the process (it holds the accelerator registry).
enum LiteRTEnv {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var env: LiteRtEnvironment?

    static func shared() throws -> LiteRtEnvironment {
        lock.lock(); defer { lock.unlock() }
        if let env { return env }
        var e: LiteRtEnvironment?
        try check(LiteRtCreateEnvironment(0, nil, &e), "LiteRT 环境")
        env = e
        return e!
    }
}

private func check(_ s: LiteRtStatus, _ what: String) throws {
    guard s == kLiteRtStatusOk else { throw BridgeError("LiteRT \(what)：\(String(cString: LiteRtGetStatusString(s)))") }
}
