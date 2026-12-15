import Foundation
#if os(macOS)
import Darwin
import IOKit
#endif

/// Utilization values are percentages in 0...100. Missing inputs are not zero.
public struct HardwareSample: Sendable {
    public let timestamp: Date
    public let cpu: Double?
    public let cpuCores: [Double]
    public let gpu: Double?
    public let memoryUsedBytes: UInt64?
    public let memoryTotalBytes: UInt64?
    public let swapUsedBytes: UInt64?
    public let powerWatts: Double?
    public let gpuMHz: Double?
    public let thermal: String
    public let pressure: String

    public init(timestamp: Date, cpu: Double?, cpuCores: [Double], gpu: Double?,
                memoryUsedBytes: UInt64?, memoryTotalBytes: UInt64?, swapUsedBytes: UInt64?,
                powerWatts: Double?, gpuMHz: Double?, thermal: String, pressure: String) {
        self.timestamp = timestamp
        self.cpu = cpu
        self.cpuCores = cpuCores
        self.gpu = gpu
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.swapUsedBytes = swapUsedBytes
        self.powerWatts = powerWatts
        self.gpuMHz = gpuMHz
        self.thermal = thermal
        self.pressure = pressure
    }
}

/// A pull-only sampler. Use one instance on a serial executor for CPU deltas.
public final class HardwareSampler {
    private var previous: [[UInt32]] = []
    public init() {}

    public func collect() -> HardwareSample {
        #if os(macOS)
        let load = cpuLoad()
        return HardwareSample(
            timestamp: Date(), cpu: load.total, cpuCores: load.cores, gpu: gpuLoad(),
            memoryUsedBytes: memoryUsage(), memoryTotalBytes: ProcessInfo.processInfo.physicalMemory,
            swapUsedBytes: swapUsage(), powerWatts: nil, gpuMHz: nil,
            thermal: thermalStatus(), pressure: memoryPressure()
        )
        #else
        return HardwareSample(timestamp: Date(), cpu: nil, cpuCores: [], gpu: nil,
            memoryUsedBytes: nil, memoryTotalBytes: nil, swapUsedBytes: nil,
            powerWatts: nil, gpuMHz: nil, thermal: "Unavailable", pressure: "Unavailable")
        #endif
    }

    #if os(macOS)
    private func withHost<T>(_ use: (host_t) -> T) -> T {
        let port = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        return use(port)
    }

    private func cpuLoad() -> (total: Double?, cores: [Double]) {
        var cores: natural_t = 0
        var ticks: processor_info_array_t?
        var number: mach_msg_type_number_t = 0
        guard withHost({ host_processor_info($0, PROCESSOR_CPU_LOAD_INFO, &cores, &ticks, &number) }) == KERN_SUCCESS,
            let ticks else { return (nil, []) }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: ticks)),
                          vm_size_t(Int(number) * MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        guard cores > 0, cores <= 256, Int(number) == Int(cores) * stride else { return (nil, []) }
        let rows = (0..<Int(cores)).map { cpu in
            (0..<stride).map { UInt32(bitPattern: ticks[cpu * stride + $0]) }
        }
        defer { previous = rows }
        guard previous.count == rows.count else { return (nil, []) }
        var totalTicks: UInt64 = 0
        var busyTicks: UInt64 = 0
        var perCore: [Double] = []
        for (old, new) in zip(previous, rows) {
            let deltas = zip(new, old).map { UInt64($0.0 &- $0.1) }
            let total = deltas.reduce(0, +)
            if total == 0 {
                // A processor without a fresh reading makes the grid unavailable.
                return (nil, [])
            }
            let busy = total - deltas[Int(CPU_STATE_IDLE)]
            totalTicks += total
            busyTicks += busy
            perCore.append(100 * Double(busy) / Double(total))
        }
        return (totalTicks == 0 ? nil : 100 * Double(busyTicks) / Double(totalTicks), perCore)
    }

    private func memoryUsage() -> UInt64? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: capacity) { rebound in
                withHost { host_statistics64($0, HOST_VM_INFO64, rebound, &count) }
            }
        }
        guard result == KERN_SUCCESS, count >= capacity else { return nil }
        // Approximate non-reclaimable memory with anonymous resident, wired, and
        // compressor backing pages, excluding purgeable pages. Never call this
        // the RAM allocated to Ollama or an exact Activity Monitor measurement.
        let allocated = UInt64(stats.internal_page_count) + UInt64(stats.wire_count)
            + UInt64(stats.compressor_page_count)
        let reclaimable = min(allocated, UInt64(stats.purgeable_count))
        let bytes = (allocated - reclaimable) * UInt64(vm_kernel_page_size)
        return min(bytes, ProcessInfo.processInfo.physicalMemory)
    }

    private func swapUsage() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0,
              size == MemoryLayout<xsw_usage>.size else { return nil }
        return usage.xsu_used
    }

    private func memoryPressure() -> String {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return "Unavailable"
        }
        switch level {
        case 1: return "Normal"
        case 2: return "Elevated"
        case 4: return "Critical"
        default: return "Unavailable"
        }
    }

    private func thermalStatus() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Normal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unavailable"
        }
    }

    private func gpuLoad() -> Double? {
        guard let matching = IOServiceMatching("IOAccelerator") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var readings: [Double] = []
        for _ in 0..<16 {
            let device = IOIteratorNext(iterator)
            if device == 0 { break }
            defer { IOObjectRelease(device) }
            guard let props = IORegistryEntryCreateCFProperty(device, "PerformanceStatistics" as CFString,
                kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                let v = (props["Device Utilization %"] as? NSNumber)?.doubleValue,
                v.isFinite, (0...100).contains(v) else { continue }
            readings.append(v)
        }
        // Not a per-process GPU metric; if multiple devices report, show the peak device.
        return readings.max()
    }
    #endif
}
