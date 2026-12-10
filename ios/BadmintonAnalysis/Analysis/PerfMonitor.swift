import Foundation
import UIKit

/// What the frame pass has done so far in this run (running totals, milliseconds): FrameClock.snapshot.
/// Two of these a few seconds apart give the speed and the time per model call in between.
struct PerfSnapshot: Sendable {
    var t = 0.0               // seconds (uptime)
    var frames = 0            // frames read in this run
    var decode = 0.0, shrink = 0.0, tracknet = 0.0, merge = 0.0
    var prep = 0.0, det = 0.0, pose = 0.0, appearance = 0.0
    var peopleFrames = 0      // frames that went through detection + pose
    var detectorOnGPU = false
}

/// The small performance panel of the analysis page (NightPerfPanel): speed over the last seconds, how hot
/// the phone says it is, CPU and memory of this app, and the time each model takes per call compared
/// with the beginning of the run.
///
/// iOS gives an app no GPU or Neural Engine load and no temperature in degrees. What it does give:
/// ProcessInfo.thermalState (four levels), the app's own CPU time and memory. A model that takes longer
/// on the same input than at the start is the sign that its chip is being slowed down.
///
/// It only reads: one PerfSnapshot a second from the frame loop's progress report (counters that were
/// kept already) plus a few system calls on the main thread. Nothing here feeds back into the analysis.
@MainActor
final class PerfMonitor: ObservableObject {
    static let shared = PerfMonitor()

    struct Point { var t: Double; var fps: Double; var thermal: ProcessInfo.ThermalState }
    struct Stage: Identifiable {
        var id: String { name }
        var name: String, chip: String
        var ms: Double
        var base: Double?     // the same at the start of this run
        var change: Double? { base.flatMap { $0 > 0.05 ? ms / $0 - 1 : nil } }
    }
    struct State {
        var jobId: String?
        var points: [Point] = []          // one a second, the last 10 minutes
        var recentFps: Double?            // the last 10 seconds
        var averageFps: Double?           // this run
        var startFps: Double?             // seconds 10–40 of this run
        var stages: [Stage] = []
        var thermal = ProcessInfo.ThermalState.nominal
        var cpuCores: Double?             // cores' worth of CPU this app used in the last second
        var cpuWatts: Double?             // the CPU energy this app used in the last second (the kernel's estimate)
        var gpuShare: Double?             // 0...1: GPU time of this app per second of wall time
        var gpuSeen = false               // the GPU counter has moved at all in this run
        var memoryMB: Double?
        var availableMB: Double?
        var lowPower = false
        var battery: Float?               // 0...1
        var charging = false
    }

    @Published private(set) var state = State()

    static let window = 10.0, history = 600.0
    private var snaps: [PerfSnapshot] = []
    private var first: PerfSnapshot?
    private var baseFrom: PerfSnapshot?
    private var base: (fps: Double, ms: [Double])?
    private var lastCPU: (t: Double, used: Double)?
    private var lastPower: (t: Double, gpuNs: UInt64, energyNj: UInt64)?
    private var firstGpuNs: UInt64?
    private var lastSnapT: Double?, lastSystemT = 0.0
    private var demo = false

    /// One report of the frame loop (about one a second while frames are being analysed).
    func record(_ jobId: String, _ s: PerfSnapshot?) {
        guard let s else { return }
        if state.jobId != jobId || s.frames < (snaps.last?.frames ?? 0) { reset(jobId) }  // another run
        if first == nil { first = s }
        lastSnapT = s.t
        snaps.append(s)
        snaps.removeAll { $0.t < s.t - Self.window - 1.5 }
        guard let f = first else { return }

        if baseFrom == nil, s.t >= f.t + 10 { baseFrom = s }
        if base == nil, let b = baseFrom, s.t >= b.t + 30 { base = (Self.fps(b, s), Self.ms(b, s)) }

        var st = state
        if let o = snaps.first, s.t - o.t >= 3 {
            let fps = Self.fps(o, s), ms = Self.ms(o, s)
            st.recentFps = fps
            st.stages = [
                Stage(name: "找球 TrackNet", chip: "神经引擎", ms: ms[0], base: base?.ms[0]),
                Stage(name: "人体检测", chip: s.detectorOnGPU ? "GPU" : "神经引擎", ms: ms[1], base: base?.ms[1]),
                Stage(name: "骨架", chip: "神经引擎", ms: ms[2], base: base?.ms[2]),
                Stage(name: "解码和缩图", chip: "硬解 + CPU", ms: ms[3], base: base?.ms[3]),
            ]
            st.points.append(Point(t: s.t, fps: fps, thermal: ProcessInfo.processInfo.thermalState))
            st.points.removeAll { $0.t < s.t - Self.history }
        }
        if s.t - f.t >= 5 { st.averageFps = Self.fps(f, s) }
        st.startFps = base?.fps
        system(&st, at: s.t)
        state = st
    }

    /// Once a second while the analysis page is on screen: the system's numbers (heat, CPU, memory) for the
    /// small dials also outside the frame pass, and the speed is taken away once no frame report came for 5 s.
    func tick() {
        if demo { return }
        let t = ProcessInfo.processInfo.systemUptime
        guard t - lastSystemT >= 0.9 else { return }
        var st = state
        if let l = lastSnapT, t - l > 5, st.recentFps != nil { st.recentFps = nil; st.stages = []; snaps = [] }
        system(&st, at: t)
        state = st
    }

