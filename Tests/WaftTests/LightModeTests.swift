import Foundation
import Testing
@testable import Waft

struct LightModeTests {
    private func mode(gigabytes: UInt64 = 16, isLowPower: Bool = false, heat: ProcessInfo.ThermalState = .nominal, isMemoryShort: Bool = false) -> LightMode {
        LightMode(memory: gigabytes << 30, isLowPower: isLowPower, heat: heat, isMemoryShort: isMemoryShort)
    }

    @Test func mostMacsGetEverything() {
        for heat in [ProcessInfo.ThermalState.nominal, .fair] {
            #expect(!mode(heat: heat).savesPower && !mode(heat: heat).savesMemory)
        }
    }

    @Test func savesPowerWhenItCounts() {
        #expect(mode(isLowPower: true).savesPower)
        #expect(mode(heat: .serious).savesPower && mode(heat: .critical).savesPower)
        #expect(!mode(isLowPower: true, heat: .critical).savesMemory)
    }

    @Test func savesMemoryWhenItCounts() {
        #expect(mode(gigabytes: 8).savesMemory && !mode(gigabytes: 12).savesMemory)
        #expect(mode(isMemoryShort: true).savesMemory && !mode(isMemoryShort: true).savesPower)
    }
}
