import Darwin
import Foundation
import IOKit

/// Raw counters read in one sample. Rates and percentages come from the
/// difference between two samples (`SystemStatsSample.derive`).
struct SystemCounters: Equatable, Sendable {
    /// CPU ticks summed over all cores.
    var cpuUser: UInt64 = 0
    var cpuSystem: UInt64 = 0
    var cpuIdle: UInt64 = 0
    var cpuNice: UInt64 = 0
    /// Bytes.
    var memoryUsed: UInt64 = 0
    var memoryTotal: UInt64 = 0
    /// Cumulative interface bytes (all non-loopback interfaces).
    var networkIn: UInt64 = 0
    var networkOut: UInt64 = 0
    var diskFree: Int64?
    var diskTotal: Int64?
    /// 0…1, when the GPU driver reports it.
    var gpuUtilization: Double?
    var time: TimeInterval = 0
}

/// Derived values shown in the UI.
struct SystemStatsSample: Equatable, Sendable {
    /// 0…1
    var cpu: Double
    /// 0…1
    var memory: Double
    var memoryUsed: UInt64
    var memoryTotal: UInt64
    /// Bytes per second.
    var networkIn: Double
    var networkOut: Double
    var diskFree: Int64?
    var diskTotal: Int64?
    var gpu: Double?

    /// Pure: two counter snapshots → rates. Counter resets (wrap, interface
    /// reset) produce 0 instead of a negative spike.
    static func derive(previous: SystemCounters, current: SystemCounters) -> SystemStatsSample {
        func delta(_ new: UInt64, _ old: UInt64) -> Double { new >= old ? Double(new - old) : 0 }
        let busy = delta(current.cpuUser, previous.cpuUser) + delta(current.cpuSystem, previous.cpuSystem) + delta(current.cpuNice, previous.cpuNice)
        let total = busy + delta(current.cpuIdle, previous.cpuIdle)
        let seconds = max(current.time - previous.time, 0.001)
        return SystemStatsSample(
            cpu: total > 0 ? min(1, busy / total) : 0,
            memory: current.memoryTotal > 0 ? Double(current.memoryUsed) / Double(current.memoryTotal) : 0,
            memoryUsed: current.memoryUsed, memoryTotal: current.memoryTotal,
            networkIn: delta(current.networkIn, previous.networkIn) / seconds,
            networkOut: delta(current.networkOut, previous.networkOut) / seconds,
            diskFree: current.diskFree, diskTotal: current.diskTotal, gpu: current.gpuUtilization
        )
    }
}

enum StatsFormat {
    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    static func bytes(_ value: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .binary) + "/s"
    }
}

/// Reads the counters with cheap kernel calls (no subprocesses, no
/// permissions): host_processor_info, host_statistics64, getifaddrs,
/// volume resource values, and the GPU's IORegistry performance statistics.
enum SystemCounterReader {
    static func read(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> SystemCounters {
        var counters = SystemCounters(time: now)
        readCPU(into: &counters)
        readMemory(into: &counters)
        readNetwork(into: &counters)
        readDisk(into: &counters)
        counters.gpuUtilization = readGPU()
        return counters
    }

    private static func readCPU(into counters: inout SystemCounters) {
        var processorCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &processorCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        for cpu in 0..<Int(processorCount) {
            let base = cpu * Int(CPU_STATE_MAX)
            counters.cpuUser += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            counters.cpuSystem += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            counters.cpuIdle += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            counters.cpuNice += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }
    }

    /// "Used" like Activity Monitor: app (active + wired) + compressed.
    private static func readMemory(into counters: inout SystemCounters) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        counters.memoryTotal = ProcessInfo.processInfo.physicalMemory
        guard result == KERN_SUCCESS else { return }
        let page = UInt64(sysconf(_SC_PAGESIZE))
        let appPages = UInt64(stats.internal_page_count) - UInt64(stats.purgeable_count)
        let used = (appPages + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
        counters.memoryUsed = min(used, counters.memoryTotal)
    }

    private static func readNetwork(into counters: inout SystemCounters) {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return }
        defer { freeifaddrs(addresses) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  (entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK)) == 0,
                  let data = entry.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
            counters.networkIn += UInt64(data.pointee.ifi_ibytes)
            counters.networkOut += UInt64(data.pointee.ifi_obytes)
        }
    }

    private static func readDisk(into counters: inout SystemCounters) {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        counters.diskFree = values?.volumeAvailableCapacityForImportantUsage
        counters.diskTotal = values?.volumeTotalCapacity.map(Int64.init)
    }

    /// "Device Utilization %" from the GPU driver's PerformanceStatistics
    /// (public IORegistry, no permission). Nil where not reported.
    static func readGPU() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            best = max(best ?? 0, value / 100)
        }
        return best
    }
}
