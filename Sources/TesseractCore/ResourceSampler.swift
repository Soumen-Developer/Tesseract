import Foundation
import Darwin

public struct ResourceSample {
    public let cpuPercent: Double
    public let residentBytes: UInt64

    public init(cpuPercent: Double, residentBytes: UInt64) {
        self.cpuPercent = cpuPercent
        self.residentBytes = residentBytes
    }
}

/// Samples this process's CPU usage and memory footprint. Call `sample()` periodically
/// (e.g. once per second) from a single thread; CPU% is computed between successive calls.
/// `residentBytes(pid:)` reads another process's footprint (the music helper's).
public final class ResourceSampler {
    private var lastCPUSeconds: Double?
    private var lastWall: TimeInterval = 0

    public init() {}

    public func sample() -> ResourceSample {
        let now = ProcessInfo.processInfo.systemUptime
        let cpu = Self.processCPUSeconds()
        var percent = 0.0
        if let last = lastCPUSeconds, now > lastWall {
            percent = max(0, (cpu - last) / (now - lastWall) * 100)
        }
        lastCPUSeconds = cpu
        lastWall = now
        return ResourceSample(cpuPercent: percent, residentBytes: Self.physFootprint())
    }

    /// Another process's memory footprint (the same figure as `phys_footprint` here), through
    /// `proc_pid_rusage`; nil when the process is gone or can't be read.
    public func residentBytes(pid: pid_t) -> UInt64? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    private static func physFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
    }

    private static func seconds(_ t: time_value_t) -> Double {
        Double(t.seconds) + Double(t.microseconds) / 1_000_000
    }

    /// Total user+system CPU time: terminated threads (TASK_BASIC_INFO) plus live threads (TASK_THREAD_TIMES_INFO).
    private static func processCPUSeconds() -> Double {
        var total = 0.0
        var basic = task_basic_info_data_t()
        var bCount = mach_msg_type_number_t(MemoryLayout<task_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let bk = withUnsafeMutablePointer(to: &basic) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(bCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO), $0, &bCount)
            }
        }
        if bk == KERN_SUCCESS { total += seconds(basic.user_time) + seconds(basic.system_time) }

        var times = task_thread_times_info_data_t()
        var tCount = mach_msg_type_number_t(MemoryLayout<task_thread_times_info_data_t>.size / MemoryLayout<integer_t>.size)
        let tk = withUnsafeMutablePointer(to: &times) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(tCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_THREAD_TIMES_INFO), $0, &tCount)
            }
        }
        if tk == KERN_SUCCESS { total += seconds(times.user_time) + seconds(times.system_time) }
        return total
    }
}
