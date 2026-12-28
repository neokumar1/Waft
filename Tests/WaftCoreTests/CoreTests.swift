import Foundation
import Testing
@testable import WaftCore

@Suite struct Decoding {
    @Test func readsEachType() {
        #expect(SMCValue(type: "flt ", bytes: [0x00, 0x00, 0x48, 0x42]).number == 50)
        #expect(SMCValue(type: "ui8 ", bytes: [2]).number == 2)
        #expect(SMCValue(type: "ui16", bytes: [0x01, 0x02]).number == 513)
        #expect(SMCValue(type: "ioft", bytes: [0, 0x80, 0x32, 0, 0, 0, 0, 0]).number == 50.5)
    }

    @Test func ignoresUnusableValues() {
        #expect(SMCValue(type: "flt ", bytes: [0, 0, 0xC0, 0x7F]).number == nil)
        #expect(SMCValue(type: "flt ", bytes: [0]).number == nil)
        #expect(SMCValue(type: "ch8*", bytes: [1, 2, 3, 4]).number == nil)
    }

    @Test func roundTrips() {
        let float = SMCValue(type: "flt ", bytes: [0, 0, 0, 0])
        #expect(float.replacing(with: 3200)?.number == 3200)
        #expect(float.replacing(with: .nan) == nil)
        #expect(SMCValue(type: "ui8 ", bytes: [0]).replacing(with: 256) == nil)
    }

    @Test func namesKeys() {
        for (text, isValid) in [("F0Tg", true), ("toolong", false), ("", false)] {
            #expect(FourCC(text)?.description == (isValid ? text : nil))
        }
    }
}

@Suite struct Curve {
    @Test func risesBetweenPoints() {
        let curve = FanCurve.standard
        #expect(curve.speed(at: 20) == 0)
        #expect(abs(curve.speed(at: 60) - 0.175) < 0.0001)
        #expect(curve.speed(at: 88) == 1)
        #expect(curve.speed(at: 120) == 1)
        let speeds = stride(from: 20.0, through: 110, by: 1).map(curve.speed)
        #expect(zip(speeds, speeds.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func pointsCannotCrossOrLeaveTheChart() {
        var curve = FanCurve.standard
        curve.move(1, temperature: 200, speed: 5)
        #expect(curve.points[1].temperature == 85 && curve.points[1].speed == 1)
        curve.move(0, temperature: -10, speed: -1)
        #expect(curve.points[0].temperature == 30 && curve.points[0].speed == 0)
        curve.move(2, temperature: 0, speed: 0)
        #expect(curve.points[2].temperature == 88 && curve.points[2].speed == 1)
    }

    @Test func smootherRisesFasterThanItFalls() {
        var up = FanSmoother(), down = FanSmoother()
        _ = up.update(target: 0, elapsed: 0)
        _ = down.update(target: 1, elapsed: 0)
        let rise = up.update(target: 1, elapsed: 2)
        let fall = 1 - down.update(target: 0, elapsed: 2)
        #expect(rise > fall * 3)
        for _ in 0..<200 { _ = down.update(target: 0, elapsed: 2) }
        #expect(down.update(target: 0, elapsed: 2) == 0)
    }
}

@Suite struct Identity {
    private func mac(_ name: String, chip: String, fans: Int, color: Int?) -> MacIdentity {
        MacIdentity(computerName: "Test", marketingName: name, modelIdentifier: "Mac14,2", chip: chip,
                    cpuCores: 8, gpuCores: 10, memoryGB: 16, fanCount: fans, colorCode: color)
    }

    @Test func knowsTheYearAndChip() {
        let air = mac("MacBook Air (13-inch, M2, 2022)", chip: "M2", fans: 0, color: 8)
        #expect(air.year == 2022 && air.chipGeneration == 2)
        #expect(air.deviceModelCodes == ["Mac14,2@ECOLOR=8", "Mac14,2"])
        #expect(mac("Mac", chip: "M12 Pro", fans: 1, color: nil).chipGeneration == 12)
    }

    @Test func decodesTheEnclosureColour() {
        #expect(MacIdentity.decodeHousingColor(Data([1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0])) == 1)
        #expect(MacIdentity.decodeHousingColor(Data()) == nil)
        #expect(MacIdentity.decodeHousingColor(Data([0, 0, 0, 0])) == nil)
    }

    @Test func readsThisMac() throws {
        let mac = MacIdentity.current(smc: try? SMCConnection())
        #expect(!mac.computerName.isEmpty && mac.cpuCores > 0 && mac.memoryGB > 0)
    }
}

@Suite struct Sensors {
    @Test(arguments: ["M1", "M2 Pro", "M3 Max", "M4", "M5 Ultra", "M6", "A18 Pro"])
    func tablesHaveValidUniqueKeys(chip: String) {
        let sensors = SensorCatalog.named(chip: chip)
        #expect(Set(sensors.map(\.key)).count == sensors.count)
        #expect(sensors.contains { $0.group == .cpu } && sensors.contains { $0.group == .gpu })
    }

