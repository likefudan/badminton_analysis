import Darwin
import Foundation
import UIKit

/// The timing of one analysis for the full performance test (PerfTest): off unless a test runs.
///
/// When on, every `span` records when it started and ended (milliseconds of uptime, the clock `now()`
/// gives), on which thread, and how much CPU time that thread used in it (thread_info). Spans of the
/// frame pass's lines (FrameLine) say when a frame was handed to the line, when the line started it and
/// when it was done, so the time a frame waited for its line is seen apart from the time it was worked on.
///
/// It only takes timestamps: the analysis does exactly the same work with it on or off, in the same
/// order, and its results are the same bytes (checked in the Simulator when it was added).
final class PerfTrace: @unchecked Sendable {
    struct Event {
        var name: String
        var t0: Double          // ms, uptime
        var t1: Double
        var cpu: Double         // ms of this thread's CPU time inside the span; -1 when not measured
        var thread: UInt32
        var extra: Double = -1  // GPU time (GPUShrink), or for a line's item the time it was handed over
    }

    /// The trace being recorded, or nil (the normal case). Set by PerfTest before the analysis starts
    /// and cleared after it ends; read from any thread.
    nonisolated(unsafe) static var current: PerfTrace?

    let start = now()
    private let lock = NSLock()
    private var events: [Event] = []

    init() { events.reserveCapacity(1 << 16) }

    func add(_ e: Event) {
        lock.lock(); events.append(e); lock.unlock()
    }

    var all: [Event] { lock.lock(); defer { lock.unlock() }; return events }

    // MARK: recording (no-ops when off)

    /// Runs `body`, recording its wall time and this thread's CPU time under `name`.
    @inline(__always)
    static func span<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guard let tr = current else { return try body() }
        let c0 = threadCPU(), t0 = now()
        defer { tr.add(Event(name: name, t0: t0, t1: now(), cpu: threadCPU() - c0, thread: threadID())) }
        return try body()
    }

    /// The same for async work (it may move between threads, so only the wall time).
    static func span<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
        guard let tr = current else { return try await body() }
        let t0 = now()
        defer { tr.add(Event(name: name, t0: t0, t1: now(), cpu: -1, thread: 0)) }
        return try await body()
    }

    /// A span measured by the caller (times from `now()`).
    static func mark(_ name: String, _ t0: Double, _ t1: Double, cpu: Double = -1, extra: Double = -1) {
        current?.add(Event(name: name, t0: t0, t1: t1, cpu: cpu, thread: threadID(), extra: extra))
    }

    static var on: Bool { current != nil }

    /// CPU time (user + system) this thread has used, in ms.
    static func threadCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(pthread_mach_thread_np(pthread_self()), thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds + info.system_time.seconds) * 1000
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
    }

    static func threadID() -> UInt32 { pthread_mach_thread_np(pthread_self()) }
}

/// What the system says about the app while the test runs, twice a second: heat, CPU (the whole app and
/// each thread), memory, the CPU energy the kernel charged the app. Runs on a queue of its own.
final class PerfSampler: @unchecked Sendable {
    struct Sample {
        var t: Double                 // ms, uptime
        var thermal: Int              // ProcessInfo.ThermalState.rawValue
        var cpuCores: Double          // cores' worth of CPU since the sample before
        var footprintMB: Double
        var availableMB: Double
        var cpuWatts: Double?
    }
    struct ThreadUse { var name: String; var cpuMs: Double }

    private let queue = DispatchQueue(label: "dev.llmat.badmintonanalysis.perf.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var samples: [Sample] = []
    private var lastCPU: (t: Double, s: Double)?
    private var lastEnergy: (t: Double, nj: UInt64)?
    private var threads: [UInt64: (name: String, first: Double, last: Double)] = [:]
    private var tick = 0

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.sample() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.sync { sample() }
    }

    var all: [Sample] { lock.lock(); defer { lock.unlock() }; return samples }