    private func reset(_ jobId: String) {
        snaps = []; first = nil; baseFrom = nil; base = nil; firstGpuNs = nil
        state = State(jobId: jobId)
    }

    private static func fps(_ a: PerfSnapshot, _ b: PerfSnapshot) -> Double {
        Double(b.frames - a.frames) / max(b.t - a.t, 0.001)
    }

    /// Milliseconds per call between two snapshots: TrackNet per frame, detection and pose per analysed
    /// frame, decoding + shrinking + merging (the CPU work of every frame) per frame.
    private static func ms(_ a: PerfSnapshot, _ b: PerfSnapshot) -> [Double] {
        let n = Double(max(b.frames - a.frames, 1)), p = Double(max(b.peopleFrames - a.peopleFrames, 1))
        return [(b.tracknet - a.tracknet) / n, (b.det - a.det) / p, (b.pose - a.pose) / p,
                (b.decode - a.decode + b.shrink - a.shrink + b.merge - a.merge) / n]
    }

    // MARK: what the system tells an app

    private func system(_ st: inout State, at t: Double) {
        let info = ProcessInfo.processInfo
        lastSystemT = t
        st.thermal = info.thermalState
        st.lowPower = info.isLowPowerModeEnabled
        let used = Self.cpuSeconds()
        if let l = lastCPU, t - l.t > 0.2, t - l.t < 30 { st.cpuCores = max(0, used - l.used) / (t - l.t) }
        lastCPU = (t, used)
        if let p = Self.power() {
            if let l = lastPower, t - l.t > 0.2, t - l.t < 30, p.gpuNs >= l.gpuNs, p.energyNj >= l.energyNj {
                st.gpuShare = Double(p.gpuNs - l.gpuNs) / 1e9 / (t - l.t)
                st.cpuWatts = p.energyNj > 0 ? Double(p.energyNj - l.energyNj) / 1e9 / (t - l.t) : nil
            }
            if firstGpuNs == nil { firstGpuNs = p.gpuNs }
            st.gpuSeen = p.gpuNs > (firstGpuNs ?? 0)
            lastPower = (t, p.gpuNs, p.energyNj)
        }
        st.memoryMB = Self.footprint().map { Double($0) / 1_048_576 }
        let free = os_proc_available_memory()
        st.availableMB = free > 0 ? Double(free) / 1_048_576 : nil
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        st.battery = device.batteryLevel >= 0 ? device.batteryLevel : nil
        st.charging = device.batteryState == .charging || device.batteryState == .full
    }

    /// CPU time this app has used so far (all threads, user + system), in seconds.
    private static func cpuSeconds() -> Double {
        var u = rusage()
        guard getrusage(RUSAGE_SELF, &u) == 0 else { return 0 }
        return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6
            + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
    }

    /// What the kernel has charged this app so far: GPU time (nanoseconds) and CPU energy (nanojoules).
    /// task_info(TASK_POWER_INFO_V2) of the public SDK header mach/task_info.h; only this process, not
    /// the whole phone. The Neural Engine is not in it.
    private static func power() -> (gpuNs: UInt64, energyNj: UInt64)? {
        var info = task_power_info_v2_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_power_info_v2_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        #if arch(arm64)
        return (info.gpu_energy.task_gpu_utilisation, info.task_energy)
        #else
        return (info.gpu_energy.task_gpu_utilisation, 0)
        #endif
    }

    /// The memory iOS counts against this app (what the memory limit is about), in bytes.
    private static func footprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : nil
    }

    // MARK: sample numbers for screenshots

    #if DEBUG
    /// `-demoPerf <录像 id>`（和 -demoData 一起用）：填一段假的数据，看面板的样子。
    func fillDemo(_ jobId: String) {
        demo = true
        var st = State(jobId: jobId)
        let now = ProcessInfo.processInfo.systemUptime
        for i in 0..<600 {
            let x = Double(i) / 599
            let fps = x < 0.45 ? 33.2 - x : (x < 0.7 ? 32.7 - (x - 0.45) * 44 : 21.7 - (x - 0.7))
            st.points.append(Point(t: now - 600 + Double(i), fps: fps + sin(Double(i) * 0.7) * 0.4,
                                   thermal: x < 0.45 ? .nominal : (x < 0.65 ? .fair : .serious)))
        }
        st.recentFps = 21.4; st.averageFps = 25.0; st.startFps = 33.2
        st.stages = [Stage(name: "找球 TrackNet", chip: "神经引擎", ms: 19.8, base: 13.9),
                     Stage(name: "人体检测", chip: "GPU", ms: 21.5, base: 19.7),
                     Stage(name: "骨架", chip: "神经引擎", ms: 12.1, base: 8.8),
                     Stage(name: "解码和缩图", chip: "硬解 + CPU", ms: 6.3, base: 6.2)]
        st.thermal = .serious; st.cpuCores = 3.4; st.cpuWatts = 2.6; st.gpuShare = 0.04; st.gpuSeen = true; st.memoryMB = 1229; st.availableMB = 2150
        st.battery = 0.82; st.charging = true
        state = st
    }
    #endif
}
