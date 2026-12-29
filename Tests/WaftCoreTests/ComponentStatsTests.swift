import Foundation
import Testing
@testable import WaftCore

struct ComponentStatsTests {
    @Test func batteryReadsWhatMacOSReports() throws {
        let stats = try #require(BatteryStats(
            source: ["Current Capacity": 71, "Max Capacity": 100, "Is Charging": false, "Power Source State": "Battery Power", "Time to Empty": 232, "Time to Full Charge": 0],
            // The registry stores a negative current as a large unsigned number.
            battery: ["CycleCount": 305, "Voltage": 11767, "Amperage": NSNumber(value: UInt64(bitPattern: -1210))]))
        #expect(stats.charge == 0.71)
        #expect(stats.cycles == 305)
        #expect(stats.minutes == 232)
        #expect(!stats.isPluggedIn)
        #expect(abs(try #require(stats.watts) + 14.238) < 0.01)
    }

    @Test func missingValuesStayMissing() throws {
        #expect(BatteryStats(source: [:], battery: [:]) == nil)
        #expect(GPUStats([:]) == nil)
        let stats = try #require(BatteryStats(source: ["Is Charging": true, "Time to Full Charge": -1], battery: [:]))
        #expect(stats.charge == nil && stats.watts == nil && stats.cycles == nil && stats.minutes == nil)
        #expect(ComponentReader.batteryHealth(report: Data("{}".utf8)) == nil)
    }

    @Test func healthComesFromTheSystemReport() {
        let report = #"{"SPPowerDataType":[{"_name":"x"},{"sppower_battery_health_info":{"sppower_battery_health_maximum_capacity":"88%"}}]}"#
        #expect(ComponentReader.batteryHealth(report: Data(report.utf8)) == "88%")
    }

    @Test func coresGetTheirNames() {
        let m1 = ComponentReader.name(cores: ["E", "E", "P", "P", "P"], levels: [("Performance", 3), ("Efficiency", 2)])
        #expect(m1 == ["Efficiency", "Efficiency", "Performance", "Performance", "Performance"])
        // A letter that doesn't match any name still matches by how many there are.
        #expect(ComponentReader.name(cores: ["X", "P", "P"], levels: [("Super", 1), ("Performance", 2)]) == ["Super", "Performance", "Performance"])
        #expect(ComponentReader.name(cores: ["P", nil], levels: []) == [nil, nil])
    }

    @Test func helpersCountTowardsTheirApp() {
        #expect(ComponentReader.appName(path: "/Applications/Safari.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper") == "Safari")
        #expect(ComponentReader.appName(path: "/usr/libexec/trustd") == "trustd")
        #expect(ComponentReader.appName(path: "/System/x/com.apple.WebKit.GPU") == "Web pages")
        #expect(ComponentReader.appName(path: "/System/x/com.apple.quicklook.ThumbnailsAgent") == "ThumbnailsAgent")
        #expect(ComponentReader.appName(path: "/usr/local/bin/python3.14") == "python3.14")
    }

    /// macOS gives the number of a program that has quit to another one later.
    @Test func aReusedNumberIsAnotherProgram() {
        typealias Program = ComponentReader.Program
        var asked: [Int32] = []
        func use(_ now: inout [Int32: Program], since before: [Int32: Program], _ name: String) -> [String: UInt64] {
            ComponentReader.timeUsed(by: &now, since: before) { asked.append($0); return name }
        }
        let first = [Int32(7): Program(started: 100, time: 1000)]
        var second = [Int32(7): Program(started: 100, time: 1500), 8: Program(started: 300, time: 50)]
        #expect(use(&second, since: first, "Music") == ["Music": 500])
        // Known by now, so nobody has to ask again.
        var third = [Int32(7): Program(started: 100, time: 1600)]
        #expect(use(&third, since: second, "Wrong") == ["Music": 100])
        #expect(asked == [7])
        var fourth = [Int32(7): Program(started: 900, time: 5000)]
        #expect(use(&fourth, since: third, "Notes").isEmpty, "what another program did before says nothing about this one")
        var fifth = [Int32(7): Program(started: 900, time: 5400)]
        #expect(use(&fifth, since: fourth, "Notes") == ["Notes": 400])
    }

    @Test func everyPartReadsOnThisMac() async throws {
        let reader = ComponentReader()
        #expect(await reader.read(.cpu) == nil)
        try await Task.sleep(for: .milliseconds(200))
        guard case .cpu(let cpu)? = await reader.read(.cpu) else { Issue.record("No CPU reading"); return }
        #expect(cpu.cores.count == ProcessInfo.processInfo.processorCount)
        #expect((0...1).contains(cpu.load))
        guard case .memory(let memory)? = await reader.read(.memory) else { Issue.record("No memory reading"); return }
        #expect(memory.used > 0 && memory.used < memory.total)
        guard case .storage(let storage)? = await reader.read(.storage) else { Issue.record("No storage reading"); return }
        #expect(storage.free > 0 && storage.free < storage.total)
        // The same as macOS says, also while Waft doesn't ask it for everything again. Other programs write files in the meantime.
        let macOS = try URL(filePath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let free = max(macOS.volumeAvailableCapacityForImportantUsage ?? 0, Int64(try #require(macOS.volumeAvailableCapacity)))
        guard case .storage(let again)? = await reader.read(.storage) else { Issue.record("No second storage reading"); return }
        #expect(abs(storage.free - free) < 1_000_000_000 && abs(again.free - free) < 1_000_000_000)
    }
}
