import Foundation

/// When to get by with less, so Waft is never what slows a Mac down. It decides by itself, because
/// nobody should have to know about it.
struct LightMode: Equatable {
    /// Fewer frames: in Low Power Mode, and while the Mac is so hot that macOS slows it down.
    var savesPower: Bool
    /// Less sharpness in large windows, and nothing kept while other windows cover Waft's: on Macs with 8 GB, and while memory is short.
    var savesMemory: Bool

    /// Whether this is a Mac with 8 GB. That never changes while Waft runs.
    @MainActor static let isSmallMac = isSmall(ProcessInfo.processInfo.physicalMemory) || DebugState.shows("saving")
    private static func isSmall(_ memory: UInt64) -> Bool { memory <= 8 << 30 }

    init(memory: UInt64 = ProcessInfo.processInfo.physicalMemory, isLowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
         heat: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState, isMemoryShort: Bool) {
        savesPower = isLowPower || heat == .serious || heat == .critical
        savesMemory = Self.isSmall(memory) || isMemoryShort
    }
}
