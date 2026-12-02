import Foundation
import Darwin
import IOKit
import IOKit.ps

/// 用户可见的软件名称。内部标识（bundle id、配置目录、target 名）保持 Pulse 不变，
/// 以免破坏已有配置与会话的兼容性。
enum AppBrand {
    static let displayName = "用量监控"
}

// MARK: - Models

struct CPUInfo {
    var user: Double = 0
    var system: Double = 0
    var idle: Double = 0
    var usage: Double = 0
}

struct MemoryInfo {
    var usedBytes: UInt64 = 0
    var totalBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    var pressure: String = "正常"

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(usedBytes) / Double(totalBytes) * 100
    }
}

struct DiskVolume {
    var name: String
    var path: String
    var totalBytes: UInt64
    var availableBytes: UInt64

    var usedBytes: UInt64 {
        totalBytes > availableBytes ? totalBytes - availableBytes : 0
    }
    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(usedBytes) / Double(totalBytes) * 100
    }
}

struct BatteryInfo {
    var percent: Int = 0
    var isCharging: Bool = false
    var onAC: Bool = false
    var minutesRemaining: Int?
    var cycleCount: Int?
    var designCycleCount: Int?
}

struct Snapshot {
    var date: Date = Date()
    var cpu: CPUInfo = CPUInfo()
    var memory: MemoryInfo = MemoryInfo()
    var disks: [DiskVolume] = []
    var battery: BatteryInfo?
    var aiProviders: [AIProviderState] = []
    /// 当前激活的 AI id，面板中会排在最前。
    var activeProviderID: String = AIProviderRegistry.defaultActiveID
    /// 按 AI id 分组的自定义额度展示项；为空时对应 AI 使用自动采集的默认展示。
    var displayItems: [String: [QuotaDisplayItem]] = [:]
}

// MARK: - CPU

final class CPUMonitor {
    private var previous: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?

    func sample() -> CPUInfo? {
        var info = host_cpu_load_info()
        let count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            var c = count
            return pointer.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { raw in
                host_statistics(mach_host_self(), host_flavor_t(HOST_CPU_LOAD_INFO), raw, &c)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)

        defer { previous = (user, system, idle, nice) }
        guard let last = previous else { return CPUInfo() }

        let dUser = user > last.user ? user - last.user : 0
        let dSystem = system > last.system ? system - last.system : 0
        let dIdle = idle > last.idle ? idle - last.idle : 0
        let dNice = nice > last.nice ? nice - last.nice : 0
        let total = dUser + dSystem + dIdle + dNice
        guard total > 0 else { return CPUInfo() }

        return CPUInfo(
            user: Double(dUser + dNice) / Double(total) * 100,
            system: Double(dSystem) / Double(total) * 100,
            idle: Double(dIdle) / Double(total) * 100,
            usage: Double(total - dIdle) / Double(total) * 100
        )
    }
}

// MARK: - Memory

final class MemoryPressureMonitor {
    static let shared = MemoryPressureMonitor()
    private let source = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: .main)
    private(set) var level: String = "正常"

    init() {
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if self.source.mask.contains(.critical) {
                self.level = "紧张"
            } else if self.source.mask.contains(.warning) {
                self.level = "偏高"
            } else {
                self.level = "正常"
            }
        }
        source.resume()
    }
}

func collectMemory() -> MemoryInfo {
    var stats = vm_statistics64()
    let count = mach_msg_type_number_t(
        MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
    )
    let result = withUnsafeMutablePointer(to: &stats) { pointer -> kern_return_t in
        var c = count
        return pointer.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { raw in
            host_statistics64(mach_host_self(), host_flavor_t(HOST_VM_INFO64), raw, &c)
        }
    }

    var total: UInt64 = 0
    var size = MemoryLayout<UInt64>.size
    sysctlbyname("hw.memsize", &total, &size, nil, 0)

    guard result == KERN_SUCCESS, total > 0 else {
        return MemoryInfo(totalBytes: total)
    }

    let page = UInt64(vm_page_size)
    let free = UInt64(stats.free_count) * page
    let inactive = UInt64(stats.inactive_count) * page
    let wired = UInt64(stats.wire_count) * page
    let compressed = UInt64(stats.compressor_page_count) * page
    let used = total > free + inactive ? total - free - inactive : 0

    return MemoryInfo(
        usedBytes: used,
        totalBytes: total,
        wiredBytes: wired,
        compressedBytes: compressed,
        pressure: MemoryPressureMonitor.shared.level
    )
}

// MARK: - Disk

func collectDisks() -> [DiskVolume] {
    let keys: [URLResourceKey] = [
        .volumeNameKey, .volumeTotalCapacityKey,
        .volumeAvailableCapacityKey, .volumeIsLocalKey
    ]
    let urls = FileManager.default.mountedVolumeURLs(
        includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]
    ) ?? []

    var result: [DiskVolume] = []
    for url in urls {
        guard let values = try? url.resourceValues(forKeys: Set(keys)),
              values.volumeIsLocal == true,
              let total = values.volumeTotalCapacity, total > 0,
              let available = values.volumeAvailableCapacity else { continue }
        result.append(DiskVolume(
            name: values.volumeName ?? url.lastPathComponent,
            path: url.path,
            totalBytes: UInt64(total),
            availableBytes: UInt64(max(0, available))
        ))
    }
    return result.sorted { $0.totalBytes > $1.totalBytes }
}

// MARK: - Battery

func collectBattery() -> BatteryInfo? {
    let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let sources = IOPSCopyPowerSourcesList(blob).takeRetainedValue() as? [AnyObject] ?? []

    for source in sources {
        guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
              let present = description[kIOPSIsPresentKey] as? Int, present == 1,
              let max = description[kIOPSMaxCapacityKey] as? Int, max > 0,
              let current = description[kIOPSCurrentCapacityKey] as? Int else { continue }

        let state = description[kIOPSPowerSourceStateKey] as? String ?? ""
        let charging = (description[kIOPSIsChargingKey] as? Int ?? 0) == 1
        let timeKey = charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
        let minutes = description[timeKey] as? Int
        let providesTime = (description["Battery Provides Time Remaining"] as? Int ?? 0) == 1
        let remaining: Int? = (providesTime && minutes != nil && minutes! > 0) ? minutes : nil

        return BatteryInfo(
            percent: Int(Double(current) / Double(max) * 100),
            isCharging: charging,
            onAC: state == kIOPSACPowerValue,
            minutesRemaining: remaining,
            cycleCount: batteryCycleCount(),
            designCycleCount: description["DesignCycleCount"] as? Int
        )
    }
    return nil
}

private func batteryCycleCount() -> Int? {
    let service = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceMatching("AppleSmartBattery")
    )
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    guard let property = IORegistryEntryCreateCFProperty(
        service, "CycleCount" as CFString, kCFAllocatorDefault, 0
    )?.takeRetainedValue() as? NSNumber else { return nil }
    return property.intValue
}

// MARK: - Formatting

func byteString(_ bytes: UInt64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var index = 0
    while value >= 1024 && index < units.count - 1 {
        value /= 1024
        index += 1
    }
    return index == 0
        ? String(format: "%.0f %@", value, units[index])
        : String(format: "%.1f %@", value, units[index])
}
