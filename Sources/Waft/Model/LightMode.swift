import Foundation

/// When to get by with less, so Waft is never what slows a Mac down. It decides by itself, because
/// nobody should have to know about it.
struct LightMode: Equatable {
    /// Fewer frames: in Low Power Mode, and while the Mac is so hot that macOS slows it down.
    var savesPower: Bool
    /// Less sharpness in large windows: on Macs with 8 GB, and while memory is short.
    var savesMemory: Bool

    init(memory: UInt64 = ProcessInfo.processInfo.physicalMemory, isLowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
         heat: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState, isMemoryShort: Bool) {
        savesPower = isLowPower || heat == .serious || heat == .critical
        savesMemory = memory <= 8 << 30 || isMemoryShort
    }
}
