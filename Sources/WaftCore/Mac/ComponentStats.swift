import Darwin
import Foundation
import IOKit
import IOKit.ps

public struct CPUStats: Equatable, Sendable {
    public struct Core: Equatable, Sendable {
        /// For example "Performance", or nil when macOS doesn't say.
        public var kind: String?
        /// From 0 to 1.
        public var load: Double
    }
    public struct App: Equatable, Sendable, Identifiable {
        public var name: String
        /// Share of the whole CPU, from 0 to 1.
        public var load: Double
        public var id: String { name }
    }
    public var cores: [Core]
    /// The busiest apps belonging to this user. macOS keeps the rest private.
    public var apps: [App]
    public var load: Double { cores.isEmpty ? 0 : cores.map(\.load).reduce(0, +) / Double(cores.count) }

    public init(cores: [Core], apps: [App]) {
        self.cores = cores
        self.apps = apps
    }
}

public struct GPUStats: Equatable, Sendable {
    public var load: Double?
    public var memory: Int64?

    /// From the graphics driver's own statistics.
    public init?(_ statistics: [String: Any]) {
        load = (statistics["Device Utilization %"] as? NSNumber).map { min(max($0.doubleValue / 100, 0), 1) }
        memory = (statistics["In use system memory"] as? NSNumber)?.int64Value
        if load == nil, memory == nil { return nil }
    }
}

public struct MemoryStats: Equatable, Sendable {
    public enum Pressure: Int, Sendable { case normal = 1, elevated = 2, critical = 4 }
    public var total: Int64
    /// Memory apps, macOS and compression are holding, counted as Activity Monitor does.
    public var used: Int64
    public var compressed: Int64
    public var cached: Int64
    public var swap: Int64?
    public var pressure: Pressure?
}

public struct StorageStats: Equatable, Sendable {
    public var free: Int64
    public var total: Int64
    /// Bytes a second. Nil until there are two readings to compare.
    public var reading: Double?
    public var writing: Double?
}

public struct BatteryStats: Equatable, Sendable {
    /// From 0 to 1.
    public var charge: Double?
    public var cycles: Int?
    /// Positive while charging, negative while the Mac runs on the battery.
    public var watts: Double?
    public var isCharging: Bool
    public var isPluggedIn: Bool
    /// Until empty or full, whichever it's heading for.
    public var minutes: Int?

    /// - Parameters:
    ///   - source: What macOS reports for the battery as a power source.
    ///   - battery: The battery's own registry entry.
    public init?(source: [String: Any], battery: [String: Any]) {
        guard !source.isEmpty || !battery.isEmpty else { return nil }
        func number(_ value: Any?) -> Int? { (value as? NSNumber).map { Int(truncatingIfNeeded: $0.int64Value) } }
        if let now = number(source["Current Capacity"]), let full = number(source["Max Capacity"]), full > 0 {
            charge = min(max(Double(now) / Double(full), 0), 1)
        }
        isCharging = (source["Is Charging"] as? NSNumber)?.boolValue ?? false
        isPluggedIn = (source["Power Source State"] as? String) == "AC Power"
        cycles = number(battery["CycleCount"])
        if let millivolts = number(battery["Voltage"]), let milliamps = number(battery["Amperage"]) {
            watts = Double(millivolts) * Double(milliamps) / 1_000_000
        }
        // macOS says -1 or 0 while it's still working it out.
        let left = isCharging ? number(source["Time to Full Charge"]) : isPluggedIn ? nil : number(source["Time to Empty"])
        minutes = left.flatMap { $0 > 0 ? $0 : nil }
    }
}

public enum ComponentStats: Equatable, Sendable {
    case cpu(CPUStats), gpu(GPUStats), memory(MemoryStats), storage(StorageStats), battery(BatteryStats)
}

