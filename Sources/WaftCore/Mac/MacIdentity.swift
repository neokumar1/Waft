import Foundation
import IOKit
import SystemConfiguration

/// What this Mac is, read entirely from macOS. Nothing is looked up online.
public struct MacIdentity: Codable, Equatable, Sendable {
    public var computerName: String
    /// For example "MacBook Pro (16-inch, 2021)".
    public var marketingName: String
    /// For example "MacBookPro18,2".
    public var modelIdentifier: String
    /// For example "M1 Max".
    public var chip: String
    public var cpuCores: Int
    public var gpuCores: Int?
    public var memoryGB: Int
    public var fanCount: Int
    /// The enclosure colour index that CoreTypes uses, when macOS reports one.
    public var colorCode: Int?

    public init(
        computerName: String, marketingName: String, modelIdentifier: String, chip: String,
        cpuCores: Int, gpuCores: Int?, memoryGB: Int, fanCount: Int, colorCode: Int?
    ) {
        self.computerName = computerName
        self.marketingName = marketingName
        self.modelIdentifier = modelIdentifier
        self.chip = chip
        self.cpuCores = cpuCores
        self.gpuCores = gpuCores
        self.memoryGB = memoryGB
        self.fanCount = fanCount
        self.colorCode = colorCode
    }

    public var chipGeneration: Int? { Self.generation(ofChip: chip) }

    public var year: Int? {
        marketingName.firstMatch(of: /\b(20\d\d)\b/).flatMap { Int($0.1) }
    }

    /// Codes CoreTypes may know this Mac by, most specific first.
    public var deviceModelCodes: [String] {
        (colorCode.map { ["\(modelIdentifier)@ECOLOR=\($0)"] } ?? []) + [modelIdentifier]
    }

    static func generation(ofChip chip: String) -> Int? {
        chip.firstMatch(of: /\bM(\d+)\b/).flatMap { Int($0.1) }
    }

    public static func current(smc: SMCPort?) -> MacIdentity {
        let model = sysctlString("hw.model") ?? "Mac"
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Apple silicon"
        return MacIdentity(
            computerName: SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac",
            marketingName: deviceTreeString("IODeviceTree:/product", "product-name") ?? model,
            modelIdentifier: model,
            chip: brand.hasPrefix("Apple ") ? String(brand.dropFirst(6)) : brand,
            cpuCores: sysctlInt("hw.physicalcpu") ?? ProcessInfo.processInfo.processorCount,
            gpuCores: gpuCoreCount(),
            memoryGB: Int((sysctlInt("hw.memsize") ?? 0) / 1_073_741_824),
            fanCount: smc?.number("FNum").map { Int($0) } ?? 0,
            colorCode: housingColor()
        )
    }

    /// How many cores of each kind the chip has, fastest first. For example 4 and 6 on an M4.
    public static func coreCounts() -> [Int] {
        (0..<(sysctlInt("hw.nperflevels") ?? 0)).compactMap { sysctlInt("hw.perflevel\($0).physicalcpu") }
    }

    /// For example "27.2.1 (26B131)".
    public static var macOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let number = "\(version.majorVersion).\(version.minorVersion)" + (version.patchVersion > 0 ? ".\(version.patchVersion)" : "")
        return number + (sysctlString("kern.osversion").map { " (\($0))" } ?? "")
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        // 32 bit values only fill the low half, which is what we want on Apple silicon.
        return Int(value)
    }

    private static func deviceTreeData(_ path: String, _ property: String) -> Data? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return IORegistryEntryCreateCFProperty(entry, property as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data
    }

    private static func deviceTreeString(_ path: String, _ property: String) -> String? {
        guard let data = deviceTreeData(path, property) else { return nil }
        let text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    private static func gpuCoreCount() -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
    }

    /// The device tree stores the colour as four 32 bit integers. The last one is the enclosure.
    private static func housingColor() -> Int? {
        for path in ["IODeviceTree:/chosen", "IODeviceTree:/"] {
            guard let data = deviceTreeData(path, "housing-color") else { continue }
            if let code = decodeHousingColor(data) { return code }
        }
        return nil
    }

    static func decodeHousingColor(_ data: Data) -> Int? {
        let bytes = Array(data)
        let words = stride(from: 0, to: bytes.count - bytes.count % 4, by: 4).map { start in
            bytes[start..<start + 4].reversed().reduce(0) { $0 << 8 | Int($1) }
        }
        return words.last { $0 > 0 && $0 < 64 }
    }
}