    /// CPU time each thread used while the sampler ran (threads that ended between two samples are missed;
    /// the busiest ones live for the whole frame pass).
    var threadUse: [ThreadUse] {
        lock.lock(); defer { lock.unlock() }
        return threads.values.map { ThreadUse(name: $0.name, cpuMs: $0.last - $0.first) }
            .filter { $0.cpuMs > 0 }.sorted { $0.cpuMs > $1.cpuMs }
    }

    private func sample() {
        let t = now()
        let cpu = Self.processCPUSeconds()
        var s = Sample(t: t, thermal: ProcessInfo.processInfo.thermalState.rawValue, cpuCores: 0,
                       footprintMB: Double(Self.footprint()) / 1_048_576, availableMB: Double(os_proc_available_memory()) / 1_048_576)
        if let l = lastCPU, t > l.t { s.cpuCores = max(0, cpu - l.s) / ((t - l.t) / 1000) }
        lastCPU = (t, cpu)
        if let nj = Self.cpuEnergy() {
            if let l = lastEnergy, t > l.t, nj >= l.nj { s.cpuWatts = Double(nj - l.nj) / 1e9 / ((t - l.t) / 1000) }
            lastEnergy = (t, nj)
        }
        tick += 1
        let perThread = tick % 2 == 1 ? Self.threadTimes() : []
        lock.lock()
        samples.append(s)
        for (id, name, ms) in perThread {
            if let o = threads[id] { threads[id] = (name.isEmpty ? o.name : name, o.first, ms) }
            else { threads[id] = (name, ms, ms) }
        }
        lock.unlock()
    }

    // MARK: system calls

    static func processCPUSeconds() -> Double {
        var u = rusage()
        guard getrusage(RUSAGE_SELF, &u) == 0 else { return 0 }
        return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
    }

    static func vmInfo() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info : nil
    }

    static func footprint() -> UInt64 { vmInfo()?.phys_footprint ?? 0 }

    /// The highest memory footprint of the app since it started (the kernel's ledger), in MB.
    static func peakFootprintMB() -> Double { Double(vmInfo()?.ledger_phys_footprint_peak ?? 0) / 1_048_576 }

    static func cpuEnergy() -> UInt64? {
        #if arch(arm64)
        var info = task_power_info_v2_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_power_info_v2_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.task_energy : nil
        #else
        return nil
        #endif
    }

    /// Every thread of the app: (its system-wide id, its name, CPU ms used so far).
    static func threadTimes() -> [(UInt64, String, Double)] {
        var list: thread_act_array_t?
        var n: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &n) == KERN_SUCCESS, let list else { return [] }
        defer {
            for i in 0..<Int(n) { mach_port_deallocate(mach_task_self_, list[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(n) * MemoryLayout<thread_t>.stride))
        }
        var out: [(UInt64, String, Double)] = []
        for i in 0..<Int(n) {
            let th = list[i]
            var ext = thread_extended_info_data_t()
            var c1 = mach_msg_type_number_t(MemoryLayout<thread_extended_info_data_t>.size / MemoryLayout<integer_t>.size)
            let k1 = withUnsafeMutablePointer(to: &ext) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(c1)) { thread_info(th, thread_flavor_t(THREAD_EXTENDED_INFO), $0, &c1) }
            }
            var ident = thread_identifier_info_data_t()
            var c2 = mach_msg_type_number_t(MemoryLayout<thread_identifier_info_data_t>.size / MemoryLayout<integer_t>.size)
            let k2 = withUnsafeMutablePointer(to: &ident) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(c2)) { thread_info(th, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &c2) }
            }
            guard k1 == KERN_SUCCESS, k2 == KERN_SUCCESS else { continue }
            let name = withUnsafeBytes(of: ext.pth_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let ms = Double(ext.pth_user_time + ext.pth_system_time) / 1e6  // nanoseconds
            out.append((ident.thread_id, name, ms))
        }
        return out
    }
}