/// Reads the details of each part. Everything comes from macOS on this Mac, without a password.
public actor ComponentReader {
    private struct Ticks { var busy: UInt32, total: UInt32 }
    private var coreTicks: [Ticks] = []
    private var programs: [Int32: Program] = [:]
    private var programsReadAt: UInt64 = 0
    private var diskBytes: (read: Int64, written: Int64, at: UInt64)?
    /// What macOS would clear away to make room, on top of what's empty. It takes longer to work that out than
    /// everything else here together, so half a minute goes by before it's asked again.
    private var clearable: (bytes: Int64, at: UInt64)?
    private lazy var kinds = Self.coreKinds()

    public init() {}

    /// Forgets the last readings, so the next ones aren't averaged over a long gap.
    public func reset() {
        coreTicks = []
        programs = [:]
        diskBytes = nil
    }

    public func read(_ group: SensorGroup) -> ComponentStats? {
        switch group {
        case .cpu: readCPU().map(ComponentStats.cpu)
        case .gpu: readGPU().map(ComponentStats.gpu)
        case .memory: readMemory().map(ComponentStats.memory)
        case .storage: readStorage().map(ComponentStats.storage)
        case .battery: readBattery().map(ComponentStats.battery)
        case .other: nil
        }
    }

    // MARK: - CPU

    /// Nil the first time, because load is the difference between two readings.
    private func readCPU() -> CPUStats? {
        let now = Self.ticks()
        let before = coreTicks
        coreTicks = now
        let apps = readApps(cores: now.count)
        guard !now.isEmpty, before.count == now.count else { return nil }
        let cores = zip(before, now).enumerated().map { index, pair in
            let total = pair.1.total &- pair.0.total
            let load = total > 0 ? Double(pair.1.busy &- pair.0.busy) / Double(total) : 0
            return CPUStats.Core(kind: index < kinds.count ? kinds[index] : nil, load: min(load, 1))
        }
        return CPUStats(cores: cores, apps: apps)
    }

    private static func ticks() -> [Ticks] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var size: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &size) == KERN_SUCCESS, let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(size) * vm_size_t(MemoryLayout<integer_t>.size)) }
        return (0..<Int(count)).map { core in
            func state(_ offset: Int32) -> UInt32 { UInt32(bitPattern: info[core * Int(CPU_STATE_MAX) + Int(offset)]) }
            let busy = state(CPU_STATE_USER) &+ state(CPU_STATE_SYSTEM) &+ state(CPU_STATE_NICE)
            return Ticks(busy: busy, total: busy &+ state(CPU_STATE_IDLE))
        }
    }

    /// What each core is, in the order macOS numbers them.
    private static func coreKinds() -> [String?] {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [] }
        defer { IOObjectRelease(cpus) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var letters: [Int: String] = [:]
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            func property(_ name: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let id = (property("logical-cpu-id") as? NSNumber)?.intValue, let type = property("cluster-type") as? Data else { continue }
            letters[id] = String(decoding: type.prefix { $0 != 0 }, as: UTF8.self)
        }
        let levels = (0..<(sysctlInteger("hw.nperflevels") ?? 0)).compactMap { level -> (name: String, count: Int)? in
            guard let name = sysctlText("hw.perflevel\(level).name"), let count = sysctlInteger("hw.perflevel\(level).logicalcpu") else { return nil }
            return (name, count)
        }
        return name(cores: (0..<(letters.keys.max().map { $0 + 1 } ?? 0)).map { letters[$0] }, levels: levels)
    }

    /// Matches the letters in the device tree with the names macOS uses for them.
    static func name(cores: [String?], levels: [(name: String, count: Int)]) -> [String?] {
        cores.map { letter in
            guard let letter else { return nil }
            let count = cores.count { $0 == letter }
            return (levels.first { $0.name.hasPrefix(letter) && $0.count == count } ?? levels.first { $0.count == count })?.name
        }
    }

    /// Something that's running, and the processor time it has used so far.
    struct Program {
        /// The number of a program that has quit goes to another one later. Two programs never have both in common.
        var started: UInt64
        var time: UInt64
        var name: String?
    }

    private func readApps(cores: Int) -> [CPUStats.App] {
        let now = mach_absolute_time()
        var current: [Int32: Program] = [:]
        var pids = [Int32](repeating: 0, count: 4096)
        let found = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        for pid in pids.prefix(max(found, 0)) where pid > 0 {
            var usage = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            if result == 0 { current[pid] = Program(started: usage.ri_proc_start_abstime, time: usage.ri_user_time &+ usage.ri_system_time) }
        }
        let available = Double(max(now - programsReadAt, 1)) * Double(max(cores, 1))
        let used = Self.timeUsed(by: &current, since: programs, name: Self.appName)
        programs = current
        programsReadAt = now
        return used.map { CPUStats.App(name: $0.key, load: Double($0.value) / available) }.filter { $0.load >= 0.001 }
            .sorted { ($0.load, $1.name) > ($1.load, $0.name) }.prefix(3).map { $0 }
    }

    /// The time each app has used since the last reading. Finding out a name takes a while, so
    /// that only happens for programs that did something, and once for each.
    static func timeUsed(by programs: inout [Int32: Program], since before: [Int32: Program], name: (Int32) -> String?) -> [String: UInt64] {
        var used: [String: UInt64] = [:]
        for (pid, old) in before {
            guard var program = programs[pid], program.started == old.started else { continue }
            program.name = old.name ?? (program.time > old.time ? name(pid) : nil)
            programs[pid] = program
            if let name = program.name, program.time > old.time { used[name, default: 0] += program.time - old.time }
        }
        return used
    }

    private static func appName(_ pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? appName(path: String(decoding: buffer.prefix(Int(length)), as: UTF8.self)) : nil
    }

    /// Helpers count towards the app they live in.
    static func appName(path: String) -> String {
        let parts = path.split(separator: "/")
        if let app = parts.first(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
        let name = parts.last.map(String.init) ?? path
        // Safari and other apps share these, and macOS doesn't say which app a page belongs to.
        if name.hasPrefix("com.apple.WebKit") { return "Web pages" }
        // "com.apple.quicklook.ThumbnailsAgent" says no more than "ThumbnailsAgent".
        let words = name.split(separator: ".")
        return words.count > 2 && words[0].count <= 3 ? String(words[words.count - 1]) : name
    }

    // MARK: - GPU, memory, storage

    private func readGPU() -> GPUStats? {
        (Self.properties(["PerformanceStatistics"], of: "IOAccelerator")["PerformanceStatistics"] as? [String: Any]).flatMap(GPUStats.init)
    }

    private func readMemory() -> MemoryStats? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = Int64(getpagesize())
        let compressed = Int64(info.compressor_page_count)
        let app = Int64(info.internal_page_count) - Int64(info.purgeable_count)
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
        return MemoryStats(
            total: Int64(ProcessInfo.processInfo.physicalMemory),
            used: (app + Int64(info.wire_count) + compressed) * page,
            compressed: compressed * page,
            cached: (Int64(info.external_page_count) + Int64(info.purgeable_count)) * page,
            swap: hasSwap ? Int64(swap.xsu_used) : nil,
            pressure: Self.sysctlInteger("kern.memorystatus_vm_pressure_level").flatMap(MemoryStats.Pressure.init))
    }

    private func readStorage() -> StorageStats? {
        let home = URL(filePath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        guard let total = values?.volumeTotalCapacity, let empty = values?.volumeAvailableCapacity else { return nil }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if clearable.map({ now - $0.at > 30_000_000_000 }) ?? true {
            let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            clearable = (free.map { max($0 - Int64(empty), 0) } ?? clearable?.bytes ?? 0, now)
        }
        var stats = StorageStats(free: Int64(empty) + (clearable?.bytes ?? 0), total: Int64(total))
        let bytes = Self.internalDiskBytes()
        if let bytes, let before = diskBytes, now > before.at {
            let seconds = Double(now - before.at) / 1e9
            stats.reading = Double(max(bytes.read - before.read, 0)) / seconds
            stats.writing = Double(max(bytes.written - before.written, 0)) / seconds
        }
        diskBytes = bytes.map { ($0.read, $0.written, now) }
        return stats
    }

    /// Bytes moved since the Mac started, by the disks built into it.
    private static func internalDiskBytes() -> (read: Int64, written: Int64)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var sum: (read: Int64, written: Int64)?
        while case let driver = IOIteratorNext(iterator), driver != 0 {
            defer { IOObjectRelease(driver) }
            let protocolInfo = IORegistryEntrySearchCFProperty(
                driver, kIOServicePlane, "Protocol Characteristics" as CFString, kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? [String: Any]
            guard protocolInfo?["Physical Interconnect Location"] as? String == "Internal",
                  let statistics = IORegistryEntryCreateCFProperty(driver, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                  let read = statistics["Bytes (Read)"] as? NSNumber, let written = statistics["Bytes (Write)"] as? NSNumber else { continue }
            sum = ((sum?.read ?? 0) + read.int64Value, (sum?.written ?? 0) + written.int64Value)
        }
        return sum
    }

    // MARK: - Battery

    private func readBattery() -> BatteryStats? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        let sources = (IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]) ?? []
        let source = sources.lazy
            .compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
            .first { $0["Type"] as? String == "InternalBattery" }
        return BatteryStats(source: source ?? [:], battery: Self.properties(["CycleCount", "Voltage", "Amperage"], of: "AppleSmartBattery"))
    }

    /// The "Maximum Capacity" shown in System Settings. Only macOS's own report has
    /// this exact number; working it out from the battery gives a slightly different one.
    public nonisolated static func batteryHealth() async -> String? {
        await Task.detached {
            let process = Process(), output = Pipe()
            process.executableURL = URL(filePath: "/usr/sbin/system_profiler")
            process.arguments = ["SPPowerDataType", "-json"]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil, let data = try? output.fileHandleForReading.readToEnd() else { return nil }
            process.waitUntilExit()
            return batteryHealth(report: data)
        }.value
    }

    static func batteryHealth(report: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: report) as? [String: Any],
              let items = root["SPPowerDataType"] as? [[String: Any]] else { return nil }
        return items.lazy.compactMap { $0["sppower_battery_health_info"] as? [String: Any] }
            .compactMap { $0["sppower_battery_health_maximum_capacity"] as? String }.first
    }

    // MARK: - Helpers

    private static func properties(_ keys: [String], of name: String) -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        return keys.reduce(into: [:]) { result, key in
            result[key] = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
    }

    private static func sysctlInteger(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }

    private static func sysctlText(_ name: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: 64)
        var size = buffer.count
        return sysctlbyname(name, &buffer, &size, nil, 0) == 0 ? String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self) : nil
    }
}