    /// An M4 Mac mini has 4 + 6 cores, but sensors for 8 + 4. Calling those "cores" would give it two too many.
    @Test func sensorsAreOnlyCalledCoresIfThereIsOneForEach() {
        func names(_ keys: String, _ chip: String, cores: [Int]) -> [String] {
            SensorCatalog.resolve(present: keys.split(separator: " ").compactMap { FourCC(String($0)) }, chip: chip, cores: cores).map(\.name)
        }
        let m4 = names("Tp01 Tp05 Tp09 Tp0D Tp0V Tp0Y Tp0b Tp0e Te05 Te0S Te09 Te0H", "M4", cores: [4, 6])
        #expect(m4.count == 12 && m4.first == "Performance Core Sensor 1" && m4.last == "Efficiency Core Sensor 4")
        #expect(m4.allSatisfy { $0.contains("Sensor") })
        let m1Max = names("Tp01 Tp05 Tp0D Tp0H Tp0L Tp0P Tp0X Tp0b Tp09 Tp0T", "M1 Max", cores: [8, 2])
        #expect(m1Max == (1...8).map { "Performance Core \($0)" } + ["Efficiency Core 1", "Efficiency Core 2"])
        // The right total isn't enough, and neither is knowing nothing about the cores.
        #expect(names("Tp01 Tp05 Tp09 Te05", "M4", cores: [2, 2]).allSatisfy { $0.contains("Sensor") })
        #expect(names("Tp01 Te05", "M4", cores: []).allSatisfy { $0.contains("Sensor") })
        // Those that a Mac doesn't have leave no gaps.
        #expect(names("Tp05 Tp0D Te0S", "M4", cores: [2, 1]) == ["Performance Core 1", "Performance Core 2", "Efficiency Core 1"])
        #expect(SensorCatalog.isOnePerCore(SensorCatalog.named(chip: "M1", cores: [8, 2])))
        #expect(!SensorCatalog.isOnePerCore(SensorCatalog.named(chip: "M1", cores: [2, 8])), "the total alone says nothing")
        #expect(!SensorCatalog.isOnePerCore(SensorCatalog.resolve(present: ["Tp99"], chip: "M99")))
    }

    @Test func everyCoreIsOfSomeKind() throws {
        let kinds = MacIdentity.coreCounts()
        #expect(!kinds.isEmpty && kinds.reduce(0, +) == MacIdentity.current(smc: nil).cpuCores)
    }

    @Test func unknownChipsStillGroupCoreSensors() {
        let sensors = SensorCatalog.resolve(present: ["Tp99", "Tg42", "Tz00"], chip: "M99")
        #expect(sensors.map(\.group) == [.cpu, .gpu, .other])
        #expect(sensors.allSatisfy { !$0.isNamed })
    }

    @Test func knownChipsKeepUnknownKeysInOther() {
        let sensors = SensorCatalog.resolve(present: ["Tp01", "Tg05", "Tp02"], chip: "M1 Max")
        #expect(sensors.last == Sensor(key: "Tp02", name: "Tp02", group: .other, isNamed: false))
    }

    /// A part that was off when Waft opened can still overheat later.
    @Test func sleepingSensorsAreNotForgotten() {
        let sensors = SensorCatalog.resolve(present: ["Tp01", "Tp05", "Tg05", "Tg99", "TB0T"], asleep: ["Tp05", "Tg05", "Tg99", "TB0T"], chip: "M1 Max")
        #expect(sensors.map(\.key) == ["Tp01", "Tp05", "Tg05", "TB0T", "Tg99"])
        // All of the graphics are asleep, which says nothing about their names.
        #expect(sensors.map(\.group) == [.cpu, .cpu, .gpu, .battery, .other])
        // Here only sensors without a name are awake, so the names must belong to another chip.
        let unknown = SensorCatalog.resolve(present: ["Tp01", "Tp99"], asleep: ["Tp01"], chip: "M1 Max")
        #expect(unknown.map(\.group) == [.cpu, .cpu])
    }
}

@Suite struct HistoryTests {
    @Test func keepsOneHour() {
        var history = History()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for second in stride(from: 0.0, through: 7200, by: 2) {
            history.append(Sample(date: start + second, cpu: 50, gpu: nil, fanRPM: [1500], watts: 10))
        }
        #expect(history.samples.count <= 1832 && history.samples.count >= 1800)
    }

    @Test func exportsCSV() {
        var history = History()
        history.append(Sample(date: Date(timeIntervalSince1970: 0), cpu: 51.25, gpu: nil, fanRPM: [1500, 1600], watts: 12))
        #expect(history.csv == "Time,CPU °C,GPU °C,Fan 1 rpm,Fan 2 rpm,Power W\n1970-01-01T00:00:00Z,51.2,,1500,1600,12.0\n")
    }
}
